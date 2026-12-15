//! Reactive event-driven Observables (`EventBus`, `Listen`, `Listeners`, `Route.emit`).
//! Decouples event producers (route handlers, services, lifecycle hooks) from independent
//! consumers (emails, audit logs, webhooks, analytics, cache invalidation).
//!
//! Example:
//! ```zig
//! // 1. Declare listeners in Config:
//! .listeners = korent.Listeners(.{
//!     korent.Listen("user_registered", sendWelcomeEmail),
//!     korent.Listen("user_registered", assignDefaultRole),
//!     korent.Listen("user.*", auditUserEvent),
//! }),
//!
//! // 2. Automatically emit on successful route responses (Ravyn-style):
//! korent.Post("/register", register).emit("user_registered"),
//!
//! // 3. Or emit manually with a typed JSON payload from any handler:
//! try ctx.emitJson("order_paid", .{ .order_id = order.id, .amount = order.total });
//! ```

const std = @import("std");
const builtin = @import("builtin");
const lifecycle = @import("lifecycle.zig");
const Context = @import("context.zig").Context;

/// Event delivered to an observable listener.
pub const Event = struct {
    /// Logical event name (e.g. `"user_registered"` or `"order.paid"`).
    name: []const u8,
    /// Optional payload (JSON string or plain text; defaults to `""`).
    payload: []const u8 = "",
    /// Allocator scoped to this listener invocation (reclaimed automatically when the listener returns).
    allocator: std.mem.Allocator,
    /// Active Zig `std.Io` handle.
    io: std.Io,
    /// Live application state (access `db`, `redis`, `cache`, `storage`, `jobs`, `appState(T)`).
    app: ?*lifecycle.AppState = null,
    /// Per-request `*Context` when emitted synchronously from an HTTP handler; `null` in async listeners.
    ctx: ?*Context = null,

    /// Parses `self.payload` as JSON into `T` using `self.allocator`.
    /// Memory is owned by the listener's scoped arena and freed automatically on return.
    pub fn json(self: Event, comptime T: type) !T {
        return std.json.parseFromSliceLeaky(T, self.allocator, self.payload, .{
            .ignore_unknown_fields = true,
        });
    }
};

/// Callback signature for observable event listeners.
pub const ListenerFn = *const fn (event: Event) anyerror!void;

/// Declarative listener registration created via `korent.Listen`, `korent.ListenMany`,
/// `korent.ListenSync`, or `korent.ListenManySync`.
pub const Listener = struct {
    /// One or more event patterns to subscribe to (exact name, `"*"`, or `"prefix.*"`).
    events: []const []const u8,
    /// Function invoked whenever a matching event is emitted.
    handler: ListenerFn,
    /// When `true` (default), runs in a background thread so side effects do not block the HTTP response.
    /// Set to `false` (or call `.sync()`) for deterministic inline execution.
    async_dispatch: bool = true,

    /// Returns a copy of this listener configured to execute synchronously inline.
    pub fn sync(self: Listener) Listener {
        var copy = self;
        copy.async_dispatch = false;
        return copy;
    }

    /// Returns a copy of this listener configured to execute asynchronously in a background thread.
    pub fn asyncExec(self: Listener) Listener {
        var copy = self;
        copy.async_dispatch = true;
        return copy;
    }
};

/// Subscribes `handler` to a single event (executes asynchronously by default).
///
/// Example:
/// ```zig
/// korent.Listen("user_registered", sendWelcomeEmail)
/// ```
pub fn Listen(comptime event_name: []const u8, handler: ListenerFn) Listener {
    const Storage = struct {
        const names = [_][]const u8{event_name};
    };
    return .{
        .events = &Storage.names,
        .handler = handler,
        .async_dispatch = true,
    };
}

/// Subscribes `handler` to a single event and runs it synchronously inline.
///
/// Example:
/// ```zig
/// korent.ListenSync("user_registered", assignDefaultRole)
/// ```
pub fn ListenSync(comptime event_name: []const u8, handler: ListenerFn) Listener {
    return Listen(event_name, handler).sync();
}

/// Subscribes `handler` to multiple event patterns (executes asynchronously by default).
///
/// Example:
/// ```zig
/// korent.ListenMany(&.{ "user_registered", "user_deleted" }, auditUserChange)
/// ```
pub fn ListenMany(events: []const []const u8, handler: ListenerFn) Listener {
    return .{
        .events = events,
        .handler = handler,
        .async_dispatch = true,
    };
}

/// Subscribes `handler` to multiple event patterns and runs it synchronously inline.
pub fn ListenManySync(events: []const []const u8, handler: ListenerFn) Listener {
    return .{
        .events = events,
        .handler = handler,
        .async_dispatch = false,
    };
}

