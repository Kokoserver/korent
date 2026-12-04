//! Pure-Zig OAuth2 / OIDC PKCE helper (`korent.oauth2`) for Google, GitHub, and custom providers.
//! Generates cryptographic S256 PKCE verifier/challenge pairs, state tokens, authorization URLs,
//! and exchanges authorization codes for tokens via `std.http.Client`.

const std = @import("std");
const Sha256 = std.crypto.hash.sha2.Sha256;
const b64url = std.base64.url_safe_no_pad;

pub const Provider = struct {
    auth_url: []const u8,
    token_url: []const u8,
    userinfo_url: ?[]const u8 = null,
};

pub const google = Provider{
    .auth_url = "https://accounts.google.com/o/oauth2/v2/auth",
    .token_url = "https://oauth2.googleapis.com/token",
    .userinfo_url = "https://openidconnect.googleapis.com/v1/userinfo",
};

pub const github = Provider{
    .auth_url = "https://github.com/login/oauth/authorize",
    .token_url = "https://github.com/login/oauth/access_token",
    .userinfo_url = "https://api.github.com/user",
};

pub const PkcePair = struct {
    verifier: [43]u8,
    challenge: [43]u8,
};

/// Generates a 256-bit random PKCE `verifier` and its SHA-256 base64url `challenge` (`S256`).
pub fn generatePkce(io: std.Io) PkcePair {
    var raw: [32]u8 = undefined;
    io.random(&raw);

    var verifier: [43]u8 = undefined;
    _ = b64url.Encoder.encode(&verifier, &raw);

    var digest: [Sha256.digest_length]u8 = undefined;
    Sha256.hash(&verifier, &digest, .{});

    var challenge: [43]u8 = undefined;
    _ = b64url.Encoder.encode(&challenge, &digest);

    return .{ .verifier = verifier, .challenge = challenge };
}

/// Generates a 128-bit hex CSRF `state` token for OAuth2 redirects.
pub fn generateState(io: std.Io) [32]u8 {
    var raw: [16]u8 = undefined;
    io.random(&raw);
    return std.fmt.bytesToHex(raw, .lower);
}

pub const AuthUrlOptions = struct {
    client_id: []const u8,
    redirect_uri: []const u8,
    scopes: []const []const u8 = &.{ "openid", "email", "profile" },
    state: []const u8,
    code_challenge: ?[]const u8 = null,
};

/// Builds a provider authorization redirect URL with URL-encoded query parameters and S256 PKCE.
pub fn authorizationUrl(allocator: std.mem.Allocator, provider: Provider, opts: AuthUrlOptions) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);

    try out.appendSlice(allocator, provider.auth_url);
    try out.appendSlice(allocator, "?response_type=code&client_id=");
    try appendQueryEncoded(allocator, &out, opts.client_id);
    try out.appendSlice(allocator, "&redirect_uri=");
    try appendQueryEncoded(allocator, &out, opts.redirect_uri);
    try out.appendSlice(allocator, "&state=");
    try appendQueryEncoded(allocator, &out, opts.state);

    if (opts.scopes.len > 0) {
        try out.appendSlice(allocator, "&scope=");
        for (opts.scopes, 0..) |sc, i| {
            if (i > 0) try out.appendSlice(allocator, "%20");
            try appendQueryEncoded(allocator, &out, sc);
        }
    }
    if (opts.code_challenge) |cc| {
        try out.appendSlice(allocator, "&code_challenge=");
        try appendQueryEncoded(allocator, &out, cc);
        try out.appendSlice(allocator, "&code_challenge_method=S256");
    }

    return out.toOwnedSlice(allocator);
}

pub const ExchangeOptions = struct {
    client_id: []const u8,
    client_secret: ?[]const u8 = null,
    redirect_uri: []const u8,
    code: []const u8,
    code_verifier: ?[]const u8 = null,
};

pub const TokenResponse = struct {
    access_token: []const u8,
    token_type: ?[]const u8 = null,
    refresh_token: ?[]const u8 = null,
    expires_in: ?i64 = null,
    id_token: ?[]const u8 = null,
    scope: ?[]const u8 = null,
};

/// Exchanges an OAuth2 authorization `code` (+ PKCE `code_verifier`) for tokens.
/// Allocates parsed token fields into `allocator` (use `ctx.arena`).
pub fn exchangeCode(
    allocator: std.mem.Allocator,
    io: std.Io,
    provider: Provider,
    opts: ExchangeOptions,
) !TokenResponse {
    var form: std.ArrayList(u8) = .empty;
    defer form.deinit(allocator);

    try form.appendSlice(allocator, "grant_type=authorization_code&client_id=");
    try appendQueryEncoded(allocator, &form, opts.client_id);
    if (opts.client_secret) |sec| {
        try form.appendSlice(allocator, "&client_secret=");
        try appendQueryEncoded(allocator, &form, sec);
    }
    try form.appendSlice(allocator, "&redirect_uri=");
    try appendQueryEncoded(allocator, &form, opts.redirect_uri);
    try form.appendSlice(allocator, "&code=");
    try appendQueryEncoded(allocator, &form, opts.code);
    if (opts.code_verifier) |ver| {
        try form.appendSlice(allocator, "&code_verifier=");
        try appendQueryEncoded(allocator, &form, ver);
    }

    var client = std.http.Client{ .allocator = allocator, .io = io };
    defer client.deinit();

    var aw = std.Io.Writer.Allocating.init(allocator);
    defer aw.deinit();

    var extra_headers = [_]std.http.Header{
        .{ .name = "accept", .value = "application/json" },
    };

    const res = try client.fetch(.{
        .location = .{ .url = provider.token_url },
        .method = .POST,
        .payload = form.items,
        .headers = .{ .content_type = .{ .override = "application/x-www-form-urlencoded" } },
        .extra_headers = &extra_headers,
        .response_writer = &aw.writer,
    });

    if (@intFromEnum(res.status) >= 300) return error.OAuthTokenExchangeFailed;

    return std.json.parseFromSliceLeaky(TokenResponse, allocator, aw.written(), .{
        .ignore_unknown_fields = true,
    }) catch return error.InvalidOAuthResponse;
}

fn appendQueryEncoded(allocator: std.mem.Allocator, out: *std.ArrayList(u8), input: []const u8) !void {
    const hex = "0123456789ABCDEF";
    for (input) |c| {
        const is_unreserved = std.ascii.isAlphanumeric(c) or c == '-' or c == '_' or c == '.' or c == '~';
        if (is_unreserved) {
            try out.append(allocator, c);
        } else {
            try out.appendSlice(allocator, &.{ '%', hex[c >> 4], hex[c & 0x0F] });
        }
    }
}
