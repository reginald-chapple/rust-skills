# Mail, Mailables, MiniJinja Email Views & Transports

> Pinned to `laravel-rust 0.3.0` (commit `d1b762b2`).

## Mailers & Configuration Matrix

`laravel-rust` does **not** bundle an SMTP transport; configure one of the built-in transports or implement `laravel::mail::Transport`:

| `MAIL_MAILER` | Feature | Env Vars | Notes |
| --- | --- | --- | --- |
| `log` (default) | built-in | `MAIL_FROM_ADDRESS`, `MAIL_FROM_NAME` | Logs sender/recipients/subject/text at `info`, HTML at `debug` |
| `resend` | built-in | `RESEND_API_KEY` | Shortest path to real email; supports `resend::Template` & `resend::Topic` via `Message::with(...)` |
| `ses` | `ses` | `AWS_DEFAULT_REGION`, `AWS_*`, `SES_CONFIGURATION_SET` | Uses AWS SDK IAM role defaults when keys omitted |
| `failover` | built-in | `MAIL_MAILER=failover` | Tries `resend` then `ses` by default; customize via `MailerConfig::failover(["ses", "resend"])` |

Additional env vars: `MAIL_QUEUE_CONNECTION`, `MAIL_QUEUE`, `MAIL_LOGO_URL` (use PNG ≤400px wide × 64px tall; Gmail/Outlook strip SVG). Define extra named mailers in `src/config/mail.rs` (`#[config::section] fn mail(env: &Env) -> Mail` + `mail.add_mailer("marketing", Resend::new(...))`) and send via `mail::mailer("marketing").to(...)`.

## Writing Mailables (`#[derive(Mailable)]` vs. Manual `Mailable`)

```rust,ignore
use laravel::mail::{Attachment, Mailable, Message};
use laravel::prelude::*;
use laravel::view::{data, view};

// 1. Derived mailable: defaults to view `resources/views/mail/invoice-paid.html` (kebab-case)
//    and auto-generates a plain-text body from the HTML view
#[derive(Mailable)]
#[mail(subject = "Invoice #{number} paid", view = "mail.invoice-paid")]
pub struct InvoicePaid {
    #[mail(to)]                  // Sets recipient AND stays available in template
    pub user: User,
    pub number: i64,
    pub url: String,
    #[mail(attach)]              // Attached to email; NOT passed to template
    pub pdf: Attachment,
}

// 2. Manual `Mailable` for dynamic headers, tags, inline CID images, or Resend options
pub struct OrderShipped { pub order: Order }

impl Mailable for OrderShipped {
    fn build(&self) -> laravel::Result<Message> { // WHY: borrows `&self` so `mail::fake()` retains the struct
        let url = route!(orders::show, &self.order)?;
        Ok(Message::new()
            .subject(format!("Order #{} has shipped", self.order.id))
            .view(view("mail.order-shipped", data! { order => self.order, url }))
            .tag("category", "shipping")
            .header("List-Unsubscribe", "<https://acme.test/unsubscribe>"))
    }
}
```

- **One-off emails:** `Message` itself implements `Mailable`: `mail::to("ops@example.com").send(Message::new().subject("Done").text("Finished.")).await?;`.
- **Recipient ergonomics:** Implement `From<&User> for laravel::mail::Address` once in `src/models/user.rs` (`Address::new(&user.email).with_name(&user.name)`). This enables `mail::to(&user)`, `mail::to(&order.user)`, `mail::to(&authenticated_user)`, and slices/arrays.
- **Browser preview in dev:** Derived mailables, `Message`, and `Email` implement `IntoResponse`. For manual mailables, return `mail::render(mailable)`.

## MiniJinja Email Views & Built-In Components

```html
<!-- resources/views/mail/order-shipped.html -->
{% extends "laravel::mail.message" %}
{% import "laravel::mail.components" as mail %}

{% block content %}
    <h1>Your order shipped</h1>
    <p>Order #{{ order.id }} is on its way.</p>

    {% call mail.panel() %}
        <strong>ETA:</strong> {{ order.eta }}
    {% endcall %}

    {{ mail.button("Track your order", url) }}
{% endblock %}
```

