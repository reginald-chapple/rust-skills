# Console Commands & Feature Flags (`laravel-rust 0.3.0`)

## 1. Console Commands: Architecture & Decision Matrix

| Need | Pattern in `laravel-rust 0.3.0` | Registration / Lifecycle |
| --- | --- | --- |
| Standard CLI command | `#[command("posts:publish")] pub async fn ...` in `src/console/` | Auto-discovered in `app` crate when module is `mod`-declared |
| Reusable / complex CLI args | `#[derive(clap::Parser)] #[command(name = "...")]` + `#[laravel::console::command] impl MyCmd` | Explicit `commands.add::<MyCmd>()` inside `.with_commands(...)` in `src/app.rs` |
| Long-running daemon / poller | `#[command("feeds:watch", long_running)]` (or `long_running, with_ticks`) | Omits outer `command` trace span; optional periodic `ticks` + `run_on_shutdown` |
| Custom exit status | Return `u8` or `laravel::Result<u8>` (`Ok(0)` / `Ok(1)` / `Ok(130)`) | `Err` or panic prints to stderr, reports to error handler, exits `1` |
| Unattended / cron / CI run | Pass `--no-interaction` (`-n`) + `--quiet` (`-q`) | Prompts auto-use `.default(..)`; missing default fails with `PromptError::NonInteractive` |

### Injected Parameters & Clap Types

`#[command]` functions (and `handle(self, ...)` on command structs) accept any combination of CLI args and injected parameters in **any order**:
- **Injected (excluded from clap):** `&mut Console`, `Inject<T>`, `Section<T>`, `&Application`.
- **Clap-parsed:** positional (`id: i64`), optional (`Option<T>`), switch (`#[arg(short, long)] force: bool`), repeated (`Vec<T>`), enum (`#[derive(clap::ValueEnum)]` + `#[arg(value_enum)]`), shared group (`#[derive(clap::Args)]` + `#[command(flatten)]`).
- **WHY:** Always import `laravel::console::clap` instead of adding `clap` directly to `Cargo.toml` to prevent version skew with the macro-generated parser.

```rust,ignore
use laravel::console::{Choice, Console, Signal, command, escape_markup};
use laravel::stream::TryStreamExt;
use laravel::task;

/// Prune unpublished drafts with graceful shutdown.
#[command("posts:prune", visible_alias = "prune")]
pub async fn prune_drafts(
    #[arg(long, default_value_t = 100)] batch_size: u64,
    #[arg(short, long)] force: bool,
    console: &mut Console,
) -> laravel::Result<u8> {
    if !force && !console.confirm("Delete all unpublished drafts?").default(false).await? {
        return Ok(0);
    }

    // WHY: trap_shutdown traps SIGINT (all OS) + SIGTERM (Unix) without aborting mid-batch.
    let shutdown = console.trap_shutdown()?;
    let mut pages = Post::query()
        .filter(Post::published_at.is_null())
        .chunk_by_id(batch_size);

    while let Some(drafts) = pages.try_next().await? {
        for draft in drafts {
            if console.is_verbose() {
                // WHY: Guard expensive diagnostic formatting; escape untrusted text for markup.
                console.markup(format!("<fg=sky-400>Deleting {}</>", escape_markup(&draft.title)));
            }
            draft.delete().await?;
        }
        if shutdown.is_requested() {
            console.info("Interrupted after current page.");
            return Ok(130); // WHY: Standard shell exit code for SIGINT/Ctrl+C.
        }
    }

    console.success("Drafts pruned.");
    Ok(0)
}
```

### Output Streams, Verbosity, Prompts & Progress Pitfalls

- **Stream split:** `line`, `new_line`, and `table` write to **stdout**; `info`, `warn`, `error`, `step`, `success`, `note`, `verbose`, `very_verbose`, `debug`, prompts, and progress bars write to **stderr**.
- **Verbosity flags:** `-q`/`--quiet` suppresses everything except `console.error` and failures; `-v` enables `verbose`, `-vv` adds `very_verbose`, `-vvv` adds `debug`. Note `--quiet` does **not** disable prompts—always pair `--quiet --no-interaction` in cron/deploy scripts.
- **Prompts & Cancellation:** `ask`, `password`, `confirm`, `choice`, `multiselect` support `.required(true)`, `.default(...)`, `.placeholder(...)`, `.validate(|v: &String| -> Result<(), &str>)` (sync—preload DB data beforehand!), `.searchable()`, `.autocomplete(...)`, and `.multiline()`. Ctrl+C returns `PromptError::Cancelled`, which exits `130` cleanly without reporting an error when propagated with `?`.
- **Typed `Choice` menus:** `Choice::new(Env::Staging, "Staging").hint("Testing")` matches defaults, validators, and test scripts against the underlying enum value, not the display label.
- **Borrow & Background Work:** `console.progress(total, msg)?` and `console.spinner(msg)?` hold `&mut Console` until `.finish(...)` / `.cancel(...)` / `.fail(...)`, so complete all prompts first. Prefer `console.progress_each("...", items, async |item, mut p| ...)` and `console.spin("...", async || ...)` for scoped lifecycles. Background work spawned via `task::background` waits up to `SERVER_SHUTDOWN_TIMEOUT` (20s) on command exit (cut short by `SIGINT`/`SIGTERM`); tests do **not** await command background work.
- **Long-running & Signal racing:** Race async loops with `task::select! { r = work() => r?, _ = shutdown.wait() => {} }`, or register Unix `Signal::Hangup`/`User1`/`User2` via `console.trap(Signal::Hangup, move |_| flag.store(true, Ordering::Relaxed))?`.

