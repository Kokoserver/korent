//! Embedded CLI scaffold and migration templates loaded from `src/core/templates/`.

pub const gitignore = @embedFile("templates/gitignore.tmpl");
pub const build_zig_fmt = @embedFile("templates/build.zig.tmpl");

// Simple starter (`korent new <app-name> --simple`)
pub const simple_env_fmt = @embedFile("templates/simple/env.tmpl");
pub const simple_env_example = @embedFile("templates/simple/env.example.tmpl");
pub const simple_main_zig = @embedFile("templates/simple/main.zig.tmpl");

// Full modular starter (`korent new <app-name>`) — feature-based `src/apps/<domain>/` + `src/configs/`
pub const full_env_fmt = @embedFile("templates/full/env.tmpl");
pub const full_env_example = @embedFile("templates/full/env.example.tmpl");
pub const full_docker_compose = @embedFile("templates/full/docker-compose.yml.tmpl");
pub const full_main_zig = @embedFile("templates/full/main.zig.tmpl");
pub const full_urls_zig = @embedFile("templates/full/urls.zig.tmpl");
pub const full_settings_zig = @embedFile("templates/full/configs/settings.zig.tmpl");
pub const full_migrations_zig = @embedFile("templates/full/migrations/mod.zig.tmpl");
pub const full_middleware_zig = @embedFile("templates/full/middleware/mod.zig.tmpl");
pub const full_health_routes_zig = @embedFile("templates/full/apps/health/routes.zig.tmpl");
pub const full_accounts_mod_zig = @embedFile("templates/full/apps/accounts/mod.zig.tmpl");
pub const full_accounts_models_zig = @embedFile("templates/full/apps/accounts/models.zig.tmpl");
pub const full_accounts_schemas_zig = @embedFile("templates/full/apps/accounts/schemas.zig.tmpl");
pub const full_accounts_service_zig = @embedFile("templates/full/apps/accounts/service.zig.tmpl");
pub const full_accounts_listeners_zig = @embedFile("templates/full/apps/accounts/listeners.zig.tmpl");
pub const full_accounts_v1_handlers_zig = @embedFile("templates/full/apps/accounts/v1/handlers.zig.tmpl");
pub const full_accounts_v1_urls_zig = @embedFile("templates/full/apps/accounts/v1/urls.zig.tmpl");
pub const full_test_zig = @embedFile("templates/full/tests/api_test.zig.tmpl");
pub const full_build_test = @embedFile("templates/full/build-test.zig.tmpl");

// Laravel-style Blueprint migrations (`korent make:migration <name>`)
pub const migration_create_fmt = @embedFile("templates/migrations/create.zig.tmpl");
pub const migration_alter_fmt = @embedFile("templates/migrations/alter.zig.tmpl");
pub const migration_blank_fmt = @embedFile("templates/migrations/blank.zig.tmpl");
