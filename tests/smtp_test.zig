const std = @import("std");
const smtp = @import("korent").smtp;

const io = std.testing.io;
const allocator = std.testing.allocator;
const message: smtp.Message = .{
    .from = "sender@example.com",
    .to = &.{ "first@example.com", "second@example.com" },
    .subject = "Héllo",
    .body = "<p>Olá</p>\n.\rnext",
    .content_type = .html,
};

const Scenario = enum { accept, reject_recipient, lose_acknowledgement, no_starttls };

fn serve(server: *std.Io.net.Server, scenario: Scenario) !void {
    const stream = try server.accept(io);
    defer stream.close(io);
    var read_buf: [1024]u8 = undefined;
    var write_buf: [1024]u8 = undefined;
    var reader = stream.reader(io, &read_buf);
    var writer = stream.writer(io, &write_buf);
    const r = &reader.interface;
    const w = &writer.interface;
    try respond(w, "220 relay.example.com\r\n");
    try expectLine(r, "EHLO localhost\r\n");
    try respond(w, "250-relay.example.com\r\n250-AUTH PLAIN LOGIN\r\n250 SIZE 1000000\r\n");
    if (scenario == .no_starttls) {
        try std.testing.expectError(error.EndOfStream, r.takeByte());
        return;
    }
    try expectLine(r, "MAIL FROM:<sender@example.com>\r\n");
    try respond(w, "250 OK\r\n");
    try expectLine(r, "RCPT TO:<first@example.com>\r\n");
    try respond(w, "250 OK\r\n");
    try expectLine(r, "RCPT TO:<second@example.com>\r\n");
    if (scenario == .reject_recipient) {
        try respond(w, "550 No such mailbox\r\n");
        try std.testing.expectError(error.EndOfStream, r.takeByte());
        return;
    }
    try respond(w, "251 Forwarded\r\n");
    try expectLine(r, "DATA\r\n");
    try respond(w, "354 Send content\r\n");
    const date_line = try r.takeDelimiterInclusive('\n');
    try std.testing.expect(std.mem.startsWith(u8, date_line, "Date: "));
    try expectLine(r, "From: <sender@example.com>\r\n");
    try expectLine(r, "To: <first@example.com>,\r\n");
    try expectLine(r, " <second@example.com>\r\n");
    try expectLine(r, "Subject: =?UTF-8?B?SMOpbGxv?=\r\n");
    try expectLine(r, "MIME-Version: 1.0\r\n");
    try expectLine(r, "Content-Type: text/html; charset=UTF-8\r\n");
    try expectLine(r, "Content-Transfer-Encoding: base64\r\n");
    try expectLine(r, "\r\n");
    try expectLine(r, "PHA+T2zDoTwvcD4NCi4NCm5leHQ=\r\n");
    try expectLine(r, ".\r\n");
    if (scenario == .lose_acknowledgement) return;
    try respond(w, "250 Accepted\r\n");
    try expectLine(r, "QUIT\r\n");
}

fn expectLine(reader: *std.Io.Reader, expected: []const u8) !void {
    try std.testing.expectEqualStrings(expected, try reader.takeDelimiterInclusive('\n'));
}

fn respond(writer: *std.Io.Writer, response: []const u8) !void {
    try writer.writeAll(response);
    try writer.flush();
}

test "SMTP submits UTF-8 MIME mail and reports relay outcomes" {
    const address = try std.Io.net.IpAddress.parse("127.0.0.1", 0);
    var server = try address.listen(io, .{ .reuse_address = true });
    defer server.deinit(io);
    const port = server.socket.address.getPort();

    const scenarios = [_]Scenario{ .accept, .reject_recipient, .lose_acknowledgement, .no_starttls };
    for (scenarios) |scenario| {
        var relay = try io.concurrent(serve, .{ &server, scenario });
        defer _ = relay.cancel(io) catch {};
        const client = smtp.Client.init(io, allocator, .{
            .host = "127.0.0.1",
            .port = port,
            .security = if (scenario == .no_starttls) .starttls else .plaintext,
            .credentials = if (scenario == .no_starttls) .{ .username = "user", .password = "secret" } else null,
        });
        switch (scenario) {
            .accept => try client.send(message),
            .reject_recipient => try std.testing.expectError(error.SmtpPermanentFailure, client.send(message)),
            .lose_acknowledgement => try std.testing.expectError(error.SmtpDeliveryUnknown, client.send(message)),
            .no_starttls => try std.testing.expectError(error.SmtpStartTlsUnavailable, client.send(message)),
        }
        try relay.await(io);
    }
}

test "SMTP rejects header and envelope injection and plaintext authentication" {
    const client = smtp.Client.init(io, allocator, .{ .host = "" });
    var invalid = message;
    invalid.subject = "Hi\r\nBcc: other@example.com";
    try std.testing.expectError(error.SmtpInvalidSubject, client.send(invalid));
    invalid = message;
    invalid.to = &.{"first@example.com>\r\nRCPT TO:<other@example.com"};
    try std.testing.expectError(error.SmtpInvalidMailbox, client.send(invalid));
    const insecure = smtp.Client.init(io, allocator, .{
        .host = "",
        .security = .plaintext,
        .credentials = .{ .username = "user", .password = "secret" },
    });
    try std.testing.expectError(error.SmtpTlsRequiredForAuth, insecure.send(message));
}
