# Broadcasting & Reverb WebSockets

> Pinned to `laravel-rust 0.3.0` (commit `d1b762b2`).

## Broadcasting Configuration & Reverb Feature

| `BROADCAST_CONNECTION` | Behavior |
| --- | --- |
| `reverb` | Publishes signed HTTP events to a Reverb server (local `reverb:start` or managed Laravel Cloud Reverb) |
| `log` | Writes event name, channels, and payload to logs (default for new apps in local dev) |
| `discard` | Drops all broadcasts (default when env var is unset/empty) |

- **Local Reverb server:** Add the optional `reverb` feature to `laravel-rust` in `Cargo.toml` to enable `laravel reverb:start` (NOT needed in production when publishing to managed Laravel Cloud Reverb).
- **Queue delivery:** Broadcasts are queued by default (`BROADCAST_QUEUE_CONNECTION`, `BROADCAST_QUEUE`). Locally run `laravel dev` (app + queue worker + Vite) plus `laravel reverb:start --debug` in a second terminal.

## Broadcasting Events & Custom `Broadcast` Implementations

```rust,ignore
use laravel::broadcast::{Broadcast, Channel};
use laravel::event::Event;
use serde_json::{Value, json};

// 1. Declarative attribute: serializes all `pub` fields; skips private/`pub(crate)`/`#[event(skip)]`
#[derive(Event)]
#[event(broadcast(
    name = "order.shipped",        // Custom name (listen as '.order.shipped' in Echo!)
    private = "orders.{order_id}", // {field} interpolates any field (models format as route key)
    public = "shipping",
))]
pub struct OrderShipped {
    pub order_id: i64,
    #[event(rename = "trackingNumber")]
    pub tracking_number: String,
    #[event(skip)]
    pub warehouse: String,
    pub(crate) internal_note: String,
}

// 2. Manual `Broadcast` trait for conditional broadcasts, custom payload, or Inertia `broadcast_props`
#[derive(Event)]
#[event(broadcast)]
pub struct OrderUpdated {
    pub order_id: i64,
    pub status: String,
    notify: bool,
}

impl Broadcast for OrderUpdated {
    fn broadcast_on(&self) -> laravel::Result<Vec<Channel>> {
        Ok(vec![Channel::private(format!("orders.{}", self.order_id))?])
    }
    fn broadcast_with(&self) -> laravel::Result<Value> {
        Ok(json!({ "id": self.order_id, "status": self.status })) // Must be a JSON object
    }
    fn broadcast_when(&self) -> bool { self.notify } // false skips broadcast; listeners still run
}
```

- **Immediate vs. queued:** Add `immediately` (`#[event(broadcast(public = "orders", immediately))]`) only when an update must bypass the queue worker. Inside `db::transaction`, both queued and immediate broadcasts wait for commit (and discard on rollback).
- **Dispatch options (`broadcast::event`):** `broadcast::event(ev).to_others().via("reverb").on_queue("realtime").await?` runs listeners + broadcasts while excluding the caller's `X-Socket-ID` (use `.except_socket("123.456")` inside jobs).
- **One-off broadcasts (no event struct/listeners):** `broadcast::private(format!("exports.{id}")).send("export.progress", json!({ "percent": 75 })).await?` (or `.send_now(...)`; also `broadcast::public` and `broadcast::presence`).

## Authorizing Private & Presence Channels (`src/routes/channels.rs`)

Registered via `routing.channels` in `src/app.rs` and served at `POST /broadcasting/auth`. Patterns omit `private-`/`presence-` prefixes and support route model binding (nested bindings scope automatically; missing models or unauthenticated `Authenticated<User>` auto-return `403`):

```rust,ignore
// src/routes/channels.rs
use laravel::broadcast::{Channels, Member};
use laravel::prelude::*;
use serde_json::json;

use crate::models::{Order, Team, User};

pub fn routes(channel: &mut Channels) {
    channel.private("teams.{team}.orders.{order}", team_order);
    channel.presence("teams.{team}", team_presence);
}

// WHY: Extracting `Authenticated<User>` auto-rejects guests with 403
async fn team_order(team: Team, order: Order, user: Authenticated<User>) -> bool {
    user.team_id == team.id && order.user_id == user.id
}

async fn team_presence(
    Params(team_id): Params<i64>,
    user: Authenticated<User>,
) -> laravel::Result<Option<Member>> {
    if user.team_id != team_id { return Ok(None); }
    // WHY: Only include fields every member on the presence channel may see
    Ok(Some(Member::new(user.id.to_string(), json!({ "id": user.id, "name": user.name }))?))
}
```

