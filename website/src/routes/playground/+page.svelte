<script lang="ts">
	import { resolve } from '$app/paths';

	type PresetKey = 'rest' | 'orm' | 'kora';
	type OutputTab = 'http' | 'sql' | 'openapi' | 'kora';
	type Dialect = 'postgres' | 'sqlite' | 'mysql';

	interface Preset {
		id: PresetKey;
		label: string;
		summary: string;
		defaultTab: OutputTab;
		code: string;
		sampleMethod: 'GET' | 'POST';
		samplePath: string;
		sampleBody: string;
		sampleAcceptEncoding: string;
	}

	const PRESETS: Preset[] = [
		{
			id: 'rest',
			label: 'Typed REST + Validation',
			summary: 'Compile-time validated request body, OpenAPI 3.1, TypeScript client, and zstd/gzip negotiation.',
			defaultTab: 'http',
			sampleMethod: 'POST',
			samplePath: '/users',
			sampleBody: JSON.stringify({ username: 'ada_lovelace', email: 'ada@korent.dev', age: 29 }, null, 2),
			sampleAcceptEncoding: 'zstd, gzip, deflate',
			code: `const korent = @import("korent");
const v = korent.validation;

const CreateUser = struct {
    username: v.StringField(.{ .min_len = 3, .max_len = 30 }),
    email: v.EmailField,
    age: v.IntField(i32, .{ .min = 13, .max = 120 }),
};

fn createUser(ctx: *korent.Context, body: korent.Body(CreateUser)) !void {
    try ctx.created(.{
        .id = korent.Uuid.v4(ctx.io),
        .username = body.data.username.value,
        .email = body.data.email.value,
        .age = body.data.age.value,
    });
}

// Routes:
// korent.Post("/users", createUser).tag("Users")`
		},
		{
			id: 'orm',
			label: 'Multi-DB ORM Model',
			summary: 'Define one Zig struct and generate portable DDL for PostgreSQL, SQLite3, and MySQL.',
			defaultTab: 'sql',
			sampleMethod: 'GET',
			samplePath: '/users',
			sampleBody: '{}',
			sampleAcceptEncoding: 'zstd, gzip',
			code: `const m = korent.models;

const User = struct {
    pub const table_name = "users";
    pub const hidden = &.{"password_hash"};

    id: m.UuidField(.{ .primary_key = true, .default = korent.Uuid.v4 }),
    username: m.CharField(.{ .min_len = 3, .max_len = 30, .unique = true }),
    email: m.EmailField(.{ .unique = true }),
    password_hash: m.TextField(.{}),
    is_active: m.BoolField(.{ .default = true }),
    bio: ?m.TextField(.{}) = null,
};`
		},
		{
			id: 'kora',
			label: 'Kora HTML Template',
			summary: 'Strict, XSS-safe server templates with @if, @for, filters, and built-in CSRF helpers.',
			defaultTab: 'kora',
			sampleMethod: 'GET',
			samplePath: '/dashboard',
			sampleBody: '{}',
			sampleAcceptEncoding: 'zstd, gzip',
			code: `<section class="card">
  <h1>Welcome, {user.name}!</h1>
  @if (user.is_admin)
    <span class="badge">Admin</span>
  @endif

  <ul>
    @for (post in posts)
      <li><strong>{post.title}</strong> — {post.views} views</li>
    @endfor
  </ul>

  <form method="POST" action="/posts">
    {! csrf_field() !}
    <button type="submit">Publish Post</button>
  </form>
</section>`
		}
	];

	let activePreset = $state<PresetKey>('rest');
	let sourceCode = $state(PRESETS[0].code);
	let activeTab = $state<OutputTab>('http');
	let dialect = $state<Dialect>('postgres');

	let reqMethod = $state<'GET' | 'POST'>(PRESETS[0].sampleMethod);
	let reqPath = $state(PRESETS[0].samplePath);
	let reqBody = $state(PRESETS[0].sampleBody);
	let reqAcceptEncoding = $state(PRESETS[0].sampleAcceptEncoding);

	let simStatus = $state<number>(201);
	let simHeaders = $state<Record<string, string>>({});
	let simBody = $state<string>('');
	let simRan = $state(false);
	let copied = $state(false);

	function selectPreset(key: PresetKey) {
		const p = PRESETS.find((x) => x.id === key)!;
		activePreset = p.id;
		sourceCode = p.code;
		activeTab = p.defaultTab;
		reqMethod = p.sampleMethod;
		reqPath = p.samplePath;
		reqBody = p.sampleBody;
		reqAcceptEncoding = p.sampleAcceptEncoding;
		simRan = false;
	}

	interface ParsedField {
		name: string;
		kind: 'uuid' | 'string' | 'email' | 'text' | 'int' | 'bool';
		nullable: boolean;
		primaryKey: boolean;
		unique: boolean;
		minLen?: number;
		maxLen?: number;
		min?: number;
		max?: number;
		defaultVal?: string;
	}

	function parseStructFields(code: string): { tableName: string; structName: string; fields: ParsedField[] } {
		const structMatch = code.match(/const\s+(\w+)\s*=\s*struct\s*\{([\s\S]*?)\};/);
		const structName = structMatch?.[1] ?? 'Model';
		const body = structMatch?.[2] ?? code;
		const tableMatch = body.match(/table_name\s*=\s*"([^"]+)"/);
		const tableName = tableMatch?.[1] ?? `${structName.toLowerCase()}s`;

		const fields: ParsedField[] = [];
		const lines = body.split('\n');
		for (const rawLine of lines) {
			const line = rawLine.trim();
			if (!line || line.startsWith('//') || line.startsWith('pub const')) continue;
			const m = line.match(/^(\w+)\s*:\s*(\??)\s*([a-zA-Z0-9_.()]+)\s*(.*)$/);
			if (!m) continue;
			const [, name, opt, typeExpr, rest] = m;
			const full = `${typeExpr} ${rest}`;

			let kind: ParsedField['kind'] = 'string';
			if (full.includes('UuidField')) kind = 'uuid';
			else if (full.includes('EmailField')) kind = 'email';
			else if (full.includes('TextField')) kind = 'text';
			else if (full.includes('IntField')) kind = 'int';
			else if (full.includes('BoolField')) kind = 'bool';
			else if (full.includes('CharField') || full.includes('StringField')) kind = 'string';
			else continue;

			const num = (re: RegExp) => {
				const hit = full.match(re);
				return hit ? Number(hit[1]) : undefined;
			};

			fields.push({
				name,
				kind,
				nullable: opt === '?',
				primaryKey: full.includes('.primary_key = true'),
				unique: full.includes('.unique = true'),
				minLen: num(/\.min_len\s*=\s*(\d+)/),
				maxLen: num(/\.max_len\s*=\s*(\d+)/),
				min: num(/\.min\s*=\s*(-?\d+)/),
				max: num(/\.max\s*=\s*(-?\d+)/),
				defaultVal: full.includes('.default = true')
					? 'true'
					: full.includes('.default = false')
						? 'false'
						: undefined
			});
		}
		return { tableName, structName, fields };
	}

	let parsed = $derived(parseStructFields(sourceCode));

	let generatedSql = $derived.by(() => {
		const { tableName, fields } = parsed;
		if (fields.length === 0) {
			return '-- Define a Korent Model or validation struct on the left to preview DDL.';
		}
		const cols = fields.map((f) => {
			let colType = 'TEXT';
			if (dialect === 'postgres') {
				if (f.kind === 'uuid') colType = 'UUID';
				else if (f.kind === 'string' || f.kind === 'email') colType = `VARCHAR(${f.maxLen ?? 255})`;
				else if (f.kind === 'int') colType = 'INTEGER';
				else if (f.kind === 'bool') colType = 'BOOLEAN';
				else colType = 'TEXT';
			} else if (dialect === 'sqlite') {
				if (f.kind === 'int' || f.kind === 'bool') colType = 'INTEGER';
				else colType = 'TEXT';
			} else {
				if (f.kind === 'uuid') colType = 'BINARY(16)';
				else if (f.kind === 'string' || f.kind === 'email') colType = `VARCHAR(${f.maxLen ?? 255})`;
				else if (f.kind === 'int') colType = 'INT';
				else if (f.kind === 'bool') colType = 'TINYINT(1)';
				else colType = 'TEXT';
			}
			const parts = [`  ${f.name} ${colType}`];
			if (f.primaryKey) parts.push('PRIMARY KEY');
			if (!f.nullable && !f.primaryKey) parts.push('NOT NULL');
			if (f.unique) parts.push('UNIQUE');
			if (f.defaultVal) {
				parts.push(
					dialect === 'postgres'
						? `DEFAULT ${f.defaultVal.toUpperCase()}`
						: `DEFAULT ${f.defaultVal === 'true' ? '1' : '0'}`
				);
			}
			return parts.join(' ');
		});
		const suffix = dialect === 'mysql' ? '\n) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;' : '\n);';
		return `CREATE TABLE IF NOT EXISTS ${tableName} (\n${cols.join(',\n')}${suffix}`;
	});

	let generatedOpenApiAndTs = $derived.by(() => {
		const { structName, fields } = parsed;
		const props: Record<string, Record<string, unknown>> = {};
		const required: string[] = [];
		const tsLines: string[] = [];

		for (const f of fields) {
			const schema: Record<string, unknown> = {};
			let tsType = 'string';
			if (f.kind === 'int') {
				schema.type = 'integer';
				if (f.min !== undefined) schema.minimum = f.min;
				if (f.max !== undefined) schema.maximum = f.max;
				tsType = 'number';
			} else if (f.kind === 'bool') {
				schema.type = 'boolean';
				tsType = 'boolean';
			} else {
				schema.type = 'string';
				if (f.kind === 'email') schema.format = 'email';
				if (f.kind === 'uuid') schema.format = 'uuid';
				if (f.minLen !== undefined) schema.minLength = f.minLen;
				if (f.maxLen !== undefined) schema.maxLength = f.maxLen;
			}
			props[f.name] = schema;
			if (!f.nullable) required.push(f.name);
			tsLines.push(`  ${f.name}${f.nullable ? '?' : ''}: ${tsType};`);
		}

		const openapi = {
			openapi: '3.1.0',
			info: { title: 'Korent Playground API', version: '0.1.0' },
			paths: {
				[reqPath]: {
					[reqMethod.toLowerCase()]: {
						requestBody:
							reqMethod === 'POST'
								? {
										required: true,
										content: {
											'application/json': {
												schema: { $ref: `#/components/schemas/${structName}` }
											}
										}
									}
								: undefined,
						responses: { '200': { description: 'OK' }, '422': { description: 'Validation Error' } }
					}
				}
			},
			components: {
				schemas: {
					[structName]: { type: 'object', required, properties: props }
				}
			}
		};

		const tsClient = `// Auto-generated by \`korent gen:ts\`
export interface ${structName} {
${tsLines.join('\n') || '  // Add fields to your struct'}
}

export async function sendRequest(body: ${structName}) {
  const res = await fetch("${reqPath}", {
    method: "${reqMethod}",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify(body),
  });
  return res.json();
}`;

		return {
			openapiJson: JSON.stringify(openapi, null, 2),
			tsClient
		};
	});

	let renderedKoraHtml = $derived.by(() => {
		const ctx = {
			user: { name: 'Ada Lovelace', is_admin: true },
			posts: [
				{ title: 'Zero-Allocation Routing in Zig 0.17', views: 1420 },
				{ title: 'Pure-Zig Zstandard Compression', views: 980 }
			]
		};

		let html = sourceCode;
		html = html.replace(/\{!\s*csrf_field\(\)\s*!\}/g, '<input type="hidden" name="_csrf" value="korent_csrf_9f8a7c6b5e" />');
		html = html.replace(/@if\s*\(user\.is_admin\)([\s\S]*?)@endif/g, (_, inner) => (ctx.user.is_admin ? inner : ''));
		html = html.replace(/@for\s*\(post in posts\)([\s\S]*?)@endfor/g, (_, inner) =>
			ctx.posts
				.map((post) =>
					inner
						.replace(/\{post\.title\}/g, post.title)
						.replace(/\{post\.views\}/g, String(post.views))
				)
				.join('')
		);
		html = html.replace(/\{user\.name\}/g, ctx.user.name);
		return html.trim();
	});

	function negotiateEncoding(ae: string): string | null {
		const lower = ae.toLowerCase();
		for (const enc of ['zstd', 'gzip', 'deflate']) {
			if (lower.includes(enc) && !lower.includes(`${enc};q=0`)) return enc;
		}
		return null;
	}

	function runHttpSimulation() {
		simRan = true;
		const enc = negotiateEncoding(reqAcceptEncoding);
		const baseHeaders: Record<string, string> = {
			'content-type': 'application/json; charset=utf-8',
			'vary': 'Accept-Encoding',
			'x-content-type-options': 'nosniff'
		};
		if (enc) baseHeaders['content-encoding'] = enc;

		if (reqMethod === 'GET') {
			simStatus = 200;
			simHeaders = baseHeaders;
			simBody = JSON.stringify(
				{
					status: 'ok',
					route: reqPath,
					negotiated_encoding: enc ?? 'identity',
					model: parsed.structName
				},
				null,
				2
			);
			return;
		}

		let payload: Record<string, unknown>;
		try {
			payload = JSON.parse(reqBody);
		} catch {
			simStatus = 400;
			simHeaders = { 'content-type': 'application/json; charset=utf-8' };
			simBody = JSON.stringify({ error: 'Invalid JSON request body' }, null, 2);
			return;
		}

		const errors: { field: string; message: string }[] = [];
		for (const f of parsed.fields) {
			const val = payload[f.name];
			if ((val === undefined || val === null) && !f.nullable) {
				errors.push({ field: f.name, message: 'field is required' });
				continue;
			}
			if (val === undefined || val === null) continue;
			if (f.kind === 'email' && (typeof val !== 'string' || !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(val))) {
				errors.push({ field: f.name, message: 'must be a valid email address' });
			}
			if (f.kind === 'string' && typeof val === 'string') {
				if (f.minLen !== undefined && val.length < f.minLen) {
					errors.push({ field: f.name, message: `must be at least ${f.minLen} characters` });
				}
				if (f.maxLen !== undefined && val.length > f.maxLen) {
					errors.push({ field: f.name, message: `must be at most ${f.maxLen} characters` });
				}
			}
			if (f.kind === 'int') {
				if (typeof val !== 'number' || !Number.isInteger(val)) {
					errors.push({ field: f.name, message: 'must be an integer' });
				} else {
					if (f.min !== undefined && val < f.min) {
						errors.push({ field: f.name, message: `must be >= ${f.min}` });
					}
					if (f.max !== undefined && val > f.max) {
						errors.push({ field: f.name, message: `must be <= ${f.max}` });
					}
				}
			}
		}

		if (errors.length > 0) {
			simStatus = 422;
			simHeaders = { 'content-type': 'application/json; charset=utf-8' };
			simBody = JSON.stringify({ error: 'Validation failed', details: errors }, null, 2);
			return;
		}

		simStatus = 201;
		simHeaders = baseHeaders;
		simBody = JSON.stringify(
			{
				id: '0194b8c2-7f1a-7c4d-9a2e-6d8f0b123456',
				...payload
			},
			null,
			2
		);
	}

	async function copyCode() {
		await navigator.clipboard.writeText(sourceCode);
		copied = true;
		setTimeout(() => (copied = false), 1500);
	}
