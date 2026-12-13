//! Outbound SMTP submission over Zig's TCP and TLS implementations.

const std = @import("std");
const date = @import("date.zig");
const TlsClient = std.crypto.tls.Client;
const base64 = std.base64.standard.Encoder;

/// Transport security and its default SMTP port.
pub const Security = enum {
    starttls,
    implicit_tls,
    plaintext,

    /// Returns the default port for this transport.
    pub fn defaultPort(self: Security) u16 {
        return switch (self) {
            .starttls => 587,
            .implicit_tls => 465,
            .plaintext => 25,
        };
    }
};

/// SMTP username and password. Authentication requires verified TLS.
pub const Credentials = struct {
    username: []const u8,
    password: []const u8,
};

/// Connection settings for an SMTP relay.
pub const Config = struct {
    host: []const u8,
    port: ?u16 = null,
    security: Security = .starttls,
    credentials: ?Credentials = null,
    /// Domain sent in EHLO (or HELO on a plaintext legacy relay).
    client_name: []const u8 = "localhost",
};

/// UTF-8 text or HTML message. Use bare ASCII mailboxes for the sender and recipients.
pub const Message = struct {
    from: []const u8,
    to: []const []const u8,
    subject: []const u8,
    body: []const u8,
    content_type: enum { text, html } = .text,

    fn validate(self: Message) !void {
        if (self.to.len == 0) return error.SmtpNoRecipients;
        if (!validMailbox(self.from)) return error.SmtpInvalidMailbox;
        for (self.to) |address| {
            if (!validMailbox(address)) return error.SmtpInvalidMailbox;
        }
        if (std.mem.indexOfAny(u8, self.subject, "\r\n\x00") != null or
            !std.unicode.utf8ValidateSlice(self.subject))
        {
            return error.SmtpInvalidSubject;
        }
        if (!std.unicode.utf8ValidateSlice(self.body)) return error.SmtpInvalidBody;
    }
};

/// SMTP client. Each send opens and closes its own connection.
pub const Client = struct {
    io: std.Io,
    allocator: std.mem.Allocator,
    config: Config,

    /// Borrows configuration strings for the lifetime of the client.
    pub fn init(io: std.Io, allocator: std.mem.Allocator, config: Config) Client {
        return .{ .io = io, .allocator = allocator, .config = config };
    }

    /// Submits one message. Success means the relay accepted it. A lost final
    /// acknowledgement returns SmtpDeliveryUnknown, since a retry may duplicate mail.
    pub fn send(self: Client, message: Message) !void {
        try message.validate();
        if (!validDomain(self.config.client_name)) return error.SmtpInvalidClientName;
        if (self.config.credentials) |creds| {
            if (self.config.security == .plaintext) return error.SmtpTlsRequiredForAuth;
            if (creds.username.len == 0 or creds.username.len > 255 or
                creds.password.len == 0 or creds.password.len > 255 or
                std.mem.indexOfScalar(u8, creds.username, 0) != null or
                std.mem.indexOfScalar(u8, creds.password, 0) != null)
            {
                return error.SmtpInvalidCredentials;
            }
        }

        const port = self.config.port orelse self.config.security.defaultPort();
        const options: std.Io.net.IpAddress.ConnectOptions = .{ .mode = .stream };
        const stream = if (std.Io.net.IpAddress.parse(self.config.host, port)) |ip|
            try ip.connect(self.io, options)
        else |_|
            try (try std.Io.net.HostName.init(self.config.host)).connect(self.io, port, options);
        defer stream.close(self.io);

        const buffer_len = TlsClient.min_buffer_len + 1024;
        const socket_buffers = try self.allocator.alloc(u8, 2 * buffer_len);
        defer self.allocator.free(socket_buffers);
        var reader = stream.reader(self.io, socket_buffers[0..buffer_len]);
        var writer = stream.writer(self.io, socket_buffers[buffer_len..]);
        const session = Session{ .reader = &reader.interface, .writer = &writer.interface, .socket_writer = &writer.interface };
        const now = std.Io.Clock.real.now(self.io);

        if (self.config.security != .implicit_tls) {
            try expect((try session.reply()).code, 220);
            const extensions = try session.hello(self.config.client_name, self.config.security == .plaintext);
            if (self.config.security == .plaintext) return session.deliver(now, message);
            if (!extensions.starttls) return error.SmtpStartTlsUnavailable;
            try session.command("STARTTLS\r\n", .{});
            try expect((try session.reply()).code, 220);
            if (session.reader.bufferedLen() != 0) return error.SmtpInvalidReply;
        }

        const tls_buffers = try self.allocator.alloc(u8, 2 * buffer_len);
        defer self.allocator.free(tls_buffers);
        var roots: std.crypto.Certificate.Bundle = .empty;
        defer roots.deinit(self.allocator);
        try roots.rescan(self.allocator, self.io, now);
        var lock: std.Io.RwLock = .init;
        var entropy: [TlsClient.Options.entropy_len]u8 = undefined;
        self.io.random(&entropy);
        var tls = try TlsClient.init(session.reader, session.writer, .{
            .host = .{ .explicit = self.config.host },
            .ca = .{ .bundle = .{ .gpa = self.allocator, .io = self.io, .lock = &lock, .bundle = &roots } },
            .entropy = &entropy,
            .realtime_now = now,
            .read_buffer = tls_buffers[0..buffer_len],
            .write_buffer = tls_buffers[buffer_len..],
        });
        const secure = Session{ .reader = &tls.reader, .writer = &tls.writer, .socket_writer = session.writer };
        if (self.config.security == .implicit_tls) try expect((try secure.reply()).code, 220);
        const extensions = try secure.hello(self.config.client_name, false);
        if (self.config.credentials) |creds| try secure.authenticate(extensions, creds);
        try secure.deliver(now, message);
        tls.end() catch return;
        session.writer.flush() catch {};
    }
};