/// Converts a comptime tuple of `Listener` values into a slice for `Config.listeners`.
///
/// Example:
/// ```zig
/// .listeners = korent.Listeners(.{
///     korent.Listen("user_registered", sendWelcomeEmail),
///     korent.ListenSync("user_registered", assignDefaultRole),
/// })
/// ```
pub fn Listeners(comptime listeners: anytype) []const Listener {
    const tuple = switch (@typeInfo(@TypeOf(listeners))) {
        .@"struct" => |t| if (t.is_tuple) t else @compileError("Listeners() expects a tuple literal"),
        else => @compileError("Listeners() expects a tuple literal"),
    };

    const ListenerStorage = struct {
        const items: [tuple.field_names.len]Listener = blk: {
            var result: [tuple.field_names.len]Listener = undefined;
            for (tuple.field_names, tuple.field_types, 0..) |field_name, field_type, i| {
                if (field_type != Listener) @compileError("Listeners() items must be Listener values");
                result[i] = @field(listeners, field_name);
            }
            break :blk result;
        };
    };

    return &ListenerStorage.items;
}

/// Returns `true` if `event_name` matches `pattern`.
/// Supports exact names (`"user_registered"`), global wildcard (`"*"`),
/// and prefix wildcards (`"user.*"` matches `"user.created"` and `"user.deleted"`).
pub fn matchesPattern(pattern: []const u8, event_name: []const u8) bool {
    if (std.mem.eql(u8, pattern, "*")) return true;
    if (pattern.len > 1 and pattern[pattern.len - 1] == '*') {
        return std.mem.startsWith(u8, event_name, pattern[0 .. pattern.len - 1]);
    }
    return std.mem.eql(u8, pattern, event_name);
}

const AsyncTask = struct {
    bus: *EventBus,
    handler: ListenerFn,
    name: []u8,
    payload: []u8,
    app: ?*lifecycle.AppState,
};

