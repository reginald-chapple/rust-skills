# Multi-Channel Notifications, Slack Block Kit & Telnyx SMS

> Pinned to `laravel-rust 0.3.0` (commit `d1b762b2`).

## Multi-Channel Notifications (`#[notification]`)

A notification struct pairs with one or more `#[notification]` `impl` blocks—each `impl` targets one notifiable type (`&User`, `&Team`, etc.). Channel methods (`mail`, `sms`, `slack`, `#[via(CustomChannel)]`) are **synchronous** (preload models before sending) and may return `laravel::Result<T>` (any error aborts the send before delivery).

```rust,ignore
use laravel::mail::Mailable;
use laravel::notification::{self, Mail, ReceivesMail, ReceivesSlack, ReceivesSms, Selected, Sms};
use laravel::slack::{self, Button, Message, Route, Section};
use laravel::sms::PhoneNumber;

// 1. Notifiables implement per-channel routing (returning `None` skips that channel cleanly)
impl ReceivesMail for User {
    fn mail_address(&self) -> Option<laravel::mail::Address> {
        Some(laravel::mail::Address::new(&self.email).with_name(&self.name))
    }
}
impl ReceivesSms for User {
    fn sms_number(&self) -> Option<PhoneNumber> { self.phone.as_deref().map(PhoneNumber::new) }
}
impl ReceivesSlack for Team {
    fn slack_route(&self) -> Option<Route> { self.slack_channel_id.as_deref().map(Route::channel) }
}

// 2. Notification with per-recipient channel selection
pub struct InvoicePaid { pub invoice: Invoice }

#[notification]
impl InvoicePaid {
    fn mail(&self, user: &User) -> impl Mailable {
        InvoicePaidEmail { name: user.name.clone(), invoice_id: self.invoice.id }
    }
    fn sms(&self, _user: &User) -> String {
        format!("Invoice #{} is paid. Thanks!", self.invoice.id)
    }
    // WHY: Runs synchronously before building messages; compile-time checked against impls & Receives*
    fn channels(&self, user: &User, channels: &mut Selected<Self, User>) {
        channels.add(Mail);
        if user.sms_alerts && self.invoice.total >= 10_000 { channels.add(Sms); }
    }
}
```

- **Sending & queueing:** `notification::to(&user).queue(InvoicePaid { invoice }).delay(5.minutes()).on_queue("notifications").await?` (or `.send(...)`).
  - `queue` dispatches **one job per `(notifiable, channel)`** so a failed SMS retries only that SMS. Defaults: mail uses `MAIL_QUEUE_*`, SMS uses `SMS_QUEUE_*`, Slack/custom use default queue. Waits for `db::transaction` commit.
  - **Type-inference pitfall:** When a notification has `#[notification]` impls for multiple types (e.g., `User` and `Team`), pass `teams.as_slice()` instead of `&teams` (or dereference `&*auth_user`) so Rust can infer the target type.

### Custom Package Channels (`#[notification::channel]`)

```rust,ignore
use laravel::http::client;
use laravel::notification::{self, Receives};
use serde::{Deserialize, Serialize};

#[derive(Clone, Copy)]
pub struct Discord;

#[derive(Serialize, Deserialize)]
pub struct DiscordMessage { pub content: String }

#[notification::channel(name = "discord")] // WHY: explicit `name` keeps queued jobs working across refactors
impl Discord {
    async fn send(webhook_url: String, message: DiscordMessage) -> laravel::Result<()> {
        client::post(webhook_url).redact_url().json(&message).ensure_successful().await?;
        Ok(())
    }
    fn check(message: &DiscordMessage) -> laravel::Result<()> { // Runs at send time & in tests!
        if message.content.chars().count() > 2000 {
            return Err(laravel::abort_with(500, "Discord max 2,000 chars"));
        }
        Ok(())
    }
}
// Use on notification: `#[via(Discord)] fn discord(&self, _u: &User) -> DiscordMessage { ... }`
// Implement `Receives<Discord>` for `User` returning `Option<String>` (webhook URL).
```

## Slack Block Kit, OAuth Installations & Interactive Actions (`laravel::slack`)

- **Routing:** `Route::channel("C0123ABCDEF")` (prefer channel IDs over `#name`; pass `U0123...` for DMs; requires `SLACK_BOT_TOKEN` + `chat:write` and `/invite @App` or `chat:write.public`), `Route::webhook(url)`, or multi-workspace OAuth via `Route::channel(id).token(team.slack_bot_token.as_ref()?.as_str())` (store bot tokens in `Option<Encrypted<String>>`; OAuth uses `SLACK_CLIENT_ID`/`SLACK_CLIENT_SECRET` with `slack::authorize_url(&state, scopes)?` + `slack::install(&code).await?` and session `state` verification).
- **Safe formatting:** `slack::markdown!("{} deployed {} at {}", slack::mention("U0123"), slack::link(url, label), slack::date(laravel::now()))` auto-escapes `&`, `<`, `>`. Never pass user text to `Markdown::raw`.
- **Blocks:** `Message::new("fallback text")` (shown in push notifications & screen readers) + `.header(...)`, `.section(Section::new(...).field(k, v).accessory(...))`, `.divider()`, `.image(url, alt)`, `.actions([...])`, `.context((Image::new(...), "text"))`, `.block(json!({ ... }))`, `.thread(ts)`, `.unfurl_links(false)`. Limits (50 blocks, 3,000 chars/section, 75 chars/button) are validated before send and in tests.