</script>

<svelte:head>
	<title>Interactive Playground · Korent</title>
	<meta
		name="description"
		content="Explore Korent's compile-time validation, multi-DB ORM SQL DDL generation, OpenAPI/TypeScript codegen, and Kora HTML templates right in your browser."
	/>
</svelte:head>

<main class="pg-shell">
	<header class="pg-hero">
		<div>
			<p class="eyebrow">Interactive Playground</p>
			<h1>Try Korent in your browser</h1>
			<p class="subtitle">
				Edit Zig structs, models, or Kora templates below to preview live request validation,
				PostgreSQL/SQLite/MySQL DDL, OpenAPI 3.1 + TypeScript codegen, and rendered HTML.
			</p>
		</div>
		<div class="preset-bar" role="tablist" aria-label="Playground presets">
			{#each PRESETS as preset}
				<button
					type="button"
					class="preset-btn"
					class:active={activePreset === preset.id}
					onclick={() => selectPreset(preset.id)}
				>
					{preset.label}
				</button>
			{/each}
		</div>
	</header>

	<section class="pg-grid">
		<div class="pane editor-pane">
			<div class="pane-head">
				<span class="pane-title">
					{activePreset === 'kora' ? 'templates/dashboard.kora.html' : 'src/main.zig'}
				</span>
				<button type="button" class="mini-btn" onclick={copyCode}>
					{copied ? 'Copied!' : 'Copy'}
				</button>
			</div>
			<textarea
				class="code-editor"
				bind:value={sourceCode}
				spellcheck="false"
				aria-label="Korent source editor"
			></textarea>
			<div class="pane-foot">
				<span>{PRESETS.find((p) => p.id === activePreset)?.summary}</span>
				<a href={resolve('/docs/[slug]', { slug: 'quickstart' })}>Run locally with <code>korent new</code> →</a>
			</div>
		</div>

		<div class="pane output-pane">
			<div class="pane-head tabs-head">
				<div class="tabs" role="tablist">
					<button type="button" class="tab" class:active={activeTab === 'http'} onclick={() => (activeTab = 'http')}>
						HTTP Simulator
					</button>
					<button type="button" class="tab" class:active={activeTab === 'sql'} onclick={() => (activeTab = 'sql')}>
						SQL DDL
					</button>
					<button type="button" class="tab" class:active={activeTab === 'openapi'} onclick={() => (activeTab = 'openapi')}>
						OpenAPI &amp; TS
					</button>
					<button type="button" class="tab" class:active={activeTab === 'kora'} onclick={() => (activeTab = 'kora')}>
						Kora Preview
					</button>
				</div>
			</div>

			<div class="output-body">
				{#if activeTab === 'http'}
					<div class="http-controls">
						<select bind:value={reqMethod} aria-label="HTTP method">
							<option value="POST">POST</option>
							<option value="GET">GET</option>
						</select>
						<input type="text" bind:value={reqPath} aria-label="Request path" />
						<button type="button" class="run-btn" onclick={runHttpSimulation}>Send Request</button>
					</div>

					<label class="field-label">
						<span>Accept-Encoding</span>
						<input type="text" bind:value={reqAcceptEncoding} />
					</label>

					{#if reqMethod === 'POST'}
						<label class="field-label">
							<span>JSON Request Body (try an invalid email or age &lt; 13 to see 422 validation)</span>
							<textarea class="json-input" rows="5" bind:value={reqBody} spellcheck="false"></textarea>
						</label>
					{/if}

					{#if simRan}
						<div class="response-box">
							<div class="status-line">
								<span class="status-pill" class:ok={simStatus < 300} class:err={simStatus >= 400}>
									HTTP {simStatus}
								</span>
								{#each Object.entries(simHeaders) as [k, v]}
									<span class="hdr-chip"><code>{k}: {v}</code></span>
								{/each}
							</div>
							<pre class="out-code"><code>{simBody}</code></pre>
						</div>
					{:else}
						<p class="hint">Click <strong>Send Request</strong> to simulate Korent's typed validator and compression middleware.</p>
					{/if}
				{:else if activeTab === 'sql'}
					<div class="dialect-row">
						<span>Target dialect:</span>
						{#each (['postgres', 'sqlite', 'mysql'] as const) as d}
							<button
								type="button"
								class="mini-btn"
								class:active={dialect === d}
								onclick={() => (dialect = d)}
							>
								{d === 'postgres' ? 'PostgreSQL' : d === 'sqlite' ? 'SQLite3' : 'MySQL'}
							</button>
						{/each}
					</div>
					<pre class="out-code"><code>{generatedSql}</code></pre>
				{:else if activeTab === 'openapi'}
					<h3 class="subhead">Generated TypeScript Client (<code>korent gen:ts</code>)</h3>
					<pre class="out-code"><code>{generatedOpenApiAndTs.tsClient}</code></pre>
					<h3 class="subhead">OpenAPI 3.1 Schema (<code>/openapi.json</code>)</h3>
					<pre class="out-code"><code>{generatedOpenApiAndTs.openapiJson}</code></pre>
				{:else}
					<h3 class="subhead">Rendered HTML Preview</h3>
					<div class="kora-preview">
						{@html renderedKoraHtml}
					</div>
					<h3 class="subhead">Compiled HTML Output</h3>
					<pre class="out-code"><code>{renderedKoraHtml}</code></pre>
				{/if}
			</div>
		</div>
	</section>
</main>

<style>
	.pg-shell {
		max-width: 1320px;
		margin: 0 auto;
		padding: 2rem 1.25rem 4rem;
	}

	.pg-hero {
		display: flex;
		flex-wrap: wrap;
		align-items: flex-end;
		justify-content: space-between;
		gap: 1.25rem;
		margin-bottom: 1.5rem;
	}

	.eyebrow {
		font-size: 0.78rem;
		font-weight: 600;
		text-transform: uppercase;
		letter-spacing: 0.08em;
		color: var(--accent-text);
		margin: 0 0 0.35rem;
	}

	h1 {
		margin: 0 0 0.45rem;
		font-size: clamp(1.6rem, 3vw, 2.25rem);
		letter-spacing: -0.025em;
	}

	.subtitle {
		margin: 0;
		max-width: 660px;
		color: var(--text-muted);
		font-size: 0.96rem;
		line-height: 1.55;
	}

	.preset-bar {
		display: flex;
		flex-wrap: wrap;
		gap: 0.5rem;
	}

	.preset-btn {
		padding: 0.45rem 0.8rem;
		border-radius: 7px;
		border: 1px solid var(--border);
		background: var(--bg-subtle);
		color: var(--text-muted);
		font-size: 0.84rem;
		font-weight: 500;
		cursor: pointer;
	}

	.preset-btn.active,
	.preset-btn:hover {
		border-color: var(--accent);
		color: var(--text);
		background: var(--accent-soft);
	}

	.pg-grid {
		display: grid;
		grid-template-columns: minmax(0, 1fr) minmax(0, 1fr);
		gap: 1.25rem;
		align-items: stretch;
	}

	.pane {
		display: flex;
		flex-direction: column;
		border: 1px solid var(--border);
		border-radius: 10px;
		background: var(--bg-subtle);
		overflow: hidden;
		min-height: 520px;
	}

	.pane-head {
		display: flex;
		align-items: center;
		justify-content: space-between;
		gap: 0.75rem;
		padding: 0.65rem 0.9rem;
		border-bottom: 1px solid var(--border);
		background: var(--bg);
	}

	.pane-title {
		font-family: var(--font-mono);
		font-size: 0.82rem;
		color: var(--text-muted);
	}

	.code-editor {
		flex: 1;
		width: 100%;
		min-height: 400px;
		padding: 1rem;
		border: 0;
		resize: vertical;
		background: transparent;
		color: var(--text);
		font-family: var(--font-mono);
		font-size: 0.84rem;
		line-height: 1.6;
		outline: none;
	}

	.pane-foot {
		display: flex;
		flex-wrap: wrap;
		justify-content: space-between;
		gap: 0.5rem;
		padding: 0.65rem 0.9rem;
		border-top: 1px solid var(--border);
		font-size: 0.8rem;
		color: var(--text-muted);
		background: var(--bg);
	}

	.pane-foot a {
		color: var(--accent-text);
		font-weight: 500;
	}

	.tabs {
		display: flex;
		flex-wrap: wrap;
		gap: 0.35rem;
	}

	.tab {
		padding: 0.35rem 0.7rem;
		border-radius: 6px;
		border: 1px solid transparent;
		background: transparent;
		color: var(--text-muted);
		font-size: 0.82rem;
		font-weight: 500;
		cursor: pointer;
	}

	.tab.active {
		background: var(--accent-soft);
		color: var(--accent-text);
		border-color: var(--accent);
	}

	.output-body {
		padding: 1rem;
		display: flex;
		flex-direction: column;
		gap: 0.85rem;
		overflow: auto;
	}

	.http-controls {
		display: flex;
		gap: 0.5rem;
	}

	.http-controls select,
	.http-controls input,
	.field-label input,
	.json-input {
		border: 1px solid var(--border);
		border-radius: 6px;
		background: var(--bg);
		color: var(--text);
		padding: 0.45rem 0.65rem;
		font-family: var(--font-mono);
		font-size: 0.82rem;
	}

	.http-controls input {
		flex: 1;
	}

	.run-btn {
		padding: 0.45rem 0.9rem;
		border-radius: 6px;
		border: 0;
		background: var(--accent);
		color: #111;
		font-weight: 600;
		font-size: 0.84rem;
		cursor: pointer;
	}

	.field-label {
		display: flex;
		flex-direction: column;
		gap: 0.3rem;
		font-size: 0.78rem;
		color: var(--text-muted);
	}

	.status-line {
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		gap: 0.4rem;
		margin-bottom: 0.5rem;
	}

	.status-pill {
		font-family: var(--font-mono);
		font-size: 0.75rem;
		font-weight: 700;
		padding: 0.15rem 0.5rem;
		border-radius: 999px;
	}

	.status-pill.ok {
		background: rgba(34, 197, 94, 0.18);
		color: #16a34a;
	}

	.status-pill.err {
		background: rgba(239, 68, 68, 0.18);
		color: #dc2626;
	}

	.hdr-chip {
		font-size: 0.72rem;
		padding: 0.12rem 0.45rem;
		border-radius: 5px;
		border: 1px solid var(--border);
		background: var(--bg);
		color: var(--text-muted);
	}

	.dialect-row {
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		gap: 0.45rem;
		font-size: 0.82rem;
		color: var(--text-muted);
	}

	.mini-btn {
		padding: 0.28rem 0.6rem;
		border-radius: 6px;
		border: 1px solid var(--border);
		background: var(--bg);
		color: var(--text-muted);
		font-size: 0.78rem;
		cursor: pointer;
	}

	.mini-btn.active,
	.mini-btn:hover {
		border-color: var(--accent);
		color: var(--text);
		background: var(--accent-soft);
	}

	.subhead {
		margin: 0.25rem 0 0;
		font-size: 0.82rem;
		font-weight: 600;
		color: var(--text-muted);
	}

	.out-code {
		margin: 0;
		padding: 0.85rem;
		border-radius: 8px;
		border: 1px solid var(--border);
		background: var(--bg);
		font-family: var(--font-mono);
		font-size: 0.8rem;
		line-height: 1.55;
		overflow-x: auto;
	}

	.kora-preview {
		padding: 1rem;
		border-radius: 8px;
		border: 1px solid var(--border);
		background: var(--bg);
		font-size: 0.92rem;
	}

	.hint {
		margin: 0.5rem 0 0;
		color: var(--text-muted);
		font-size: 0.86rem;
	}

	@media (max-width: 960px) {
		.pg-grid {
			grid-template-columns: 1fr;
		}
	}
</style>
