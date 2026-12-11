# Cache Stores, Atomic Locks & Redis (`laravel-rust 0.3.0`)

## 1. Cache Stores & Configuration

Select the default store via `CACHE_STORE` and isolate shared backends via `CACHE_PREFIX` (defaults to `<app_name>_cache_`).

| Store | Backend | Shared across processes? | Atomic locks? | Notes |
| --- | --- | --- | --- | --- |
| `memory` | Process RAM | No (default if unset & in tests) | Single-process only | `cache:clear` cannot clear a running server's memory store |
| `database` | `cache` & `cache_locks` tables | Yes | Yes | Requires `laravel::cache::tables!()` migration; auto-prunes ~hourly (`laravel cache:prune`) |
| `redis` | Redis/Valkey (`cache` & `default` conns) | Yes | Yes | Requires `features = ["redis"]`; native TTL expiration |
| `failover` | `database` → `memory` (customizable) | Primary only | Primary only (never fails over!) | Logs warning on failure; does not copy values between stores |
| `discard` | No-op | No | No-op | Every read misses |

```rust,ignore
// src/config/cache.rs (register `mod cache;` in src/config/mod.rs)
use laravel::config::cache::{Cache, DatabaseStore, StoreConfig};
use laravel::config::{self, Env};

#[config::section]
fn cache(env: &Env) -> Cache {
    let mut cache = Cache::from_env(env);
    cache.add_store("reports", DatabaseStore::new().connection("reporting").table("report_cache"));
    cache.add_store("ha", StoreConfig::failover(["redis", "database"]));
    cache
}
```

- **Transaction pitfall (`database` store):** Cache writes on the same DB connection as an active `db::transaction` participate in that transaction and roll back on failure. Set `DB_CACHE_CONNECTION` (and `DB_CACHE_LOCK_CONNECTION`) to a separate connection if cache writes must survive rollbacks.
- **Flush hazard:** `cache::flush()` and `laravel cache:clear` **ignore `CACHE_PREFIX`**—they empty the entire `cache` table or the entire Redis database (`FLUSHDB`). Keep Redis `cache` on its own database (`REDIS_CACHE_DB=1`). On Redis Cluster (DB 0 only), never reuse the same key name for a cached value and an atomic lock.
- **Spawned tasks:** Use `laravel::task::spawn` (not `tokio::spawn`) so the task inherits application context for `laravel::cache`.

## 2. Cache Operations, Stale-While-Revalidate & Memoization

Every stored value is JSON-serialized (`Serialize`/`Deserialize`) and requires an explicit TTL (`10.minutes()`, `1.day()`).

```rust,ignore
use laravel::cache;
use laravel::prelude::*;

// 1. Retrieve-or-compute: propagates closure Err without caching; treats schema-change deserialization errors as miss.
let titles: Vec<String> = cache::remember("posts:titles", 1.hour(), async || {
    Post::query().filter(!Post::published_at.is_null()).pluck(Post::title).await
}).await?;

// 2. Stale-while-revalidate: fresh for 5m, serves stale + refreshes in background between 5m..10m, expires at 10m.
// WHY: Closure may run after HTTP response is sent, so move/clone all captures.
let count: u64 = cache::flexible("posts:count", 5.minutes(), 10.minutes(), async move || {
    Post::query().count().await
}).await?;

// 3. Atomic create-if-absent, counters, pull, touch, many, and per-request memoization:
let claimed: bool = cache::add("report:monthly:started", true, 10.minutes()).await?;
let hits: i64 = cache::increment_or_add("hits:203.0.113.7", 1, 1.minute()).await?;
let _next: Option<i64> = cache::increment("visits", 1).await?; // None if key missing; keeps existing TTL.
let _one_time: Option<String> = cache::pull("invite:42").await?;
cache::touch("report:monthly", 30.minutes()).await?;

let memo = cache::memo()?; // Per-request in-memory wrapper; writes/forgets invalidate memoized entry.
let _a: Option<String> = memo.get("settings:theme").await?;
let _b: Option<String> = memo.get("settings:theme").await?; // Served from memory.
```

- **Deserialization mismatch:** `cache::get` returns `Err` if a stored JSON blob no longer matches `T`, whereas `remember` and `flexible` treat it as a miss and recompute—making deploys that change cached struct shapes self-healing.
- **Debugging:** Enable `LOG_LEVEL=info,laravel::cache=debug` to log hits/misses/writes/flushes without leaking cached values.

## 3. Atomic Locks & Custom Cache Drivers