---

## 2. Feature Flags: Architecture & Scope Matrix

| Scope Type | `#[flag]` Signature | Check / Mutate API | Storage Behavior |
| --- | --- | --- | --- |
| Signed-in user | `#[flag] pub fn f(user: &User) -> bool` | `user.features().active(features::f).await?` | Stored per `User`; guests return `false` without running fn |
| Signed-in + Guest | `#[flag] pub fn f(user: Option<&User>) -> bool` | `auth.user().await?.features().active(...)` or `feature::guest::<User>()` | All guests share one stored row |
| Custom model (`Team`) | `#[flag] pub fn f(team: &Team) -> bool` | `impl HasFeatures for Team` → `team.features().active(...)` | Keyed by `ScopeKey::new("Team", self.id)`; type-checked at compile time |
| Application-wide | `#[flag] pub fn maintenance() -> bool` | `feature::active(features::maintenance).await?` | Single global stored value |
| Multi-variant (Rich) | `#[flag(name = "btn")] pub fn btn(u: &User) -> Option<Color>` | `user.features().value(features::btn).await?` | JSON in DB; invalid/removed variant triggers re-evaluation |

### Storage, Migration & Rollout Discipline

- **Env vars:** `FEATURE_STORE` (`database` default, `memory`, or custom), `DB_FEATURE_CONNECTION`, `DB_FEATURE_TABLE` (`features`). Tests default to `memory`.
- **Migration:** Add `laravel::feature::table!();` in `database/migrations/` (creates `features` with unique index on `["name", "scope"]` so concurrent first checks converge atomically).
- **Unit-struct shadowing trap:** `#[flag]` generates a unit struct with the function's name. Always import the module (`use crate::features;`) and pass `features::new_api`—never `let new_api = user.features().active(new_api).await?` (fails to compile because Rust parses `new_api` in `let` as the unit struct pattern).
- **Stable stored names:** Always pin `#[flag(name = "original_name")]` when renaming a flag function, and keep `ScopeKey::new("Team", self.id)` permanent; changing either orphans stored rows.
- **Async flags & DI:** `#[flag]` functions may be `async`, return `laravel::Result<bool>` / `Result<Option<T>>`, and accept `Inject<T>` and `Section<T>` after the scope parameter. Returning `Err` propagates without storing anything.

```rust,ignore
// src/features.rs
use laravel::feature::{HasFeatures, ScopeKey, flag};
use laravel::lottery::Lottery;
use serde::{Deserialize, Serialize};

impl HasFeatures for Team {
    fn feature_key(&self) -> ScopeKey {
        // WHY: Keep scope kind permanent; renaming orphans stored rows in `features`.
        ScopeKey::new("Team", self.id)
    }
}

#[derive(Clone, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum ButtonColor { BlueSapphire, SeafoamGreen, TartOrange }

#[flag(name = "purchase-button")]
pub fn purchase_button(user: &User) -> Option<ButtonColor> {
    Some(match user.id % 3 {
        0 => ButtonColor::BlueSapphire,
        1 => ButtonColor::SeafoamGreen,
        _ => ButtonColor::TartOrange,
    })
}

#[flag]
pub fn billing_v2(team: &Team) -> bool {
    team.seats >= 50 || Lottery::odds(1, 100).draw()
}
```

### Enforcement, Eager Loading, Mutations & Custom Stores

- **Route guard middleware:** Attach `RequireFeature::new(features::new_api)` (returns `400 Bad Request` when inactive) or `.otherwise(async || Redirect::to("/upgrade"))`. Supports user and app-wide flags; for `Team` flags, write custom middleware calling `team.features().active(...)`.
- **Frontend sharing:** For Inertia, share `user.features().all().await?` in `HandleInertiaRequests::share`; for Jinja templates, append `ShareFeatures::<User>::new()` to `web` middleware and call `feature("purchase-button")`. **Never** rely on UI hiding alone—always enforce in the handler or middleware.
- **Prevent N+1 lookups:** Before looping over a slice of scopes, call `feature::load(features::billing_v2, &teams).await?;` to batch-fetch into the per-request memory cache.
- **Mutations & `everyone()`:** Use `.activate(flag)`, `.activate_with(flag, val)`, `.deactivate(flag)`, and `.forget(flag)`. `feature::everyone().activate(flag)` only updates **already-stored** rows—always update the `#[flag]` function too when finalizing a rollout! Clean up removed flags in deploy scripts with `laravel feature:purge --except-defined`.
- **Dynamic admin lookup (`AnyFlag`):** Look up by stored name with `let flag = feature::find(&name).or_abort(404)?;`, mutate with `activate_with(flag, json_val)` (invalid JSON schema automatically returns `422`), or list all via `feature::defined()`.
- **Custom `FeatureStore`:** Implement `get_many`, `add` (must be atomic insert-if-absent), `set`, `update_all`, `forget`, `purge`, `stored_names`, and register via `app.features().extend("redis", |_app| async { Ok(RedisFeatureStore) })` inside `with_services`.
