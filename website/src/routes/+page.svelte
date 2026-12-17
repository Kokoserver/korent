<script lang="ts">
	import { resolve } from '$app/paths';
	import CodeBlock from '$lib/components/CodeBlock.svelte';
	import Icon from '$lib/components/Icon.svelte';

	const installCmd = `zig fetch --save "git+https://github.com/Kokoserver/korent#v${__KORENT_VERSION__}"`;
	let copied = $state(false);

	async function copyInstall() {
		try {
			await navigator.clipboard.writeText(installCmd);
			copied = true;
			setTimeout(() => (copied = false), 1800);
		} catch {}
	}

	const heroSnippet = `const std = @import("std");
const korent = @import("korent");
const m = korent.models;

const User = struct {
    pub const table_name = "users";
    pub const hidden = &.{"password_hash"};

    id: m.UuidField(.{ .primary_key = true }),
    username: m.CharField(.{ .min_len = 3, .max_len = 30, .unique = true }),
    email: m.EmailField(.{ .unique = true }),
    password_hash: m.TextField(.{}),
};

fn getUser(ctx: *korent.Context, user_id: korent.Uuid) !korent.Result(User) {
    const user = (try korent.Model(User).includeAll().findById(ctx.db, user_id)) orelse {
        return .notFound("User not found");
    };
    return .ok(user);
}`;

	const features = [
		{
			title: 'Comptime Routing & Extractors',
			desc: 'Declare path params, Body(T), QueryParams(T), and auth guards right in your handler arguments. Parsed and validated at compile time.',
			slug: 'routing'
		},
		{
			title: 'Declarative Models & ORM',
			desc: 'Define Postgres tables as Zig structs, hide sensitive columns automatically, paginate queries, and load relations without N+1 queries.',
			slug: 'orm'
		},
		{
			title: 'Auto OpenAPI 3.1 & /docs',
			desc: 'Every route, group tag, query param, validation schema, and auth lock icon shows up automatically in interactive Scalar docs.',
			slug: 'quickstart'
		},
		{
			title: 'Auth, Cookies & OAuth2 PKCE',
			desc: 'Argon2id passwords, HS256 JWTs, HttpOnly session cookies, runtime CSRF protection, Redis token revocation, and Google/GitHub PKCE.',
			slug: 'auth'
		},
		{
			title: 'Kora Templates & Components',
			desc: 'Render .kora.html and .kora templates with @if/@for directives, @props components and slots, strict variables, user context, and url_for.',
			slug: 'templates'
		},
		{
			title: 'Storage, Cache, Jobs & Realtime',
			desc: 'Local disk and SigV4 S3 presigned uploads, in-memory or dedicated Redis cache, background workers, WebSockets, SSE, and ctx.http().',
			slug: 'storage'
		},
		{
			title: 'SMTP Email',
			desc: 'Send transactional email and Kora-rendered HTML through your SMTP relay with TLS and authentication.',
			slug: 'smtp'
		}
	];
</script>

