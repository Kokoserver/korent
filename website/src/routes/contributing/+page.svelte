<script lang="ts">
	import CodeBlock from '#lib/components/CodeBlock.svelte';
	import Icon, { type IconName } from '#lib/components/Icon.svelte';

	const waysToContribute: { icon: IconName; title: string; body: string }[] = [
		{
			icon: 'technical',
			title: 'Core & Drivers',
			body: 'Fix bugs or extend the router, ORM (Postgres, SQLite, MySQL), Kora templates, XML/JSON codecs, or compression.'
		},
		{
			icon: 'file-code',
			title: 'Docs & Examples',
			body: 'Clarify guides in docs/ and website/, add real-world examples, or expand the Interactive Playground.'
		},
		{
			icon: 'shield',
			title: 'Tests & Security',
			body: 'Add regression tests in tests/ or harden parsers, auth flows, and network clients.'
		},
		{
			icon: 'globe',
			title: 'Ideas & Benchmarks',
			body: 'Open an issue for rough edges, share production feedback, or profile hot paths with zig build bench.'
		}
	];

	const repoMap: { path: string; desc: string }[] = [
		{ path: 'src/core/', desc: 'Config, router, extractors, middleware, zstd/gzip, XML, CLI, server' },
		{ path: 'src/db/', desc: 'Unified Db vtable, PostgreSQL, SQLite3, pooled/TLS MySQL, Model(T), migrations' },
		{ path: 'src/auth/', desc: 'Argon2id password hashing, HS256 JWT, and OAuth2/OIDC PKCE' },
		{ path: 'src/template/', desc: 'Kora HTML template lexer, parser, AST, evaluator, and filters' },
		{ path: 'src/jobs/', desc: 'Pure-Zig RESP2 Redis client, JobQueue retries, DLQ, and UTC cron' },
		{ path: 'src/storage/', desc: 'Path-safe LocalStorage and pure-Zig AWS SigV4 S3 backend' },
		{ path: 'src/docs/', desc: 'OpenAPI 3.1 generator, TypeScript client, Valibot schemas, Scalar UI' },
		{ path: 'tests/', desc: 'Unit, security hardening, and in-memory TestClient integration suites' },
		{ path: 'website/', desc: 'SvelteKit static documentation site and Interactive Playground' }
	];

	const setupCmd = `git clone https://github.com/Kokoserver/korent.git
cd korent

# Run the full unit and integration test suite
zig build test

# Build the standalone korent CLI
zig build cli`;

	const prChecksCmd = `# 1. Full test suite
zig build test

# 2. Verify static Linux musl cross-build
zig build -Doptimize=ReleaseSafe -Dtarget=x86_64-linux-musl

# 3. Optional: run micro-benchmarks on hot-path changes
zig build bench -Doptimize=ReleaseFast

# 4. If you edited website/, verify typecheck and static build
cd website
pnpm install --frozen-lockfile
pnpm check
pnpm build`;
</script>

<svelte:head>
	<title>Contributing · Korent</title>
	<meta
		name="description"
		content="How to contribute to Korent: project layout, local setup, engineering guidelines, and pull request checks."
	/>
</svelte:head>