## Echo React Client Setup & Hooks

Install: `npm install @laravel/echo-react laravel-echo pusher-js`. Expose `VITE_REVERB_APP_KEY`, `VITE_REVERB_HOST`, `VITE_REVERB_PORT`, `VITE_REVERB_SCHEME` (never `REVERB_APP_SECRET`).

```ts
// resources/js/app.tsx
import { socketId } from '@inertiajs/react';
import { configureEcho, echo } from '@laravel/echo-react';

configureEcho({
    broadcaster: 'reverb',
    namespace: false, // WHY: Rust events do NOT use PHP's `App.Events` prefix
});

// Sends `X-Socket-ID` on every Inertia request so `.to_others()` works everywhere
socketId.resolveUsing(() => echo().socketId());
```

- **Hooks:** `useEcho<T>('orders.42', 'OrderShipped', cb)` (private by default; returns `{ stopListening, listen, leaveChannel }`), `useEchoPublic(...)`, `useEchoPresence(...)` (`channel()?.here(...).joining(...).leaving(...)`), `useConnectionStatus()`, `useSocketId()`.
- **Client whispers:** On private/presence channels, `channel()?.whisper('typing', { name })` and `channel()?.listenForWhisper('typing', cb)`.
- **Dotted event name pitfall:** Even with `namespace: false`, Echo converts dots to backslashes—always prefix dotted names with a leading dot (`'.order.shipped'`, `'.export.progress'`).

## Local Reverb Server Configuration (`reverb:start`)

| Env Var | Default | Purpose |
| --- | --- | --- |
| `REVERB_APP_ID` / `_KEY` / `_SECRET` | Required | Shared credentials for `reverb` broadcaster and `reverb:start` |
| `REVERB_SERVER_HOST` / `_PORT` / `_PATH` | `0.0.0.0` / `8080` / `""` | Bind address for `reverb:start` (distinct from client `REVERB_HOST`/`REVERB_PORT`) |
| `REVERB_SERVER_TLS_CERT` / `_KEY` | None | Local `wss://` TLS (e.g., `mkcert localhost` + `REVERB_SCHEME=https`) |
| `REVERB_APP_ALLOWED_ORIGINS` | `*` | Comma-separated hostnames (not full URLs), e.g., `localhost,*.myapp.test` |
| `REVERB_APP_ACCEPT_CLIENT_EVENTS_FROM` | `members` | `members` \| `all` \| `none` |
| `REVERB_APP_RATE_LIMITING_ENABLED` | `false` | Pair with `_MAX_ATTEMPTS=60`, `_DECAY_SECONDS=60`, `_TERMINATE=false` |

Multi-app local Reverb: define `#[config::section] fn reverb(env: &Env) -> Reverb` in `src/config/reverb.rs` (`Reverb::from_env(env)` + `reverb.apps.push(App::new(...))`). Production: `reverb:start` is single-process in-memory; switch env vars to managed Reverb on Laravel Cloud.

## Testing with `broadcast::fake()`

```rust,ignore
use laravel::broadcast;
use laravel::testing::prelude::*;

#[laravel::test]
async fn shipping_broadcasts_only_public_fields(_app: Application) -> laravel::Result<()> {
    let broadcasts = broadcast::fake(); // WHY: do NOT combine with event::fake() or broadcasts won't fire

    OrderShipped { order_id: 42, tracking_number: "TRK-1".into(), warehouse: "B".into(), internal_note: "x".into() }
        .dispatch()
        .await?;

    broadcasts.assert_broadcasted_where::<OrderShipped>(|ev| {
        ev.channels.contains(&"private-orders.42".to_string())
            && ev.payload["trackingNumber"] == "TRK-1"
            && ev.payload.get("warehouse").is_none()
            && ev.payload.get("internal_note").is_none()
    });
    // One-off lookup: broadcasts.broadcast_named("export.progress")
    Ok(())
}
```
