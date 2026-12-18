export type PresetKey = 'rest' | 'orm' | 'auth' | 'kora' | 'jobs';
export type OutputTab = 'http' | 'sql' | 'codegen' | 'kora' | 'cron';
export type Dialect = 'postgres' | 'sqlite' | 'mysql';

export interface Preset {
	id: PresetKey;
	label: string;
	icon: 'globe' | 'database' | 'shield' | 'layout' | 'clock';
	fileName: string;
	lang: 'zig' | 'kora';
	summary: string;
	defaultTab: OutputTab;
	code: string;
	sampleMethod: 'GET' | 'POST';
	samplePath: string;
	sampleBody: string;
	sampleRole: 'none' | 'user' | 'admin';
	sampleAcceptEncoding: string;
	sampleKoraContext: string;
}

export const PRESETS: Preset[] = [
	{
		id: 'rest',
		label: 'REST + Validation',
		icon: 'globe',
		fileName: 'src/apps/users/v1/handlers.zig',
		lang: 'zig',
		summary: 'Comptime field validators, OpenAPI 3.1, TypeScript + Valibot codegen, and zstd/gzip negotiation.',
		defaultTab: 'http',
		sampleMethod: 'POST',
		samplePath: '/api/v1/users',
		sampleRole: 'admin',
		sampleAcceptEncoding: 'zstd, gzip, deflate',
		sampleBody: JSON.stringify(
			{
				username: 'ada_lovelace',
				email: 'ada@korent.dev',
				slug: 'ada-lovelace',
				age: 29
			},
			null,
			2
		),
		sampleKoraContext: '{}',
		code: `const korent = @import("korent");
const v = korent.validation;

const CreateUser = struct {
    username: v.StringField(.{ .min_len = 3, .max_len = 30 }),
    email: v.EmailField,
    slug: v.SlugField(.{ .max_len = 40 }),
    age: v.IntField(i32, .{ .min = 13, .max = 120 }),
    bio: ?v.StringField(.{ .max_len = 280 }) = null,
};

fn createUser(ctx: *korent.Context, body: korent.Body(CreateUser)) !void {
    try ctx.created(.{
        .id = korent.Uuid.v4(ctx.io),
        .username = body.data.username.value,
        .email = body.data.email.value,
        .slug = body.data.slug.value,
        .age = body.data.age.value,
    });
}

// Mounted route with Observable event emitter:
// korent.Post("/api/v1/users", createUser).emit("user.created").tag("Users")`
	},
	{
		id: 'orm',
		label: 'Multi-DB ORM',
		icon: 'database',
		fileName: 'src/apps/blog/models.zig',
		lang: 'zig',
		summary: 'Define structs once -> generate PostgreSQL, SQLite3 & MySQL DDL, ForeignKeys, and hidden-field-safe SQL.',
		defaultTab: 'sql',
		sampleMethod: 'GET',
		samplePath: '/api/v1/posts',
		sampleRole: 'user',
		sampleAcceptEncoding: 'zstd, gzip',
		sampleBody: '{}',
		sampleKoraContext: '{}',
		code: `const korent = @import("korent");
const m = korent.models;

const User = struct {
    pub const table_name = "users";
    pub const hidden = &.{"password_hash"};

    id: m.UuidField(.{ .primary_key = true, .default = korent.Uuid.v4 }),
    username: m.CharField(.{ .min_len = 3, .max_len = 30, .unique = true }),
    email: m.EmailField(.{ .unique = true }),
    password_hash: m.TextField(.{}),
    is_active: m.BoolField(.{ .default = true }),
};

const Post = struct {
    pub const table_name = "posts";

    id: m.UuidField(.{ .primary_key = true, .default = korent.Uuid.v4 }),
    user_id: m.ForeignKey(User, .{ .on_delete = .cascade, .index = true }),
    title: m.CharField(.{ .min_len = 3, .max_len = 160 }),
    slug: m.SlugField(.{ .unique = true }),
    published: m.BoolField(.{ .default = false }),
    views: m.IntField(i64, .{ .default = 0 }),
};`
	},
	{
		id: 'auth',
		label: 'RBAC + Observables',
		icon: 'shield',
		fileName: 'src/apps/billing/v1/handlers.zig',
		lang: 'zig',
		summary: 'HS256 JWT role guards (`RequireRole`), validated payloads, and reactive `.emit(...)` event listeners.',
		defaultTab: 'http',
		sampleMethod: 'POST',
		samplePath: '/api/v1/billing/refunds',
		sampleRole: 'admin',
		sampleAcceptEncoding: 'zstd, gzip',
		sampleBody: JSON.stringify(
			{
				invoice_id: 'inv_0194b8c2',
				amount_cents: 4900,
				reason: 'Duplicate charge refunded'
			},
			null,
			2
		),
		sampleKoraContext: '{}',
		code: `const korent = @import("korent");
const v = korent.validation;

const RefundRequest = struct {
    invoice_id: v.StringField(.{ .min_len = 4, .max_len = 64 }),
    amount_cents: v.IntField(i64, .{ .min = 100, .max = 500000 }),
    reason: v.StringField(.{ .min_len = 5, .max_len = 240 }),
};

fn issueRefund(
    ctx: *korent.Context,
    admin: korent.RequireRole("admin"),
    body: korent.Body(RefundRequest),
) !void {
    try ctx.created(.{
        .refund_id = korent.Uuid.v4(ctx.io),
        .approved_by = admin.sub,
        .invoice_id = body.data.invoice_id.value,
        .amount_cents = body.data.amount_cents.value,
    });
}

// korent.Post("/api/v1/billing/refunds", issueRefund).emit("billing.refunded").tag("Billing")`
	},
	{
		id: 'kora',
		label: 'Kora Templates',
		icon: 'layout',
		fileName: 'templates/dashboard.kora.html',
		lang: 'kora',
		summary: 'Strict server-side templates with auto HTML escaping, filters, @if/@else/@for, and built-in CSRF.',
		defaultTab: 'kora',
		sampleMethod: 'GET',
		samplePath: '/dashboard',
		sampleRole: 'user',
		sampleAcceptEncoding: 'zstd, gzip',
		sampleBody: '{}',
		sampleKoraContext: JSON.stringify(
			{
				user: { name: 'Ada Lovelace', role: 'admin', is_admin: true },
				posts: [
					{ title: 'Zero-Allocation Routing in Zig 0.17', views: 1420, published: true },
					{ title: 'Pure-Zig RFC 8878 Zstandard Compression', views: 980, published: true },
					{ title: 'Pooled & TLS MySQL Driver Internals', views: 410, published: false }
				]
			},
			null,
			2
		),
		code: `<section class="kora-card">
  <header class="kora-head">
    <h2>Welcome, {user.name}!</h2>
    @if (user.is_admin)
      <span class="kora-pill">{user.role | upper}</span>
    @else
      <span class="kora-pill">MEMBER</span>
    @endif
  </header>

  <ul class="kora-list">
    @for (post in posts)
      <li>
        <strong>{post.title}</strong>
        <span>{post.views} views</span>
      </li>
    @endfor
  </ul>

  <form method="POST" action="/posts" class="kora-form">
    {! csrf_field() !}
    <button type="submit">Publish New Post</button>
  </form>
</section>`
	},
	{
		id: 'jobs',
		label: 'Jobs & Cron',
		icon: 'clock',
		fileName: 'src/configs/schedules.zig',
		lang: 'zig',
		summary: 'Redis background queues with exponential backoff retries, DLQ, and pure-Zig 5-field UTC cron schedules.',
		defaultTab: 'cron',
		sampleMethod: 'GET',
		samplePath: '/metrics',
		sampleRole: 'admin',
		sampleAcceptEncoding: 'zstd, gzip',
		sampleBody: '{}',
		sampleKoraContext: '{}',
		code: `const korent = @import("korent");

pub const workers = korent.Workers(.{
    korent.Worker("emails", sendWelcomeEmail).withRetry(.{
        .max_retries = 5,
        .base_delay_secs = 10,
        .max_delay_secs = 600,
    }),
    korent.Worker("webhooks", deliverWebhook).withRetry(.{
        .max_retries = 8,
        .base_delay_secs = 5,
        .dead_letter_suffix = ":dead",
    }),
});

pub const schedules = korent.Schedules(.{
    korent.Schedule("cleanup_sessions", "*/15 * * * *", cleanupSessions),
    korent.Schedule("daily_digest", "0 8 * * *", sendDailyDigest),
    korent.Schedule("weekly_billing", "30 9 * * 1", runWeeklyBilling),
});`
	}
];

