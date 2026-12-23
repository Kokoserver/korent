# SMTP

`korent.smtp` submits outbound email through an SMTP relay using Zig's standard library.

```zig
const std = @import("std");
const korent = @import("korent");

pub fn main(init: std.process.Init) !void {
    var env = try korent.Env.load(init, ".env");
    defer env.deinit();

    const mailer = korent.smtp.Client.init(init.io, init.gpa, .{
        .host = try env.require("SMTP_HOST"),
        .credentials = .{
            .username = try env.require("SMTP_USERNAME"),
            .password = try env.require("SMTP_PASSWORD"),
        },
    });
    try mailer.send(.{
        .from = try env.require("SMTP_FROM"),
        .to = &.{"ada@example.com"},
        .subject = "Welcome to Korent",
        .body = "Thanks for signing up.",
    });
}
```

In a route handler, use `ctx.smtp(config)` to create a client with the request's I/O and allocator. To send rendered Kora output, set `.body` to the rendered HTML and `.content_type = .html`. The sender and recipients use bare ASCII email addresses. Subjects and bodies accept UTF-8.

| Security setting | Default port | Use |
| --- | --- | --- |
| `.starttls` (default) | 587 | Requires the relay to advertise STARTTLS and upgrade the connection |
| `.implicit_tls` | 465 | Starts TLS immediately on connection |
| `.plaintext` | 25 | Unauthenticated local or trusted relays |

Set `.port` to override the default. TLS validates the relay certificate against the system trust store and checks the configured hostname. For authenticated relays, the client supports AUTH PLAIN and AUTH LOGIN over verified TLS.

`send` blocks until submission completes or returns an error. If any recipient is rejected, the client closes the transaction before sending the message body. `error.SmtpTemporaryFailure` and `error.SmtpPermanentFailure` represent relay replies in the 4xx and 5xx ranges. `error.SmtpDeliveryUnknown` means the client could not confirm the outcome after attempting to end the message data. Retrying that outcome may send a duplicate.

Set `SMTP_HOST`, `SMTP_USERNAME`, `SMTP_PASSWORD`, and `SMTP_FROM` in your environment for the example above. For a local relay without authentication, omit `.credentials` and configure `.security = .plaintext` and the relay port. When you want the HTTP request to return before delivery, call the mailer from a [background worker](jobs.md).

Protocol references. [SMTP](https://www.rfc-editor.org/rfc/rfc5321), [STARTTLS](https://www.rfc-editor.org/rfc/rfc3207), [SMTP AUTH](https://www.rfc-editor.org/rfc/rfc4954).