<main class="contributing-page">
	<header class="page-header">
		<p class="eyebrow">Open Source</p>
		<h1>Contributing to Korent</h1>
		<p class="origin-story">
			I came from Python and wanted more performance, so I started building Korent in Zig.
		</p>
		<p class="lead">
			Whether you already write Zig or are moving over from Python, Go, or TypeScript, focused
			contributions are always welcome. Start small, run the checks, and open an issue first if you
			want to align on a larger change.
		</p>

		<div class="actions">
			<a
				class="primary-link"
				href="https://github.com/Kokoserver/korent/issues"
				target="_blank"
				rel="noreferrer"
			>
				<span>Browse Open Issues</span>
				<Icon name="arrow-right" size={14} />
			</a>
			<a
				class="secondary-link"
				href="https://github.com/Kokoserver/korent/discussions"
				target="_blank"
				rel="noreferrer"
			>
				<span>GitHub Discussions</span>
			</a>
			<a
				class="secondary-link"
				href="https://github.com/Kokoserver/korent/blob/main/CONTRIBUTING.md"
				target="_blank"
				rel="noreferrer"
			>
				<Icon name="file-code" size={14} />
				<span>CONTRIBUTING.md</span>
			</a>
		</div>
	</header>

	<section aria-labelledby="ways-title">
		<h2 id="ways-title">Ways to contribute</h2>
		<div class="cards-grid">
			{#each waysToContribute as item}
				<div class="card">
					<div class="card-icon">
						<Icon name={item.icon} size={17} />
					</div>
					<h3>{item.title}</h3>
					<p>{item.body}</p>
				</div>
			{/each}
		</div>
	</section>

	<section aria-labelledby="layout-title">
		<h2 id="layout-title">Find the right place to work</h2>
		<p class="section-intro">
			Korent is organized by subsystem with minimal cross-coupling. Most changes touch one folder in
			<code>src/</code> and its matching test file in <code>tests/</code>.
		</p>
		<div class="repo-grid">
			{#each repoMap as entry}
				<div class="repo-row">
					<code>{entry.path}</code>
					<span>{entry.desc}</span>
				</div>
			{/each}
		</div>
	</section>

	<section aria-labelledby="setup-title">
		<h2 id="setup-title">Local setup</h2>
		<p class="section-intro">
			Korent targets <strong>Zig 0.17.0</strong>. No CMake or external C runtime is needed. Docker
			is optional and only required if you want to run live Postgres, Redis, or MinIO integration
			checks via <code>examples/blog-api/docker-compose.yml</code>.
		</p>
		<CodeBlock code={setupCmd} lang="bash" title="Clone and run tests" />
	</section>

	<section aria-labelledby="guidelines-title">
		<h2 id="guidelines-title">Engineering guidelines</h2>
		<div class="rules-list">
			<div class="rule">
				<Icon name="check" size={16} class="rule-icon" />
				<div>
					<h3>Respect per-request arena lifetimes</h3>
					<p>
						<code>ctx.arena</code> is reset after each response. Never store pointers to
						<code>ctx.arena</code> allocations inside long-lived state like <code>AppState</code>,
						<code>MemoryCache</code>, or <code>WsHub</code>.
					</p>
				</div>
			</div>
			<div class="rule">
				<Icon name="check" size={16} class="rule-icon" />
				<div>
					<h3>Prefer comptime work and stack fast paths</h3>
					<p>
						Precompute SQL column lists, lookup maps, and validation metadata at compile time. Avoid
						unnecessary per-request heap allocations on hot paths.
					</p>
				</div>
			</div>
			<div class="rule">
				<Icon name="check" size={16} class="rule-icon" />
				<div>
					<h3>Keep PRs focused and tested</h3>
					<p>
						Add unit or <code>TestClient</code> coverage in <code>tests/</code>, document public
						APIs with <code>///</code> comments, and use clear commit messages like
						<code>feat(db): ...</code> or <code>fix(router): ...</code>.
					</p>
				</div>
			</div>
		</div>
	</section>

	<section aria-labelledby="checks-title">
		<h2 id="checks-title">Before opening a pull request</h2>
		<p class="section-intro">
			Run these checks locally so CI passes on the first push:
		</p>
		<CodeBlock code={prChecksCmd} lang="bash" title="Pre-PR verification checklist" />
	</section>
</main>

<style>
	.contributing-page {
		width: min(100% - 2.5rem, 920px);
		margin: 0 auto;
		padding: 3rem 0 5rem;
	}

	.page-header {
		padding-bottom: 2.25rem;
		border-bottom: 1px solid var(--border);
	}

	.eyebrow {
		margin: 0 0 0.45rem;
		font-size: 0.74rem;
		font-weight: 600;
		text-transform: uppercase;
		letter-spacing: 0.08em;
		color: var(--accent-text);
	}

	h1 {
		margin: 0 0 0.9rem;
		font-size: clamp(2rem, 4.8vw, 2.75rem);
		letter-spacing: -0.035em;
		line-height: 1.1;
	}

	.origin-story {
		margin: 0;
		color: var(--text);
		font-size: 1.22rem;
		font-weight: 550;
		letter-spacing: -0.015em;
		line-height: 1.45;
		max-width: 64ch;
	}

	.lead {
		margin: 0.8rem 0 0;
		color: var(--text-muted);
		max-width: 66ch;
	}

	.actions {
		display: flex;
		flex-wrap: wrap;
		gap: 0.65rem;
		margin-top: 1.5rem;
	}

	.primary-link,
	.secondary-link {
		display: inline-flex;
		align-items: center;
		gap: 0.45rem;
		min-height: 2.45rem;
		padding: 0.45rem 0.9rem;
		border: 1px solid var(--border-strong);
		border-radius: 7px;
		font-size: 0.86rem;
		font-weight: 600;
		transition: background 120ms ease, border-color 120ms ease;
	}

	.primary-link {
		border-color: var(--accent);
		background: var(--accent);
		color: #09090b;
	}

	.primary-link:hover {
		opacity: 0.92;
	}

	.secondary-link {
		background: var(--bg-subtle);
		color: var(--text);
	}

	.secondary-link:hover {
		background: var(--bg-muted);
	}

	section {
		padding-top: 2.4rem;
	}

	h2 {
		margin: 0 0 0.9rem;
		font-size: 1.35rem;
		letter-spacing: -0.025em;
	}

	.section-intro {
		margin: 0 0 1.1rem;
		color: var(--text-muted);
		max-width: 72ch;
	}

	.cards-grid {
		display: grid;
		grid-template-columns: repeat(2, minmax(0, 1fr));
		gap: 0.9rem;
	}

	.card {
		padding: 1.15rem 1.2rem;
		border: 1px solid var(--border);
		border-radius: var(--radius);
		background: var(--bg-subtle);
	}

	.card-icon {
		display: inline-flex;
		align-items: center;
		justify-content: center;
		width: 32px;
		height: 32px;
		border-radius: 7px;
		background: var(--accent-soft);
		color: var(--accent-text);
		margin-bottom: 0.7rem;
	}

	.card h3 {
		margin: 0 0 0.35rem;
		font-size: 0.98rem;
	}

	.card p {
		margin: 0;
		font-size: 0.87rem;
		color: var(--text-muted);
		line-height: 1.55;
	}

	.repo-grid {
		display: grid;
		grid-template-columns: 1fr;
		border: 1px solid var(--border);
		border-radius: var(--radius);
		overflow: hidden;
		background: var(--bg-subtle);
	}

	.repo-row {
		display: grid;
		grid-template-columns: 150px minmax(0, 1fr);
		gap: 0.85rem;
		align-items: baseline;
		padding: 0.65rem 1rem;
		border-bottom: 1px solid var(--border);
		font-size: 0.87rem;
	}

	.repo-row:last-child {
		border-bottom: 0;
	}

	.repo-row span {
		color: var(--text-muted);
	}

	.rules-list {
		display: flex;
		flex-direction: column;
		gap: 0.85rem;
	}

	.rule {
		display: grid;
		grid-template-columns: 20px minmax(0, 1fr);
		gap: 0.75rem;
		align-items: start;
		padding: 1rem 1.1rem;
		border: 1px solid var(--border);
		border-radius: var(--radius);
		background: var(--bg-subtle);
	}

	.rule :global(.rule-icon) {
		color: var(--accent);
		margin-top: 0.2rem;
	}

	.rule h3 {
		margin: 0 0 0.25rem;
		font-size: 0.96rem;
	}

	.rule p {
		margin: 0;
		font-size: 0.87rem;
		color: var(--text-muted);
		line-height: 1.55;
	}

	@media (max-width: 700px) {
		.contributing-page {
			width: min(100% - 2rem, 920px);
			padding-top: 2.15rem;
		}

		.cards-grid {
			grid-template-columns: 1fr;
		}

		.repo-row {
			grid-template-columns: 1fr;
			gap: 0.25rem;
		}
	}
</style>