export interface ParsedField {
	name: string;
	kind: 'uuid' | 'string' | 'email' | 'slug' | 'url' | 'text' | 'int' | 'float' | 'bool' | 'fk';
	fkTarget?: string;
	onDelete?: string;
	nullable: boolean;
	primaryKey: boolean;
	unique: boolean;
	indexed: boolean;
	minLen?: number;
	maxLen?: number;
	min?: number;
	max?: number;
	defaultVal?: string;
}

export interface ParsedStruct {
	structName: string;
	tableName: string;
	hidden: string[];
	fields: ParsedField[];
}

export interface ParsedProgram {
	structs: ParsedStruct[];
	requiredRole: string | null;
	emittedEvents: string[];
	routeMethod: string | null;
	routePath: string | null;
	schedules: { name: string; cron: string; handler: string }[];
	workers: { queue: string; handler: string; maxRetries: number; baseDelay: number; maxDelay: number }[];
}

export function parseKorentProgram(code: string): ParsedProgram {
	const structs: ParsedStruct[] = [];
	const structRegex = /const\s+(\w+)\s*=\s*struct\s*\{([\s\S]*?)\};/g;
	let sm: RegExpExecArray | null;

	while ((sm = structRegex.exec(code)) !== null) {
		const structName = sm[1];
		const body = sm[2];
		const tableMatch = body.match(/table_name\s*=\s*"([^"]+)"/);
		const tableName = tableMatch?.[1] ?? `${structName.toLowerCase()}s`;

		const hiddenMatch = body.match(/hidden\s*=\s*&\.\{([^}]*)\}/);
		const hidden = hiddenMatch
			? Array.from(hiddenMatch[1].matchAll(/"([^"]+)"/g)).map((m) => m[1])
			: [];

		const fields: ParsedField[] = [];
		for (const rawLine of body.split('\n')) {
			const line = rawLine.trim();
			if (!line || line.startsWith('//') || line.startsWith('pub const') || line.startsWith('pub fn')) continue;
			const fm = line.match(/^(\w+)\s*:\s*(\??)\s*([a-zA-Z0-9_.()]+)\s*(.*)$/);
			if (!fm) continue;
			const [, name, opt, typeExpr, rest] = fm;
			const full = `${typeExpr} ${rest}`;

			let kind: ParsedField['kind'] | null = null;
			let fkTarget: string | undefined;
			let onDelete: string | undefined;

			if (full.includes('ForeignKey')) {
				kind = 'fk';
				const fkMatch = full.match(/ForeignKey\(\s*(\w+)/);
				fkTarget = fkMatch?.[1];
				const delMatch = full.match(/\.on_delete\s*=\s*\.(\w+)/);
				onDelete = delMatch?.[1];
			} else if (full.includes('UuidField')) kind = 'uuid';
			else if (full.includes('EmailField')) kind = 'email';
			else if (full.includes('SlugField')) kind = 'slug';
			else if (full.includes('UrlField')) kind = 'url';
			else if (full.includes('TextField')) kind = 'text';
			else if (full.includes('IntField')) kind = 'int';
			else if (full.includes('FloatField')) kind = 'float';
			else if (full.includes('BoolField')) kind = 'bool';
			else if (full.includes('CharField') || full.includes('StringField')) kind = 'string';

			if (!kind) continue;

			const num = (re: RegExp) => {
				const hit = full.match(re);
				return hit ? Number(hit[1]) : undefined;
			};

			let defaultVal: string | undefined;
			const defMatch = full.match(/\.default\s*=\s*([^,}]+)/);
			if (defMatch) defaultVal = defMatch[1].trim();

			fields.push({
				name,
				kind,
				fkTarget,
				onDelete,
				nullable: opt === '?',
				primaryKey: full.includes('.primary_key = true'),
				unique: full.includes('.unique = true'),
				indexed: full.includes('.index = true'),
				minLen: num(/\.min_len\s*=\s*(\d+)/),
				maxLen: num(/\.max_len\s*=\s*(\d+)/),
				min: num(/\.min\s*=\s*(-?\d+)/),
				max: num(/\.max\s*=\s*(-?\d+)/),
				defaultVal
			});
		}
		if (fields.length > 0) {
			structs.push({ structName, tableName, hidden, fields });
		}
	}

	const roleMatch = code.match(/RequireRole\(\s*"([^"]+)"\s*\)/);
	const emittedEvents = Array.from(code.matchAll(/\.emit\(\s*"([^"]+)"\s*\)/g)).map((m) => m[1]);
	const routeMatch = code.match(/korent\.(Get|Post|Put|Patch|Delete)\(\s*"([^"]+)"/);

	const schedules = Array.from(
		code.matchAll(/Schedule\(\s*"([^"]+)"\s*,\s*"([^"]+)"\s*,\s*(\w+)\s*\)/g)
	).map((m) => ({ name: m[1], cron: m[2], handler: m[3] }));

	const workers = Array.from(
		code.matchAll(
			/Worker\(\s*"([^"]+)"\s*,\s*(\w+)\s*\)(?:\.withRetry\(\.\{([\s\S]*?)\}\))?/g
		)
	).map((m) => {
		const opts = m[3] ?? '';
		const maxRetries = Number(opts.match(/\.max_retries\s*=\s*(\d+)/)?.[1] ?? 3);
		const baseDelay = Number(opts.match(/\.base_delay_secs\s*=\s*(\d+)/)?.[1] ?? 5);
		const maxDelay = Number(opts.match(/\.max_delay_secs\s*=\s*(\d+)/)?.[1] ?? 3600);
		return { queue: m[1], handler: m[2], maxRetries, baseDelay, maxDelay };
	});

	return {
		structs,
		requiredRole: roleMatch?.[1] ?? null,
		emittedEvents,
		routeMethod: routeMatch ? routeMatch[1].toUpperCase() : null,
		routePath: routeMatch?.[2] ?? null,
		schedules,
		workers
	};
}

