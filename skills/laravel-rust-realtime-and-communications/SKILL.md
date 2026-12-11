---
name: laravel-rust-realtime-and-communications
description: Guides realtime WebSockets and outbound communications in Laravel for Rust (`laravel-rust 0.3.0` beta baseline, Rust Edition 2024): Reverb broadcasting (`#[event(broadcast(...))]`, `Broadcast` trait, `src/routes/channels.rs` private/presence auth, Echo React hooks with `namespace: false`, `broadcast::event(...).to_others()`, `laravel reverb:start`), transactional email (`#[derive(Mailable)]`, `Message`, MiniJinja `laravel::mail.message` views, Resend/SES/failover/custom `Transport`, `Attachment::from_storage_disk`), multi-channel notifications (`#[notification]`, `ReceivesMail`/`ReceivesSms`/`ReceivesSlack`/`Receives<C>`, custom `#[notification::channel]`), Slack Block Kit + interactive `#[slack::action]` + OAuth installations, and Telnyx E.164 SMS (`laravel::sms`). Use when adding WebSockets, broadcasting, email, Slack, SMS, or notifications in a `laravel-rust` app.
---

# Laravel for Rust: Broadcasting, Reverb WebSockets, Mail, Notifications, Slack & SMS

Distilled from the official **`laravel-rust 0.3.0`** docs (`broadcasting.md`, `websockets.md`, `mail.md`, `notifications.md`, `slack.md`, `sms.md`).

> **Version Pin & Drift Guard:** Pinned to **`laravel-rust 0.3.0`** (commit `d1b762b2`), Rust Edition 2024 / MSRV 1.99. Because `0.x` minor releases may evolve macros or signatures, run `cargo pkgid laravel-rust` and inspect the installed crate's bundled `docs/` whenever the app's `0.x` version differs.

> **Scope Distinction:** For Inertia `.live(...)` prop bindings, use `laravel-rust-frontend-inertia-and-minijinja`. For queue workers, retries, and database transaction commit hooks powering queued broadcasts/mail/notifications, use `laravel-rust-queues-workflows-events-and-scheduling`.

## Core Engineering Rules

1. **Authorize Private/Presence Channels Strictly & Configure Echo for Rust Event Names:**
   - Register private and presence channels in `src/routes/channels.rs` (served at `POST /broadcasting/auth`) and **always** extract `Authenticated<User>` (guests auto-deny with `403`)—registering a channel alone does not require auth! Keep `REVERB_APP_SECRET` server-only (never expose as `VITE_*`).
   - In `resources/js/app.tsx`, configure `configureEcho({ broadcaster: 'reverb', namespace: false })` so Echo doesn't prepend `App.Events.`, and prefix any dotted custom event name (e.g., `order.shipped`) with a leading dot (`'.order.shipped'`) in Echo listeners. Use `laravel reverb:start` (`reverb` Cargo feature) only for local dev; use managed Reverb in production.
2. **Queue Outbound Broadcasts, Mail, Notifications & SMS by Default:**
   - HTTP handlers should use `.queue(...)` for mail, notifications, and SMS (and default queued broadcasting rather than `#[event(broadcast(..., immediately))]`) so requests never block on external providers and transient failures retry safely. All queued sends wait for enclosing `db::transaction` commits and encrypt sensitive payloads (e.g., password reset links, SMS sign-in codes) with `APP_KEY`.
   - For delayed emails that must reflect fresh DB state at send time (not enqueue time), dispatch a custom `#[job]` that loads fresh models and calls `mail::to(...).send(...)`. For large queued email attachments (>a few KB, limit 25 MiB), store on a shared disk first and attach via `Attachment::from_storage_disk(...)`.
3. **Never Expose Private Fields in Broadcasts & Respect Mail/SMS Constraints:**
   - Broadcast payloads serialize all `pub` event fields (skip sensitive ones with `#[event(skip)]` or make them `pub(crate)`/private) and go to every channel subscriber.
   - `laravel-rust` does **not** bundle an SMTP transport—use `resend` (default production path, no feature flag), `ses` (`ses` feature), `failover`, or a custom `Transport`. Mail views render without an HTTP request (no `session`, `errors`, or `view::share`). SMS requires E.164 phone numbers (`+15555550123`) and uses Telnyx (`SMS_SENDER=telnyx`) or `log` in dev.
4. **Escape Slack Input & Authorize Every Interactive Slack Action:**
   - Build formatted Slack text with `slack::markdown!("*{}*", name)` (auto-escapes `&`, `<`, `>` so user input like `<!channel>` cannot spoof mentions); **never** pass user input to `Markdown::raw`.
   - Mount `route.post("/slack/interactions", slack::interactions)` in `routes::api` (skips CSRF; verifies `SLACK_SIGNING_SECRET` and queues actions within Slack's 3s limit). Because anyone in a Slack channel can click a button, **always** verify user identity/permissions inside `#[slack::action]`'s `handle` method.
5. **Test Every Channel with Built-In Fakes & Know Fake Precedence:**
   - Use `broadcast::fake()` (alone—`event::fake()` suppresses broadcasts), `mail::fake()` (validates templates & attachments), `sms::fake()` (validates E.164), and `notification::fake()` (records all channels and checks Slack Block Kit limits; while active, notifications do not reach `mail::fake()` or `sms::fake()`).

## Verification Commands

```sh
cargo test                                         # Broadcast, mail, notification, Slack & SMS fake tests
laravel reverb:start --debug                       # Local Pusher-protocol Reverb server with live event logs
LOG_LEVEL=info,laravel::sms=debug laravel dev      # Inspect logged SMS bodies & dev mail locally
```

## Reference Guides

- **[Broadcasting & Reverb WebSockets](./references/broadcasting-and-reverb-websockets.md)** — `BROADCAST_CONNECTION`, `#[event(broadcast(...))]`, `Broadcast` trait, `src/routes/channels.rs`, Echo React hooks, `to_others()`, one-off broadcasts, `reverb:start` TLS/limits/multi-app config, and `broadcast::fake()`.
- **[Mail, Mailables, MiniJinja Email Views & Transports](./references/mail-mailables-and-transports.md)** — `resend`/`ses`/`failover`/`log` mailers, `#[derive(Mailable)]` & manual `Mailable`, `laravel::mail.message` components + auto plain-text, `Address`, attachments/inline CID images, custom `Transport`/`TransportOption`, and `mail::fake()`.
- **[Multi-Channel Notifications, Slack Block Kit & Telnyx SMS](./references/notifications-slack-and-sms.md)** — `#[notification]`, `ReceivesMail`/`ReceivesSms`/`ReceivesSlack`/`Receives<C>`, per-recipient `channels()`, custom `#[notification::channel]`, Slack OAuth + Block Kit + `#[slack::action]` menus/interactions, Telnyx SMS E.164, and `notification::fake()`/`sms::fake()`.
