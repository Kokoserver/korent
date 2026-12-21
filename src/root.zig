//! Public entrypoint for the Korent web framework.
//! Re-exports all configuration builders, routing extractors, ORM primitives,
//! auth helpers, storage backends, job queues, and testing utilities.

const std = @import("std");
const build_options = @import("build_options");

/// Framework semantic version synced automatically from `build.zig.zon`.
pub const version = build_options.version;
pub const config = @import("core/config.zig");
pub const cli = @import("core/cli.zig");
pub const dev = @import("core/dev.zig");
const router = @import("core/router.zig");
const context = @import("core/context.zig");

/// Application configuration types and declarative builder functions.
pub const Config = config.Config;
pub const Docs = config.Docs;
pub const Auth = config.Auth;
pub const Database = config.Database;
pub const DatabaseConfig = config.DatabaseConfig;
pub const Sqlite = config.Sqlite;
pub const Mysql = config.Mysql;
pub const LocalStorage = config.LocalStorage;
pub const S3 = config.S3;
pub const Redis = config.Redis;
pub const MemoryCache = config.MemoryCache;
pub const RedisCache = config.RedisCache;
pub const RedisCacheWith = config.RedisCacheWith;
pub const Cors = config.Cors;
pub const Csrf = config.Csrf;
pub const CsrfConfig = config.CsrfConfig;
pub const Compression = config.Compression;
pub const CompressionConfig = config.CompressionConfig;
pub const CompressionLevel = config.CompressionLevel;
pub const CompressionEncoding = config.CompressionEncoding;
pub const CustomEncoderFn = config.CustomEncoderFn;
pub const RateLimit = config.RateLimit;
pub const LiveKit = config.LiveKit;
pub const Templates = config.Templates;
pub const TemplatesConfig = config.TemplatesConfig;
pub const TemplateContextFn = config.TemplateContextFn;
pub const MiddlewareFn = config.MiddlewareFn;
pub const NotFoundFn = config.NotFoundFn;
pub const ErrorHandlerFn = config.ErrorHandlerFn;
pub const RetryPolicy = config.RetryPolicy;
pub const Worker = config.Worker;
pub const Workers = config.Workers;
pub const WorkerConfig = config.WorkerConfig;
pub const ScheduleFn = config.ScheduleFn;
pub const ScheduledJob = config.ScheduledJob;
pub const Schedule = config.Schedule;
pub const Schedules = config.Schedules;
pub const StartupFn = config.StartupFn;
pub const ShutdownFn = config.ShutdownFn;
pub const lifecycle = @import("core/lifecycle.zig");
pub const AppState = lifecycle.AppState;
pub const LifecycleFn = lifecycle.LifecycleFn;
pub const observables = @import("core/observables.zig");
pub const Event = observables.Event;
pub const EventBus = observables.EventBus;
pub const Listener = observables.Listener;
pub const ListenerFn = observables.ListenerFn;
pub const Listen = observables.Listen;
pub const ListenSync = observables.ListenSync;
pub const ListenMany = observables.ListenMany;
pub const ListenManySync = observables.ListenManySync;
pub const Listeners = observables.Listeners;

/// Request context, HTTP status constants, and response visibility wrapper.
pub const Context = context.Context;
pub const CookieOpts = context.CookieOpts;
pub const AuthTokens = context.AuthTokens;
pub const status = @import("core/status.zig");
pub const xml = @import("core/xml.zig");
pub const wrapPublic = context.wrapPublic;

/// Route constructors and comptime request extractors.
pub const Route = router.Route;
pub const NoContent = router.NoContent;
pub const StatusResponse = router.StatusResponse;
pub const Created = router.Created;
pub const Json = router.Json;
pub const Result = router.Result;
pub const Param = router.Param;
pub const Body = router.Body;
pub const XmlBody = router.XmlBody;
pub const Form = router.Form;
pub const QueryParams = router.QueryParams;
pub const AuthUser = router.AuthUser;
pub const RequireRole = router.RequireRole;
pub const RequirePermission = router.RequirePermission;
pub const CurrentUser = router.CurrentUser;
pub const loadUser = router.loadUser;
pub const Get = router.Get;
pub const Post = router.Post;
pub const Put = router.Put;
pub const Patch = router.Patch;
pub const Delete = router.Delete;
pub const Routes = router.Routes;
pub const Include = router.Include;
pub const Guard = router.Guard;
pub const Ws = router.Ws;
pub const Static = @import("core/static.zig").Static;
pub const StaticSpa = @import("core/static.zig").StaticSpa;
pub const static = @import("core/static.zig");
pub const multipart = @import("core/multipart.zig");
pub const MultipartForm = multipart.MultipartForm;
pub const MultipartFile = multipart.MultipartFile;
pub const MultipartOptions = multipart.ParseOptions;
pub const jsonLogFn = @import("core/logger.zig").jsonLogFn;
pub const logger = @import("core/logger.zig");
pub const Metrics = @import("core/metrics.zig").Metrics;
pub const MemoryRateLimiter = middleware.MemoryRateLimiter;
pub const errors = @import("core/errors.zig");
pub const flash = @import("core/flash.zig");
pub const FlashBag = flash.FlashBag;
pub const session = @import("core/session.zig");
pub const Session = session.Session;
pub const SessionConfig = session.SessionConfig;
pub const utils = @import("core/utils.zig");
pub const str = @import("core/str.zig");
pub const date = @import("core/date.zig");
pub const DateTime = date.DateTime;
pub const http = @import("core/http_client.zig");
pub const HttpClient = http.Client;
pub const smtp = @import("core/smtp.zig");
/// Kora: Korent's built-in HTML template engine (strict variables, escaped interpolation, control flow, slot components, and `url_for`).
pub const kora = @import("template/engine.zig");
pub const Kora = kora.Engine;
pub const KoraTemplate = kora.EmbeddedTemplate;
pub const TemplateContext = kora.TemplateContext;
pub const template = kora;
pub const TemplateEngine = kora.Engine;
pub const EmbeddedTemplate = kora.EmbeddedTemplate;
pub const middleware = @import("core/middleware.zig");
pub const csrfProtect = middleware.csrfProtect;
pub const securityHeaders = middleware.securityHeaders;
pub const SecurityHeadersOpts = middleware.SecurityHeadersOpts;