export function generateSqlDdlAndQueries(program: ParsedProgram, dialect: Dialect): { ddl: string; queries: string } {
	if (program.structs.length === 0) {
		return {
			ddl: '-- Define a Korent Model or validation struct in the editor to generate SQL DDL.',
			queries: '-- ORM queries will appear here once a struct is detected.'
		};
	}

	const tableByStruct = new Map(program.structs.map((s) => [s.structName, s.tableName]));
	const ddlBlocks: string[] = [];
	const queryBlocks: string[] = [];

	for (const s of program.structs) {
		const cols: string[] = [];
		const indexes: string[] = [];

		for (const f of s.fields) {
			let colType = 'TEXT';
			if (dialect === 'postgres') {
				if (f.kind === 'uuid' || f.kind === 'fk') colType = 'UUID';
				else if (f.kind === 'string' || f.kind === 'email' || f.kind === 'slug' || f.kind === 'url') {
					colType = `VARCHAR(${f.maxLen ?? 255})`;
				} else if (f.kind === 'int') colType = 'BIGINT';
				else if (f.kind === 'float') colType = 'DOUBLE PRECISION';
				else if (f.kind === 'bool') colType = 'BOOLEAN';
			} else if (dialect === 'sqlite') {
				if (f.kind === 'int' || f.kind === 'bool') colType = 'INTEGER';
				else if (f.kind === 'float') colType = 'REAL';
				else colType = 'TEXT';
			} else {
				if (f.kind === 'uuid' || f.kind === 'fk') colType = 'BINARY(16)';
				else if (f.kind === 'string' || f.kind === 'email' || f.kind === 'slug' || f.kind === 'url') {
					colType = `VARCHAR(${f.maxLen ?? 255})`;
				} else if (f.kind === 'int') colType = 'BIGINT';
				else if (f.kind === 'float') colType = 'DOUBLE';
				else if (f.kind === 'bool') colType = 'TINYINT(1)';
			}

			const parts = [`  ${f.name} ${colType}`];
			if (f.primaryKey) parts.push('PRIMARY KEY');
			if (!f.nullable && !f.primaryKey) parts.push('NOT NULL');
			if (f.unique) parts.push('UNIQUE');

			if (f.defaultVal && !f.defaultVal.includes('Uuid.v4')) {
				if (f.defaultVal === 'true' || f.defaultVal === 'false') {
					parts.push(
						dialect === 'postgres'
							? `DEFAULT ${f.defaultVal.toUpperCase()}`
							: `DEFAULT ${f.defaultVal === 'true' ? '1' : '0'}`
					);
				} else if (/^-?\d+(\.\d+)?$/.test(f.defaultVal)) {
					parts.push(`DEFAULT ${f.defaultVal}`);
				}
			}

			if (f.kind === 'fk' && f.fkTarget) {
				const refTable = tableByStruct.get(f.fkTarget) ?? `${f.fkTarget.toLowerCase()}s`;
				const onDel = f.onDelete ? ` ON DELETE ${f.onDelete.toUpperCase()}` : '';
				parts.push(`REFERENCES ${refTable}(id)${onDel}`);
			}

			if (f.indexed) {
				indexes.push(`CREATE INDEX IF NOT EXISTS idx_${s.tableName}_${f.name} ON ${s.tableName} (${f.name});`);
			}
			cols.push(parts.join(' '));
		}

		const suffix = dialect === 'mysql' ? '\n) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;' : '\n);';
		ddlBlocks.push(`CREATE TABLE IF NOT EXISTS ${s.tableName} (\n${cols.join(',\n')}${suffix}`);
		if (indexes.length > 0) ddlBlocks.push(indexes.join('\n'));

		// Generated comptime ORM queries (with hidden columns stripped)
		const publicCols = s.fields.filter((f) => !s.hidden.includes(f.name)).map((f) => f.name);
		const p1 = dialect === 'postgres' ? '$1' : '?';
		const insertCols = s.fields.map((f) => f.name);
		const insertParams = insertCols.map((_, idx) => (dialect === 'postgres' ? `$${idx + 1}` : '?')).join(', ');
		const returning = dialect === 'mysql' ? '' : ` RETURNING ${publicCols.join(', ')}`;

		queryBlocks.push(
			`-- Model(${s.structName}).findById(ctx.db, id)${s.hidden.length ? ` (strips hidden: ${s.hidden.join(', ')})` : ''}\nSELECT ${publicCols.join(', ')}\nFROM ${s.tableName}\nWHERE id = ${p1} LIMIT 1;\n\n-- Model(${s.structName}).create(ctx.db, input)\nINSERT INTO ${s.tableName} (${insertCols.join(', ')})\nVALUES (${insertParams})${returning};`
		);
	}

	return {
		ddl: ddlBlocks.join('\n\n'),
		queries: queryBlocks.join('\n\n')
	};
}