const Extensions = struct {
    starttls: bool = false,
    plain: bool = false,
    login: bool = false,

    fn add(self: *Extensions, line: []const u8) void {
        var tokens = std.mem.tokenizeAny(u8, line, " \t");
        const keyword = tokens.next() orelse return;
        if (std.ascii.eqlIgnoreCase(keyword, "STARTTLS")) self.starttls = true;
        if (!std.ascii.eqlIgnoreCase(keyword, "AUTH")) return;
        while (tokens.next()) |mechanism| {
            if (std.ascii.eqlIgnoreCase(mechanism, "PLAIN")) self.plain = true;
            if (std.ascii.eqlIgnoreCase(mechanism, "LOGIN")) self.login = true;
        }
    }
};

const Reply = struct {
    code: u16 = 0,
    extensions: Extensions = .{},
};

const Session = struct {
    reader: *std.Io.Reader,
    writer: *std.Io.Writer,
    socket_writer: *std.Io.Writer,

    fn flush(self: Session) !void {
        try self.writer.flush();
        if (self.writer != self.socket_writer) try self.socket_writer.flush();
    }

    fn command(self: Session, comptime format: []const u8, args: anytype) !void {
        try self.writer.print(format, args);
        try self.flush();
    }

    fn reply(self: Session) !Reply {
        var result: Reply = .{};
        for (0..100) |line_index| {
            const line = try self.reader.takeDelimiterInclusive('\n');
            if (line.len < 5 or line.len > 512 or !std.mem.endsWith(u8, line, "\r\n"))
                return error.SmtpInvalidReply;
            if (line[0] < '2' or line[0] > '5' or !std.ascii.isDigit(line[1]) or !std.ascii.isDigit(line[2]))
                return error.SmtpInvalidReply;
            const code = try std.fmt.parseInt(u16, line[0..3], 10);
            if (line_index == 0) result.code = code;
            if (result.code != code) return error.SmtpInvalidReply;
            if (line.len == 5) return result;
            if (line_index != 0 and code == 250) result.extensions.add(line[4 .. line.len - 2]);
            switch (line[3]) {
                ' ' => return result,
                '-' => {},
                else => return error.SmtpInvalidReply,
            }
        }
        return error.SmtpInvalidReply;
    }

    fn hello(self: Session, name: []const u8, allow_helo: bool) !Extensions {
        try self.command("EHLO {s}\r\n", .{name});
        const response = try self.reply();
        if (allow_helo and (response.code == 500 or response.code == 502 or response.code == 504)) {
            try self.command("HELO {s}\r\n", .{name});
            try expect((try self.reply()).code, 250);
            return .{};
        }
        try expect(response.code, 250);
        return response.extensions;
    }

    fn authenticate(self: Session, extensions: Extensions, creds: Credentials) !void {
        var encoded: [base64.calcSize(512)]u8 = undefined;
        defer std.crypto.secureZero(u8, &encoded);
        if (extensions.plain) {
            var payload: [512]u8 = undefined;
            defer std.crypto.secureZero(u8, &payload);
            const plain = try std.fmt.bufPrint(&payload, "\x00{s}\x00{s}", .{ creds.username, creds.password });
            try self.command("AUTH PLAIN\r\n", .{});
            try expect((try self.reply()).code, 334);
            try self.command("{s}\r\n", .{base64.encode(&encoded, plain)});
        } else if (extensions.login) {
            try self.command("AUTH LOGIN\r\n", .{});
            try expect((try self.reply()).code, 334);
            try self.command("{s}\r\n", .{base64.encode(&encoded, creds.username)});
            try expect((try self.reply()).code, 334);
            try self.command("{s}\r\n", .{base64.encode(&encoded, creds.password)});
        } else {
            return error.SmtpAuthUnavailable;
        }
        try expect((try self.reply()).code, 235);
    }

    fn deliver(self: Session, now: std.Io.Timestamp, message: Message) !void {
        try self.command("MAIL FROM:<{s}>\r\n", .{message.from});
        try expect((try self.reply()).code, 250);
        for (message.to) |address| {
            try self.command("RCPT TO:<{s}>\r\n", .{address});
            const code = (try self.reply()).code;
            if (code != 251 and code != 252) try expect(code, 250);
        }
        try self.command("DATA\r\n", .{});
        try expect((try self.reply()).code, 354);
        try writeMessage(self.writer, now, message);

        self.command(".\r\n", .{}) catch return error.SmtpDeliveryUnknown;
        const final = self.reply() catch return error.SmtpDeliveryUnknown;
        if (final.code != 250 and final.code < 400) return error.SmtpDeliveryUnknown;
        try expect(final.code, 250);
        // Once accepted, teardown failures must not turn success into a retriable error.
        self.command("QUIT\r\n", .{}) catch {};
    }
};