/// Built-in value types and comptime validation fields.
pub const Dict = @import("types/dict.zig").Dict;
pub const Uuid = @import("types/uuid.zig").Uuid;
pub const validation = @import("validation/fields.zig");
pub const Unwrapped = validation.Unwrapped;
pub const unwrap = validation.unwrap;

/// Authentication (HS256 JWT and Argon2id password hashing) and OpenAPI docs.
pub const jwt = @import("auth/jwt.zig");
pub const password = @import("auth/password.zig");
pub const oauth2 = @import("auth/oauth2.zig");
pub const openapi = @import("docs/openapi.zig");
pub const tsgen = @import("docs/tsgen.zig");
pub const valibot = @import("docs/valibot.zig");

/// Database pool, comptime ORM, query builder, schema builder, and migrations.
pub const Model = @import("db/model.zig").Model;
pub const ModelRegistry = @import("db/model.zig").ModelRegistry;
pub const LoadOptions = @import("db/model.zig").LoadOptions;
pub const Omit = @import("db/model.zig").Omit;
pub const Pick = @import("db/model.zig").Pick;
pub const Query = @import("db/query.zig").Query;
pub const Page = @import("db/query.zig").Page;
pub const CursorPage = @import("db/query.zig").CursorPage;
pub const OrderDir = @import("db/query.zig").OrderDir;
pub const transaction = @import("db/query.zig").transaction;
pub const Schema = @import("db/schema.zig").Schema;
pub const Blueprint = @import("db/schema.zig").Blueprint;
pub const Index = @import("db/schema.zig").Index;
pub const ModelSchema = @import("db/schema.zig").ModelSchema;
pub const Models = @import("db/schema.zig").Models;
pub const models = @import("db/schema.zig");
pub const migrate = @import("db/migrate.zig");
pub const Migration = migrate.Migration;
pub const Migrations = migrate.Migrations;
pub const autoMigration = migrate.autoMigration;
pub const Seeder = migrate.Seeder;
pub const SeederFn = migrate.SeederFn;
pub const Seed = migrate.Seed;
pub const Seeders = migrate.Seeders;
pub const db = @import("db/pool.zig");
pub const sqlite = @import("db/sqlite.zig");
pub const SqliteDriver = sqlite.SqliteDriver;
pub const mysql = @import("db/mysql.zig");
pub const MysqlDriver = mysql.MysqlDriver;
pub const Db = @import("db/database.zig").Database;
pub const RequestDatabase = @import("db/database.zig").RequestDatabase;
pub const Dialect = @import("db/database.zig").Dialect;
pub const DbValue = @import("db/database.zig").Value;
pub const DbRow = @import("db/database.zig").Row;

/// Storage backends, Redis background jobs, WebSockets, environment, and testing.
pub const Storage = @import("storage/storage.zig").Storage;
pub const LocalBackend = @import("storage/local.zig").LocalBackend;
pub const S3Backend = @import("storage/s3.zig").S3Backend;
pub const jobs = @import("jobs/queue.zig");
pub const JobQueue = jobs.JobQueue;
pub const CronExpr = jobs.CronExpr;
pub const redis = @import("jobs/redis.zig");
pub const RedisClient = redis.Client;
pub const Cache = @import("cache/cache.zig").Cache;
pub const MemoryCacheStore = @import("cache/cache.zig").MemoryCache;
pub const TestClient = @import("testing/client.zig").TestClient;
pub const Env = @import("core/env.zig").Env;
pub const WsHub = @import("realtime/websocket.zig").Hub;
pub const WsConn = @import("httpz").websocket.Conn;
pub const sse = @import("realtime/sse.zig");
pub const livekit = @import("realtime/livekit.zig");

/// Top-level Korent application handle created by `Korent(cfg)`.
pub const App = struct {
    cfg: Config,

    /// Registers `before_startup` hooks (each receives `*korent.AppState`). Chainable.
    pub fn beforeStartup(self: *App, hooks: []const LifecycleFn) *App {
        self.cfg.before_startup = hooks;
        return self;
    }

    /// Registers `after_startup` hooks (each receives `*korent.AppState`). Chainable.
    pub fn afterStartup(self: *App, hooks: []const LifecycleFn) *App {
        self.cfg.after_startup = hooks;
        return self;
    }

    /// Registers `before_shutdown` hooks (each receives `*korent.AppState`, runs in reverse order). Chainable.
    pub fn beforeShutdown(self: *App, hooks: []const LifecycleFn) *App {
        self.cfg.before_shutdown = hooks;
        return self;
    }

    /// Dispatches the CLI subcommand (`serve`, `worker`, `migrate`, `migrate:rollback`, `routes`).
    pub fn run(self: *App, init: std.process.Init) !void {
        try cli.dispatch(init, self.cfg);
    }

    /// Releases any application-level resources.
    pub fn deinit(_: *App) void {}
};

/// Creates a new Korent application instance from a declarative `Config`.
pub fn Korent(cfg: Config) App {
    return .{ .cfg = cfg };
}