export function generateCodegen(
	program: ParsedProgram,
	method: string,
	path: string
): { tsClient: string; valibot: string; openapiJson: string } {
	const primary = program.structs[0];
	if (!primary) {
		return {
			tsClient: '// Define a request/model struct in the editor to generate a TypeScript client.',
			valibot: '// Define a request/model struct in the editor to generate Valibot v1 schemas.',
			openapiJson: JSON.stringify({ openapi: '3.1.0', info: { title: 'Korent API', version: __KORENT_VERSION__ }, paths: {} }, null, 2)
		};
	}

	const schemas: Record<string, unknown> = {};
	const tsInterfaces: string[] = [];
	const valibotBlocks: string[] = [];

	for (const s of program.structs) {
		const props: Record<string, Record<string, unknown>> = {};
		const required: string[] = [];
		const tsLines: string[] = [];
		const vbLines: string[] = [];

		for (const f of s.fields) {
			if (s.hidden.includes(f.name)) continue;
			const schema: Record<string, unknown> = {};
			let tsType = 'string';
			let vbExpr = 'v.string()';

			if (f.kind === 'int' || f.kind === 'float') {
				schema.type = f.kind === 'int' ? 'integer' : 'number';
				tsType = 'number';
				const pipes = ['v.number()'];
				if (f.kind === 'int') pipes.push('v.integer()');
				if (f.min !== undefined) {
					schema.minimum = f.min;
					pipes.push(`v.minValue(${f.min})`);
				}
				if (f.max !== undefined) {
					schema.maximum = f.max;
					pipes.push(`v.maxValue(${f.max})`);
				}
				vbExpr = pipes.length === 1 ? pipes[0] : `v.pipe(${pipes.join(', ')})`;
			} else if (f.kind === 'bool') {
				schema.type = 'boolean';
				tsType = 'boolean';
				vbExpr = 'v.boolean()';
			} else {
				schema.type = 'string';
				const pipes = ['v.string()'];
				if (f.kind === 'email') {
					schema.format = 'email';
					pipes.push('v.email()');
				} else if (f.kind === 'uuid' || f.kind === 'fk') {
					schema.format = 'uuid';
					pipes.push('v.uuid()');
				} else if (f.kind === 'url') {
					schema.format = 'uri';
					pipes.push('v.url()');
				} else if (f.kind === 'slug') {
					schema.pattern = '^[a-z0-9]+(?:-[a-z0-9]+)*$';
					pipes.push('v.regex(/^[a-z0-9]+(?:-[a-z0-9]+)*$/)');
				}
				if (f.minLen !== undefined) {
					schema.minLength = f.minLen;
					pipes.push(`v.minLength(${f.minLen})`);
				}
				if (f.maxLen !== undefined) {
					schema.maxLength = f.maxLen;
					pipes.push(`v.maxLength(${f.maxLen})`);
				}
				vbExpr = pipes.length === 1 ? pipes[0] : `v.pipe(${pipes.join(', ')})`;
			}

			if (f.nullable) vbExpr = `v.nullish(${vbExpr})`;
			else required.push(f.name);

			props[f.name] = schema;
			tsLines.push(`  ${f.name}${f.nullable ? '?' : ''}: ${tsType};`);
			vbLines.push(`  ${f.name}: ${vbExpr},`);
		}

		schemas[s.structName] = { type: 'object', required, properties: props };
		tsInterfaces.push(`export interface ${s.structName} {\n${tsLines.join('\n')}\n}`);
		valibotBlocks.push(
			`export const ${s.structName}Schema = v.object({\n${vbLines.join('\n')}\n});\nexport type ${s.structName} = v.InferOutput<typeof ${s.structName}Schema>;`
		);
	}

	const fnName = `${method.toLowerCase()}${primary.structName}`;
	const authHeader = program.requiredRole
		? `\n      Authorization: \`Bearer \${token}\`,`
		: '';
	const tsClient = `// Auto-generated by \`korent gen:ts\`
${tsInterfaces.join('\n\n')}

export async function ${fnName}(${method === 'POST' ? `body: ${primary.structName}` : ''}${program.requiredRole ? (method === 'POST' ? ', token: string' : 'token: string') : ''}) {
  const res = await fetch("${path}", {
    method: "${method}",
    headers: {
      "Content-Type": "application/json",${authHeader}
    },${method === 'POST' ? '\n    body: JSON.stringify(body),' : ''}
  });
  if (!res.ok) throw new Error(\`HTTP \${res.status}\`);
  return res.json();
}`;

	const valibot = `// Auto-generated by \`korent gen:valibot\`
import * as v from "valibot";

${valibotBlocks.join('\n\n')}`;

	const openapi = {
		openapi: '3.1.0',
		info: { title: 'Korent API', version: __KORENT_VERSION__ },
		paths: {
			[path]: {
				[method.toLowerCase()]: {
					...(program.requiredRole ? { security: [{ bearerAuth: [] }], 'x-korent-role': program.requiredRole } : {}),
					...(program.emittedEvents.length ? { 'x-korent-emits': program.emittedEvents } : {}),
					...(method === 'POST'
						? {
								requestBody: {
									required: true,
									content: {
										'application/json': {
											schema: { $ref: `#/components/schemas/${primary.structName}` }
										}
									}
								}
							}
						: {}),
					responses: {
						[method === 'POST' ? '201' : '200']: { description: 'Success' },
						...(program.requiredRole ? { '401': { description: 'Unauthorized' }, '403': { description: 'Forbidden' } } : {}),
						'422': { description: 'Validation Error' }
					}
				}
			}
		},
		components: { schemas }
	};

	return {
		tsClient,
		valibot,
		openapiJson: JSON.stringify(openapi, null, 2)
	};
}