<main class="landing">
	<section class="hero">
		<div class="hero-copy">
			<span class="eyebrow">Built for Zig 0.17.0</span>
			<h1>A complete web framework for Zig.</h1>
			<p class="lead">
				Routing, validation, Postgres models, HTML templates, caching, and background workers, all
				compiled into one fast static binary.
			</p>

			<div class="cta-row">
				<a href={resolve('/docs/[slug]', { slug: 'quickstart' })} class="btn-primary">Read the Docs</a>
				<a href={resolve('/docs/[slug]', { slug: 'orm' })} class="btn-secondary">Explore ORM</a>
			</div>

			<div class="install-bar">
				<code>{installCmd}</code>
				<button onclick={copyInstall}>{copied ? 'Copied' : 'Copy'}</button>
			</div>
		</div>

		<div class="hero-code">
			<CodeBlock code={heroSnippet} lang="zig" title="src/main.zig" />
		</div>
	</section>

	<section class="features">
		<div class="section-head">
			<h2>Everything you need to ship a backend</h2>
			<p>Opt into only the subsystems your service uses inside a single declarative config.</p>
		</div>

		<div class="feature-grid">
			{#each features as f}
				<a href={resolve('/docs/[slug]', { slug: f.slug })} class="feature-card">
					<h3>{f.title}</h3>
					<p>{f.desc}</p>
					<span class="card-link">Read guide <Icon name="arrow-right" size={14} /></span>
				</a>
			{/each}
		</div>
	</section>
</main>

<style>
	.landing {
		max-width: 1220px;
		margin: 0 auto;
		padding: 3.5rem 1.25rem 5rem;
	}

	.hero {
		display: grid;
		grid-template-columns: minmax(0, 1fr) minmax(0, 1.05fr);
		gap: 3rem;
		align-items: center;
		padding-bottom: 4.5rem;
		border-bottom: 1px solid var(--border);
	}

	.hero-copy,
	.hero-code {
		min-width: 0;
	}

	.eyebrow {
		display: inline-block;
		font-family: var(--font-mono);
		font-size: 0.78rem;
		font-weight: 600;
		color: var(--accent-text);
		background: var(--accent-soft);
		padding: 0.2rem 0.6rem;
		border-radius: 999px;
		margin-bottom: 1rem;
	}

	h1 {
		font-size: clamp(2.2rem, 4.2vw, 3.3rem);
		line-height: 1.08;
		letter-spacing: -0.035em;
		margin: 0 0 1.15rem;
	}

	.lead {
		font-size: 1.08rem;
		color: var(--text-muted);
		margin: 0 0 1.75rem;
		max-width: 52ch;
	}

	.cta-row {
		display: flex;
		flex-wrap: wrap;
		gap: 0.75rem;
		margin-bottom: 1.5rem;
	}

	.btn-primary {
		background: var(--accent);
		color: #09090b;
		font-weight: 600;
		padding: 0.65rem 1.25rem;
		border-radius: 8px;
		font-size: 0.94rem;
	}

	.btn-secondary {
		border: 1px solid var(--border-strong);
		color: var(--text);
		font-weight: 500;
		padding: 0.65rem 1.25rem;
		border-radius: 8px;
		font-size: 0.94rem;
	}

	.btn-secondary:hover {
		background: var(--bg-muted);
	}

	.install-bar {
		display: flex;
		align-items: center;
		justify-content: space-between;
		gap: 0.75rem;
		padding: 0.55rem 0.75rem;
		border: 1px solid var(--border);
		border-radius: 8px;
		background: var(--bg-subtle);
		max-width: 100%;
	}

	.install-bar code {
		background: none;
		border: 0;
		padding: 0;
		font-size: 0.8rem;
		white-space: nowrap;
		overflow-x: auto;
		-webkit-overflow-scrolling: touch;
		min-width: 0;
		flex: 1;
	}

	.install-bar button {
		flex-shrink: 0;
		background: var(--bg);
		border: 1px solid var(--border);
		color: var(--text);
		border-radius: 6px;
		padding: 0.25rem 0.6rem;
		font-size: 0.76rem;
	}

	.features {
		padding-top: 4rem;
	}

	.section-head {
		margin-bottom: 2rem;
	}

	.section-head h2 {
		font-size: 1.65rem;
		letter-spacing: -0.025em;
		margin: 0 0 0.4rem;
	}

	.section-head p {
		margin: 0;
		color: var(--text-muted);
	}

	.feature-grid {
		display: grid;
		grid-template-columns: repeat(3, minmax(0, 1fr));
		gap: 1rem;
	}

	.feature-card {
		display: flex;
		flex-direction: column;
		gap: 0.5rem;
		padding: 1.35rem;
		border: 1px solid var(--border);
		border-radius: 10px;
		background: var(--bg-subtle);
		transition: border-color 140ms ease;
	}

	.feature-card:hover {
		border-color: var(--accent);
	}

	.feature-card h3 {
		margin: 0;
		font-size: 1.02rem;
		letter-spacing: -0.015em;
	}

	.feature-card p {
		margin: 0;
		font-size: 0.9rem;
		color: var(--text-muted);
		flex: 1;
	}

	.card-link {
		display: inline-flex;
		align-items: center;
		gap: 0.35rem;
		font-size: 0.84rem;
		font-weight: 600;
		color: var(--accent);
		margin-top: 0.35rem;
	}

	@media (max-width: 960px) {
		.hero {
			grid-template-columns: minmax(0, 1fr);
			gap: 2rem;
			padding-bottom: 3rem;
		}
		.feature-grid {
			grid-template-columns: repeat(2, minmax(0, 1fr));
		}
	}

	@media (max-width: 640px) {
		.landing {
			padding: 2rem 1rem 3.5rem;
		}
		.features {
			padding-top: 2.5rem;
		}
		.feature-grid {
			grid-template-columns: minmax(0, 1fr);
		}
	}
</style>