```rust,ignore
use laravel::cache::{self, LockTimeout};
use laravel::prelude::*;

// Pattern A (preferred): .get(async || ..) auto-releases on Ok, Err, or request cancellation.
let report: String = cache::lock("reports", 10.seconds())?
    .block(5.seconds()) // Fails with LockTimeout (renders as 423 Locked if returned from handler).
    .get(async || Ok(String::from("...")))
    .await?;

// Pattern B: Acquire before starting a DB transaction so the lock is released ONLY after commit.
let lock = cache::lock("billing:42", 1.minute())?;
match lock.block(5.seconds()).await {
    Ok(()) => {
        // WHY: Drop/panic does NOT release manual locks! Refresh long work & explicitly call release().
        for _ in 0..3 {
            lock.refresh().await?;
        }
        lock.release().await?;
    }
    Err(e) if e.is::<LockTimeout>() => {}
    Err(e) => return Err(e),
}

// Pattern C: Cross-process handoff (HTTP handler -> queued job):
// Handler: `let owner = lock.owner().to_owned();` -> dispatch job with `owner`.
// Job: `cache::restore_lock("processing", &self.owner)?.release().await?;` (or `.refresh_for(1.minute())`).
```

- **Custom `Store` driver:** Implement `laravel::cache::Store` (`get`, `put`, `add`, `increment`, `forget`, `flush`; optionally `acquire_lock`/`release_lock`/`force_release_lock`/`refresh_lock`/`lock_owner` and `compare_and_swap` for rate limiting). Register lazily in `src/app.rs` via `app.cache().extend("memcached", async |app, def| { .. })` and reference with `StoreConfig::custom("memcached").settings(..)`.

## 4. Redis & Valkey (`features = ["redis"]`)

Two built-in connections read `REDIS_URL` (default `redis://127.0.0.1:6379`; supports `rediss://` TLS and `redis+unix://`): `default` (`REDIS_DB=0`) and `cache` (`REDIS_CACHE_DB=1`). Do **not** embed a DB number in `REDIS_URL` unless you intentionally want both connections to share one DB. Queue keys (`queues:{default}`) and raw Redis keys have **no** application prefix—separate staging and production via distinct `REDIS_DB` / `REDIS_CACHE_DB`.

```rust,ignore
use laravel::prelude::*;
use laravel::redis::{self, Commands, client::AsyncCommands};

// Top-level helpers on default connection (concrete Rust return types; missing keys -> None / empty):
let views: isize = redis::incr("post:42:views", 1).await?;
redis::expire("post:42:views", 5.minutes()).await?;

// Full command set, raw bytes, and untyped commands:
let mut conn = redis::default_connection()?;
let _names = conn.mget(&["user:1:name", "user:2:name"]).await?;
let _avatar: Option<Vec<u8>> = AsyncCommands::get(&mut conn, "avatar:42").await?;
let _info: String = conn.command("CLIENT").arg("INFO").await?;

// Pipeline (single round trip, non-atomic) vs. Transaction (MULTI/EXEC atomic):
let () = conn.pipeline(|pipe| {
    for id in 1..=100 { pipe.set(format!("post:{id}:views"), 0).ignore(); }
}).await?;

let (u, t): (i64, i64) = conn.transaction(|tx| {
    tx.incr("user_visits", 1).incr("total_visits", 1);
}).await?;

// Atomic conditional logic via Lua script (KEYS + ARGV):
let counter: i64 = conn
    .eval(r#"local c = redis.call("incr", KEYS[1]); if c > 5 then redis.call("incr", KEYS[2]) end; return c"#)
    .key("first").key("second")
    .await?;

// WHY: Never run BLPOP/WATCH on the shared multiplexed connection—it stalls all other requests!
let mut worker = redis::default_connection()?.dedicated().await?; // No response timeout; no auto-reconnect.
let _job: Option<[String; 2]> = worker.blpop("uploads", 5.0).await?;
```

- **Pub/Sub:** `conn.publish("orders", OrderShipped { id: 42 }).await?` serializes structs as JSON; `conn.subscribe("orders").await?` (or `psubscribe("users.*")`) opens a dedicated connection returning a `Stream` of `Message` (`channel()`, `pattern()`, `body()`, `text()`, `json::<T>()`). Reconnects up to 30s, but drops messages while disconnected—use queues for guaranteed delivery.
- **Clusters (`ConnectionConfig::cluster([...])`):** DB `0` only; group multi-key/transaction keys with `{hash_tag}`; no Pub/Sub or blocking commands.
- **Runtime connections & failover:** Add/remove dynamically via `redis::manager().add_connection(...)` / `remove_connection(...)`. On lost connections, in-flight reads retry once automatically while writes return an error; idle connections (>5s) send a `PING` health check first.