export interface PipelineStep {
	stage: string;
	status: 'pass' | 'fail' | 'info';
	detail: string;
	us: number;
}

export interface HttpSimResult {
	status: number;
	headers: Record<string, string>;
	body: string;
	rawBytes: number;
	wireBytes: number;
	encoding: string | null;
	pipeline: PipelineStep[];
}

function negotiateEncoding(ae: string): string | null {
	const items = ae
		.split(',')
		.map((part) => {
			const [nameRaw, ...params] = part.trim().split(';');
			const name = nameRaw.trim().toLowerCase();
			let q = 1.0;
			for (const p of params) {
				const m = p.trim().match(/^q\s*=\s*([0-9.]+)$/i);
				if (m) q = Number(m[1]);
			}
			return { name, q };
		})
		.filter((x) => x.q > 0);

	const order = ['zstd', 'gzip', 'deflate'];
	let best: string | null = null;
	let bestQ = 0;
	for (const enc of order) {
		const found = items.find((i) => i.name === enc) ?? items.find((i) => i.name === '*');
		if (found && found.q > bestQ) {
			bestQ = found.q;
			best = enc;
		}
	}
	return best;
}

export function simulateHttpRequest(
	program: ParsedProgram,
	opts: { method: string; path: string; body: string; acceptEncoding: string; role: 'none' | 'user' | 'admin' }
): HttpSimResult {
	const pipeline: PipelineStep[] = [
		{ stage: 'Request ID & OWASP Headers', status: 'pass', detail: 'X-Request-ID attached', us: 4 },
		{ stage: 'CORS & Rate Limiter', status: 'pass', detail: 'Within window (99/100 remaining)', us: 11 }
	];

	if (program.requiredRole) {
		if (opts.role === 'none') {
			pipeline.push({ stage: `RequireRole("${program.requiredRole}")`, status: 'fail', detail: 'Missing Bearer token / cookie', us: 6 });
			const body = JSON.stringify({ error: 'Unauthorized', message: 'Missing or invalid JWT credentials' }, null, 2);
			return {
				status: 401,
				headers: { 'content-type': 'application/json; charset=utf-8', 'www-authenticate': 'Bearer' },
				body,
				rawBytes: body.length,
				wireBytes: body.length,
				encoding: null,
				pipeline
			};
		}
		if (opts.role !== program.requiredRole) {
			pipeline.push({
				stage: `RequireRole("${program.requiredRole}")`,
				status: 'fail',
				detail: `JWT role "${opts.role}" lacks "${program.requiredRole}"`,
				us: 9
			});
			const body = JSON.stringify(
				{ error: 'Forbidden', message: `Requires role "${program.requiredRole}", got "${opts.role}"` },
				null,
				2
			);
			return {
				status: 403,
				headers: { 'content-type': 'application/json; charset=utf-8' },
				body,
				rawBytes: body.length,
				wireBytes: body.length,
				encoding: null,
				pipeline
			};
		}
		pipeline.push({ stage: `RequireRole("${program.requiredRole}")`, status: 'pass', detail: `HS256 verified (role=${opts.role})`, us: 18 });
	}

	const primary = program.structs[0];
	let responsePayload: Record<string, unknown>;
	let status = opts.method === 'POST' ? 201 : 200;

	if (opts.method === 'POST') {
		let parsedJson: Record<string, unknown>;
		try {
			parsedJson = JSON.parse(opts.body);
		} catch {
			pipeline.push({ stage: 'Body Parser', status: 'fail', detail: 'Malformed JSON syntax', us: 7 });
			const body = JSON.stringify({ error: 'Bad Request', message: 'Invalid JSON request body' }, null, 2);
			return {
				status: 400,
				headers: { 'content-type': 'application/json; charset=utf-8' },
				body,
				rawBytes: body.length,
				wireBytes: body.length,
				encoding: null,
				pipeline
			};
		}

		const errors: { field: string; rule: string; message: string }[] = [];
		if (primary) {
			for (const f of primary.fields) {
				if (f.primaryKey) continue;
				const val = parsedJson[f.name];
				if ((val === undefined || val === null) && !f.nullable) {
					errors.push({ field: f.name, rule: 'required', message: 'field is required' });
					continue;
				}
				if (val === undefined || val === null) continue;

				if (f.kind === 'email' && (typeof val !== 'string' || !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(val))) {
					errors.push({ field: f.name, rule: 'email', message: 'must be a valid email address' });
				} else if (f.kind === 'slug' && (typeof val !== 'string' || !/^[a-z0-9]+(?:-[a-z0-9]+)*$/.test(val))) {
					errors.push({ field: f.name, rule: 'slug', message: 'must be lowercase alphanumeric hyphenated slug' });
				} else if ((f.kind === 'string' || f.kind === 'text') && typeof val === 'string') {
					if (f.minLen !== undefined && val.length < f.minLen) {
						errors.push({ field: f.name, rule: 'min_len', message: `must be at least ${f.minLen} characters` });
					}
					if (f.maxLen !== undefined && val.length > f.maxLen) {
						errors.push({ field: f.name, rule: 'max_len', message: `must be at most ${f.maxLen} characters` });
					}
				} else if (f.kind === 'int') {
					if (typeof val !== 'number' || !Number.isInteger(val)) {
						errors.push({ field: f.name, rule: 'integer', message: 'must be an integer' });
					} else {
						if (f.min !== undefined && val < f.min) {
							errors.push({ field: f.name, rule: 'min', message: `must be >= ${f.min}` });
						}
						if (f.max !== undefined && val > f.max) {
							errors.push({ field: f.name, rule: 'max', message: `must be <= ${f.max}` });
						}
					}
				}
			}
		}

		if (errors.length > 0) {
			pipeline.push({ stage: `Body(${primary?.structName ?? 'T'}) Validator`, status: 'fail', detail: `${errors.length} validation error(s)`, us: 14 });
			const body = JSON.stringify({ error: 'Validation failed', details: errors }, null, 2);
			return {
				status: 422,
				headers: { 'content-type': 'application/json; charset=utf-8' },
				body,
				rawBytes: body.length,
				wireBytes: body.length,
				encoding: null,
				pipeline
			};
		}

		pipeline.push({ stage: `Body(${primary?.structName ?? 'T'}) Validator`, status: 'pass', detail: 'All comptime rules satisfied', us: 12 });
		responsePayload = {
			id: '0194b8c2-7f1a-7c4d-9a2e-6d8f0b123456',
			...(program.requiredRole ? { approved_by: `usr_${opts.role}_01` } : {}),
			...parsedJson
		};
	} else {
		pipeline.push({ stage: 'Route Handler', status: 'pass', detail: `Matched ${opts.method} ${opts.path}`, us: 22 });
		responsePayload = {
			status: 'ok',
			route: opts.path,
			models: program.structs.map((s) => s.tableName)
		};
	}

	if (program.emittedEvents.length > 0) {
		for (const ev of program.emittedEvents) {
			pipeline.push({ stage: 'Observables EventBus', status: 'info', detail: `Emitted "${ev}" (status ${status} < 400)`, us: 5 });
		}
	}

	const body = JSON.stringify(responsePayload, null, 2);
	const enc = negotiateEncoding(opts.acceptEncoding);
	const ratio = enc === 'zstd' ? 0.56 : enc === 'gzip' ? 0.64 : enc === 'deflate' ? 0.67 : 1.0;
	const wireBytes = enc ? Math.max(24, Math.round(body.length * ratio)) : body.length;

	const headers: Record<string, string> = {
		'content-type': 'application/json; charset=utf-8',
		vary: 'Accept-Encoding',
		'x-content-type-options': 'nosniff',
		'x-request-id': 'req_0194b8c27f1a'
	};
	if (enc) {
		headers['content-encoding'] = enc;
		pipeline.push({
			stage: 'Compression Middleware',
			status: 'pass',
			detail: `Negotiated ${enc} (${body.length} B -> ${wireBytes} B)`,
			us: enc === 'zstd' ? 19 : 27
		});
	} else {
		pipeline.push({ stage: 'Compression Middleware', status: 'info', detail: 'Uncompressed (identity)', us: 2 });
	}

	return { status, headers, body, rawBytes: body.length, wireBytes, encoding: enc, pipeline };
}