/// Thread-safe event bus managing static (`Config.listeners`) and dynamic (`bus.on(...)`)
/// observable listeners, supporting both inline synchronous and detached asynchronous dispatch.
pub const EventBus = struct {
    io: std.Io,
    allocator: std.mem.Allocator,
    app: ?*lifecycle.AppState = null,
    static_listeners: []const Listener = &.{},
    dynamic_listeners: std.ArrayList(Listener) = .empty,
    owned_event_slices: std.ArrayList([]const []const u8) = .empty,
    mutex: std.Io.Mutex = .init,
    in_flight: std.atomic.Value(usize) = .init(0),

    pub fn init(io: std.Io, allocator: std.mem.Allocator, static_listeners: []const Listener) EventBus {
        return .{
            .io = io,
            .allocator = allocator,
            .static_listeners = static_listeners,
        };
    }

    /// Waits for all in-flight async listeners to complete and releases bus resources.
    pub fn deinit(self: *EventBus) void {
        self.waitAll();
        for (self.owned_event_slices.items) |slice| {
            for (slice) |s| self.allocator.free(s);
            self.allocator.free(slice);
        }
        self.owned_event_slices.deinit(self.allocator);
        self.dynamic_listeners.deinit(self.allocator);
    }

    /// Dynamically subscribes an async listener to a single event pattern at runtime.
    pub fn on(self: *EventBus, event_name: []const u8, handler: ListenerFn) !void {
        try self.addDynamic(&.{event_name}, handler, true);
    }

    /// Dynamically subscribes a synchronous listener to a single event pattern at runtime.
    pub fn onSync(self: *EventBus, event_name: []const u8, handler: ListenerFn) !void {
        try self.addDynamic(&.{event_name}, handler, false);
    }

    /// Dynamically subscribes an async listener to multiple event patterns at runtime.
    pub fn onMany(self: *EventBus, events: []const []const u8, handler: ListenerFn) !void {
        try self.addDynamic(events, handler, true);
    }

    fn addDynamic(self: *EventBus, events: []const []const u8, handler: ListenerFn, async_dispatch: bool) !void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);

        const duped = try self.allocator.alloc([]const u8, events.len);
        var built: usize = 0;
        errdefer {
            for (duped[0..built]) |s| self.allocator.free(s);
            self.allocator.free(duped);
        }
        for (events, 0..) |ev, i| {
            duped[i] = try self.allocator.dupe(u8, ev);
            built += 1;
        }
        try self.owned_event_slices.append(self.allocator, duped);
        try self.dynamic_listeners.append(self.allocator, .{
            .events = duped,
            .handler = handler,
            .async_dispatch = async_dispatch,
        });
    }

    /// Emits `event_name` with an optional string/JSON `payload` to all matching listeners.
    pub fn emit(self: *EventBus, event_name: []const u8, payload: []const u8) !void {
        try self.emitInternal(null, event_name, payload);
    }

    /// Emits `event_name` with a JSON-serialized Zig value `value` to all matching listeners.
    pub fn emitJson(self: *EventBus, event_name: []const u8, value: anytype) !void {
        const json_str = try std.json.Stringify.valueAlloc(self.allocator, value, .{});
        defer self.allocator.free(json_str);
        try self.emitInternal(null, event_name, json_str);
    }

    /// Emits `event_name` from an active HTTP request context (sync listeners receive `event.ctx`).
    pub fn emitWithContext(self: *EventBus, ctx: *Context, event_name: []const u8, payload: []const u8) !void {
        try self.emitInternal(ctx, event_name, payload);
    }

    /// Emits `event_name` with a JSON-serialized Zig value from an active HTTP request context.
    pub fn emitJsonWithContext(self: *EventBus, ctx: *Context, event_name: []const u8, value: anytype) !void {
        const json_str = try std.json.Stringify.valueAlloc(ctx.arena, value, .{});
        try self.emitInternal(ctx, event_name, json_str);
    }

    /// Blocks until every spawned asynchronous listener thread has completed.
    pub fn waitAll(self: *EventBus) void {
        while (self.in_flight.load(.acquire) > 0) {
            std.Io.sleep(self.io, .fromMilliseconds(1), .awake) catch {};
        }
    }

    fn emitInternal(self: *EventBus, ctx: ?*Context, event_name: []const u8, payload: []const u8) !void {
        // Dispatch static listeners (no lock needed — immutable slice).
        for (self.static_listeners) |listener| {
            if (listenerMatches(listener, event_name)) {
                self.dispatchOne(listener, ctx, event_name, payload);
            }
        }

        // Snapshot matching dynamic listeners under lock so listeners themselves can safely emit or subscribe.
        self.mutex.lockUncancelable(self.io);
        const dyn_count = self.dynamic_listeners.items.len;
        if (dyn_count == 0) {
            self.mutex.unlock(self.io);
            return;
        }
        var snapshot: std.ArrayList(Listener) = .empty;
        for (self.dynamic_listeners.items) |listener| {
            if (listenerMatches(listener, event_name)) {
                snapshot.append(self.allocator, listener) catch {};
            }
        }
        self.mutex.unlock(self.io);
        defer snapshot.deinit(self.allocator);

        for (snapshot.items) |listener| {
            self.dispatchOne(listener, ctx, event_name, payload);
        }
    }

    fn listenerMatches(listener: Listener, event_name: []const u8) bool {
        for (listener.events) |pattern| {
            if (matchesPattern(pattern, event_name)) return true;
        }
        return false;
    }

    fn dispatchOne(self: *EventBus, listener: Listener, ctx: ?*Context, event_name: []const u8, payload: []const u8) void {
        if (!listener.async_dispatch) {
            var arena = std.heap.ArenaAllocator.init(self.allocator);
            defer arena.deinit();
            const ev = Event{
                .name = event_name,
                .payload = payload,
                .allocator = arena.allocator(),
                .io = self.io,
                .app = self.app,
                .ctx = ctx,
            };
            listener.handler(ev) catch |err| {
                if (!builtin.is_test) {
                    std.log.err("observable sync listener for '{s}' failed: {}", .{ event_name, err });
                }
            };
            return;
        }

        // Async path: own copies of event_name + payload so request arenas can be freed immediately.
        const task = self.allocator.create(AsyncTask) catch return;
        const name_copy = self.allocator.dupe(u8, event_name) catch {
            self.allocator.destroy(task);
            return;
        };
        const payload_copy = self.allocator.dupe(u8, payload) catch {
            self.allocator.free(name_copy);
            self.allocator.destroy(task);
            return;
        };
        task.* = .{
            .bus = self,
            .handler = listener.handler,
            .name = name_copy,
            .payload = payload_copy,
            .app = self.app,
        };

        _ = self.in_flight.fetchAdd(1, .acq_rel);
        const thread = std.Thread.spawn(.{}, runAsyncTask, .{task}) catch |err| {
            _ = self.in_flight.fetchSub(1, .acq_rel);
            self.allocator.free(name_copy);
            self.allocator.free(payload_copy);
            self.allocator.destroy(task);
            if (!builtin.is_test) {
                std.log.err("observable failed to spawn thread for '{s}': {}", .{ event_name, err });
            }
            return;
        };
        thread.detach();
    }

    fn runAsyncTask(task: *AsyncTask) void {
        const bus = task.bus;
        defer {
            bus.allocator.free(task.name);
            bus.allocator.free(task.payload);
            bus.allocator.destroy(task);
            _ = bus.in_flight.fetchSub(1, .acq_rel);
        }

        var arena = std.heap.ArenaAllocator.init(bus.allocator);
        defer arena.deinit();

        const ev = Event{
            .name = task.name,
            .payload = task.payload,
            .allocator = arena.allocator(),
            .io = bus.io,
            .app = task.app,
            .ctx = null,
        };
        task.handler(ev) catch |err| {
            if (!builtin.is_test) {
                std.log.err("observable async listener for '{s}' failed: {}", .{ task.name, err });
            }
        };
    }
};