### Interactive Buttons, Menus & `#[slack::action]`

1. Mount `route.post("/slack/interactions", slack::interactions);` in `routes::api` (skips CSRF) and set `SLACK_SIGNING_SECRET`. Turn off Socket Mode.
2. Actions are queued automatically so Slack receives a 200 within 3 seconds.

```rust,ignore
use laravel::model::update;
use laravel::slack::{self, Button, Interaction, Select, UsersSelect};
use serde::{Deserialize, Serialize};

#[derive(Serialize, Deserialize)]
pub struct Refund { pub invoice_id: i64 } // WHY: keep fields to IDs; load records in `handle`

#[slack::action(name = "refund", queue = "slack", tries = 3)]
impl Refund {
    async fn handle(self, interaction: &Interaction) -> laravel::Result<()> {
        // WHY: Anyone in the channel can click a button; ALWAYS authorize the clicking Slack user!
        let Some(user) = User::first_where(User::slack_id.eq(interaction.user_id())).await? else {
            return interaction.reply("Connect your Slack account first.").await;
        };
        if !user.is_admin {
            return interaction.reply("Only admins can refund invoices.").await;
        }
        let mut invoice = Invoice::find_or_fail(self.invoice_id).await?;
        update!(invoice { refunded_at: laravel::now() }).await?;
        interaction.update(slack::markdown!("Refunded by {}", slack::mention(interaction.user_id()))).await
    }
}
// Attach: Button::action("Refund", Refund { invoice_id: 42 }).danger().confirm("Refund $1,200?")
// Menus: Select::new("Priority").option("High", ...), Overflow::new().option(...),
//        UsersSelect::new("Assign", ...) -> interaction.selected_user(),
//        ConversationsSelect::new("Forward", ...) -> interaction.selected_conversation().
// Responses: interaction.reply(...) (ephemeral), .update(...), .delete() (max 5 replies / 30m).
```

## SMS with Telnyx (`laravel::sms`)

- **Config:** `SMS_SENDER=log` (default; raise `LOG_LEVEL=info,laravel::sms=debug` to read local codes) or `SMS_SENDER=telnyx` with `TELNYX_KEY` and `SMS_FROM=+15555550100` and/or `TELNYX_MESSAGING_PROFILE_ID`. Add named senders via `config.sms.add_sender("alerts", Telnyx::new(key).from("+15555550150"))` and call `.sender("alerts")`.
- **E.164 validation & queueing:** Recipients must be E.164 (`+15555550123`; formatting spaces/dashes stripped; national numbers without `+country` fail immediately). Prefer `.queue(...)`—payloads are encrypted with `APP_KEY`, wait for `db::transaction` commit, and send an idempotency key to Telnyx on retries:

```rust,ignore
use laravel::sms::{self, Message};
use laravel::time::ToSpan;

sms::to("+15555550123")
    .queue(Message::new("Code: 482910").from("+15555550199"))
    .delay(1.minutes())
    .on_queue("sms")
    .await?;
```

## Testing Notifications, Slack & SMS

```rust,ignore
use laravel::notification::{self, Slack};
use laravel::sms;
use laravel::testing::prelude::*;

#[laravel::test]
async fn notification_and_sms_fakes(app: Application) -> laravel::Result<()> {
    // 1. notification::fake() validates mail views, E.164 numbers, Slack limits & custom `check()`
    //    NOTE: while active, notifications do NOT reach mail::fake() or sms::fake()
    let notifications = notification::fake();
    app.post(format!("/invoices/{}/pay", invoice.id)).await.assert_redirect();

    notifications.assert_sent_to_where::<InvoicePaid>(&user, |sent| {
        sent.queued()
            && sent.mail().is_some_and(|m| m.subject().contains("paid"))
            && sent.sms().is_none()
    });
    notifications.assert_sent_to_where::<InvoicePaid>(&team, |sent| {
        sent.message::<Slack>().is_some_and(|m| m.text().contains("Invoice"))
    });
    drop(notifications);

    // 2. Direct SMS fake
    let sms_fake = sms::fake();
    sms::to("+15555550123").queue("Shipped").on_queue("sms").await?;
    sms_fake.assert_queued_where(|m| m.to() == "+15555550123" && m.queue() == "sms");
    Ok(())
}
```