function escapeHtml(raw: string): string {
	return raw
		.replace(/&/g, '&amp;')
		.replace(/</g, '&lt;')
		.replace(/>/g, '&gt;')
		.replace(/"/g, '&quot;')
		.replace(/'/g, '&#39;');
}

function resolvePath(scope: Record<string, unknown>, expr: string): unknown {
	const parts = expr.trim().split('.');
	let cur: unknown = scope;
	for (const p of parts) {
		if (cur && typeof cur === 'object' && p in (cur as Record<string, unknown>)) {
			cur = (cur as Record<string, unknown>)[p];
		} else {
			return undefined;
		}
	}
	return cur;
}

function evalKoraExpr(scope: Record<string, unknown>, rawExpr: string): string {
	const [pathPart, ...filters] = rawExpr.split('|').map((s) => s.trim());
	let val = resolvePath(scope, pathPart);
	let str = val === undefined || val === null ? '' : String(val);

	for (const f of filters) {
		if (f === 'upper') str = str.toUpperCase();
		else if (f === 'lower') str = str.toLowerCase();
		else if (f === 'trim') str = str.trim();
		else if (f === 'length') str = String(Array.isArray(val) ? val.length : str.length);
	}
	return str;
}

export function evaluateKoraTemplate(template: string, contextJson: string): { html: string; error: string | null } {
	let ctx: Record<string, unknown>;
	try {
		ctx = JSON.parse(contextJson);
	} catch {
		return { html: '', error: 'Invalid JSON in Template Context' };
	}

	function renderBlock(src: string, scope: Record<string, unknown>): string {
		let out = src;

		// @if (cond) ... @else ... @endif
		out = out.replace(
			/@if\s*\(([^)]+)\)([\s\S]*?)@endif/g,
			(_, cond: string, body: string) => {
				const [trueBranch, falseBranch = ''] = body.split('@else');
				const val = resolvePath(scope, cond.trim());
				return renderBlock(val ? trueBranch : falseBranch, scope);
			}
		);

		// @for (item in list) ... @endfor
		out = out.replace(
			/@for\s*\(\s*(\w+)\s+in\s+([^)]+)\)([\s\S]*?)@endfor/g,
			(_, itemVar: string, listExpr: string, body: string) => {
				const list = resolvePath(scope, listExpr.trim());
				if (!Array.isArray(list)) return '';
				return list.map((item) => renderBlock(body, { ...scope, [itemVar]: item })).join('');
			}
		);

		// {! csrf_field() !}
		out = out.replace(
			/\{!\s*csrf_field\(\)\s*!\}/g,
			'<input type="hidden" name="_csrf" value="korent_csrf_9f8a7c6b5e" />'
		);

		// {! raw !}
		out = out.replace(/\{!\s*([^!]+?)\s*!\}/g, (_, expr: string) => evalKoraExpr(scope, expr));

		// {escaped}
		out = out.replace(/\{\s*([^{}]+?)\s*\}/g, (_, expr: string) => escapeHtml(evalKoraExpr(scope, expr)));

		return out;
	}

	return { html: renderBlock(template, ctx).trim(), error: null };
}