- **Components (`laravel::mail.components`):** `mail.button(label, url, color="primary"|"secondary", align="left"|"center"|"right")`, `mail.panel()`, `mail.table()`, `mail.subcopy()` (put in `{% block subcopy %}`), `mail.header(...)`, `mail.footer()`.
- **Blocks (`laravel::mail.message`):** `content`, `subcopy`, `header`, `footer`, `head`. Variables available: `app_name`, `app_url`, `mail_logo`, and `mail_text` (boolean `true` during auto plain-text render so you can hide images: `{% if not mail_text %}<img ...>{% endif %}`).
- **No request context:** Mail views do **not** receive `session`, validation `errors`, or `laravel::view::share` data.
- **Customizing:** Extend `laravel::mail.message` in `resources/views/mail/base.html` for shared footer/CSS; to change inline component styles, copy framework templates to `resources/views/vendor/laravel/mail/{components,message,layout}.html`.

## Delivery Modes, Attachments & Inline Images

| Method | Async? | Durable / Retried? | Transaction-Safe? | Best For |
| --- | --- | --- | --- | --- |
| `.queue(m).await?` | Yes | Yes (encrypted w/ `APP_KEY`) | Waits for commit | HTTP handlers (default choice); supports `.delay(..)`, `.on_connection(..)`, `.on_queue(..)` |
| `.send(m).await?` | Yes | No (caller handles) | Immediate | Inside a `#[job]` or console command |
| `.send_background(m)?` | **Sync** (no `.await`) | No (lost on restart) | Waits for commit | Non-critical dev/low-stakes sends without a worker |

All three render & validate immediately at the call site. **Fresh-data pitfall:** `.queue(m)` freezes rendered HTML/text at enqueue time—for delayed emails needing current DB state, dispatch a custom `#[job]` that loads fresh rows and calls `.send(...)`.

- **Attachments (max 25 MiB total):**
  - `Attachment::from_bytes(vec, "Invoice.pdf")`, `Attachment::from_upload(&form.file).await?` (serializes bytes into job payload).
  - `Attachment::from_path("resources/terms.pdf")`, `Attachment::from_url("https://...")`.
  - `Attachment::from_storage(path)` / `Attachment::from_storage_disk("s3", path).name("Contract.pdf")` — **use this for large queued attachments** so the job stores only the path!
- **Inline CID images:** `Message::new().embed("logo", Attachment::from_path("resources/images/logo.png")).html(r#"<img src="cid:logo">"#)`.

## Custom `Transport` & `TransportOption`

```rust,ignore
use laravel::http::client;
use laravel::mail::{Email, SentMessage, Transport, TransportOption};
use serde::{Deserialize, Serialize};

#[derive(Serialize, Deserialize)]
pub struct MessageStream(pub String);
impl TransportOption for MessageStream { const NAME: &'static str = "postmark.message_stream"; }

pub struct PostmarkTransport { pub token: String }

impl Transport for PostmarkTransport {
    async fn send(&self, email: &Email) -> laravel::Result<SentMessage> {
        let stream = email.option::<MessageStream>()?.map(|o| o.0).unwrap_or_else(|| "outbound".into());
        // WHY: 4xx from `ensure_successful()` (except 408/409/429) fails immediately without queue retries
        let res = client::post("https://api.postmarkapp.com/email")
            .header("X-Postmark-Server-Token", &self.token)
            .json(serde_json::json!({ "From": email.from().to_string(), "Subject": email.subject(), "MessageStream": stream }))
            .ensure_successful().await?.json::<serde_json::Value>()?;
        Ok(SentMessage::new(res["MessageID"].as_str().unwrap_or_default()))
    }
}
// Register in src/app.rs:
// config.mail.add_mailer("postmark", MailerConfig::custom("postmark"));
// app.mail().extend("postmark", async |app, _| Ok(PostmarkTransport { token: ... }));
```

## Testing with `mail::fake()` & `mail::render()`

```rust,ignore
use laravel::mail;
use laravel::testing::prelude::*;

#[laravel::test]
async fn order_email_is_queued(app: Application) -> laravel::Result<()> {
    let mail = mail::fake(); // Renders views & reads attachments so template/missing-file bugs fail tests

    app.post(format!("/orders/{}/ship", order.id)).await.assert_redirect();

    mail.assert_queued_where::<OrderShipped>(|q| {
        q.has_to("taylor@laravel.com")
            && q.subject() == "Order #42 has shipped"
            && q.html().is_some_and(|h| h.contains("Track your order"))
            && q.mailable().order.id == 42
            && q.queue() == "mail"
    });

    // Direct unit check without HTTP:
    let rendered = mail::render(OrderShipped { order })?;
    assert!(rendered.text().unwrap().contains("Order #42"));
    Ok(())
}
```
