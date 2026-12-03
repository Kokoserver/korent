const std = @import("std");
const pg = @import("pg");
const DatabaseConfig = @import("../core/config.zig").DatabaseConfig;

pub const Pool = pg.Pool;

pub fn connect(io: std.Io, allocator: std.mem.Allocator, cfg: DatabaseConfig) !*pg.Pool {
    return pg.Pool.init(io, allocator, .{
        .size = cfg.pool_size,
        .connect = .{
            .port = cfg.port,
            .host = cfg.host,
        },
        .auth = .{
            .username = cfg.username,
            .password = cfg.password,
            .database = cfg.database,
            .timeout = 10_000,
        },
    });
}