function matchesCronField(field: string, value: number): boolean {
	return field.split(',').some((part) => {
		const p = part.trim();
		if (p === '*') return true;
		if (p.startsWith('*/')) {
			const step = Number(p.slice(2));
			return step > 0 && value % step === 0;
		}
		if (p.includes('-')) {
			const [a, b] = p.split('-').map(Number);
			return value >= a && value <= b;
		}
		return Number(p) === value;
	});
}

export function nextCronRuns(expr: string, count = 5): string[] {
	const parts = expr.trim().split(/\s+/);
	if (parts.length !== 5) return ['Invalid 5-field UTC cron expression'];
	const [minF, hourF, domF, monF, dowF] = parts;

	const runs: string[] = [];
	const cursor = new Date();
	cursor.setUTCSeconds(0, 0);
	cursor.setUTCMinutes(cursor.getUTCMinutes() + 1);

	for (let step = 0; step < 60 * 24 * 31 && runs.length < count; step++) {
		if (
			matchesCronField(minF, cursor.getUTCMinutes()) &&
			matchesCronField(hourF, cursor.getUTCHours()) &&
			matchesCronField(domF, cursor.getUTCDate()) &&
			matchesCronField(monF, cursor.getUTCMonth() + 1) &&
			matchesCronField(dowF, cursor.getUTCDay())
		) {
			runs.push(cursor.toISOString().replace('T', ' ').slice(0, 16) + ' UTC');
		}
		cursor.setUTCMinutes(cursor.getUTCMinutes() + 1);
	}
	return runs;
}