fn expect(code: u16, expected: u16) !void {
    if (code == expected) return;
    if (code >= 500) return error.SmtpPermanentFailure;
    if (code >= 400) return error.SmtpTemporaryFailure;
    return error.SmtpUnexpectedReply;
}

fn validDomain(value: []const u8) bool {
    if (value.len == 0 or value.len > 253) return false;
    var labels = std.mem.splitScalar(u8, value, '.');
    while (labels.next()) |label| {
        if (label.len == 0 or label.len > 63 or
            !std.ascii.isAlphanumeric(label[0]) or !std.ascii.isAlphanumeric(label[label.len - 1])) return false;
        for (label) |c| {
            if (!std.ascii.isAlphanumeric(c) and c != '-') return false;
        }
    }
    return true;
}

fn validMailbox(address: []const u8) bool {
    if (address.len > 254) return false;
    const at = std.mem.indexOfScalar(u8, address, '@') orelse return false;
    if (at == 0 or at > 64 or !validDomain(address[at + 1 ..])) return false;
    var atoms = std.mem.splitScalar(u8, address[0..at], '.');
    while (atoms.next()) |atom| {
        if (atom.len == 0) return false;
        for (atom) |c| {
            if (!std.ascii.isAlphanumeric(c) and
                std.mem.indexOfScalar(u8, "!#$%&'*+-/=?^_`{|}~", c) == null) return false;
        }
    }
    return true;
}

fn writeMessage(writer: *std.Io.Writer, timestamp: std.Io.Timestamp, message: Message) !void {
    const months = [_][]const u8{ "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" };
    const dt = date.DateTime.fromTimestamp(timestamp.toSeconds());
    try writer.print("Date: {d:0>2} {s} {d} {d:0>2}:{d:0>2}:{d:0>2} +0000\r\n", .{
        dt.day, months[dt.month - 1], dt.year, dt.hour, dt.minute, dt.second,
    });
    try writer.print("From: <{s}>\r\nTo: <{s}>", .{ message.from, message.to[0] });
    for (message.to[1..]) |address| try writer.print(",\r\n <{s}>", .{address});
    try writer.writeAll("\r\nSubject:");
    var subject = message.subject;
    // Fold encoded words at UTF-8 code point boundaries.
    var separator: []const u8 = " ";
    while (subject.len != 0) {
        var len = @min(subject.len, 42);
        while (len < subject.len and subject[len] & 0xc0 == 0x80) len -= 1;
        var encoded: [base64.calcSize(42)]u8 = undefined;
        try writer.print("{s}=?UTF-8?B?{s}?=", .{ separator, base64.encode(&encoded, subject[0..len]) });
        subject = subject[len..];
        separator = "\r\n ";
    }
    try writer.print("\r\nMIME-Version: 1.0\r\nContent-Type: text/{s}; charset=UTF-8\r\n" ++
        "Content-Transfer-Encoding: base64\r\n\r\n", .{switch (message.content_type) {
        .text => "plain",
        .html => "html",
    }});

    // Canonicalize text line endings before transfer encoding. Base64 lines
    // cannot start with a dot and are short enough for any SMTP relay.
    var bytes: [57]u8 = undefined;
    var encoded: [76]u8 = undefined;
    var len: usize = 0;
    var skip_lf = false;
    for (message.body) |byte| {
        const previous_cr = skip_lf;
        skip_lf = byte == '\r';
        if (byte == '\n' and previous_cr) continue;
        const chunk = if (byte == '\r' or byte == '\n') "\r\n" else &.{byte};
        for (chunk) |canonical| {
            bytes[len] = canonical;
            len += 1;
            if (len == bytes.len) {
                try writer.print("{s}\r\n", .{base64.encode(&encoded, &bytes)});
                len = 0;
            }
        }
    }
    if (len != 0) try writer.print("{s}\r\n", .{base64.encode(&encoded, bytes[0..len])});
}
