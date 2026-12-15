<script lang="ts">
	import '../app.css';
	import { page } from '$app/state';
	import { goto } from '$app/navigation';
	import { resolve } from '$app/paths';
	import { docs } from '$lib/docs';
	import { stripInlineMarkdown } from '$lib/format';
	import Icon from '$lib/components/Icon.svelte';

	const korentVersion = __KORENT_VERSION__;
	let { children } = $props();

	let searchOpen = $state(false);
	let query = $state('');
	let dark = $state(false);
	let searchInputEl = $state<HTMLInputElement | null>(null);

	$effect(() => {
		dark = document.documentElement.classList.contains('dark');
	});

	$effect(() => {
		if (searchOpen && searchInputEl) {
			searchInputEl.focus();
		}
	});

	function toggleTheme() {
		dark = !dark;
		document.documentElement.classList.toggle('dark', dark);
		localStorage.setItem('korent-theme', dark ? 'dark' : 'light');
	}

	let results = $derived.by(() => {
		const q = query.trim().toLowerCase();
		if (!q) return docs.map((d) => ({ slug: d.slug, title: d.title, sub: d.description, hash: '' }));

		const matches: { slug: string; title: string; sub: string; hash: string }[] = [];
		for (const d of docs) {
			if (d.title.toLowerCase().includes(q) || d.description.toLowerCase().includes(q)) {
				matches.push({ slug: d.slug, title: d.title, sub: d.description, hash: '' });
			}
			for (const s of d.sections) {
				const text = [
					s.heading,
					...(s.paragraphs ?? []),
					...(s.bullets ?? []),
					...(s.steps?.flatMap((st) => [st.title, st.detail]) ?? []),
					...(s.table?.rows.flat() ?? []),
					...(s.callouts?.flatMap((c) => [c.title ?? '', c.body]) ?? []),
					...(s.details?.flatMap((dt) => [dt.summary, dt.body]) ?? [])
				]
					.join(' ')
					.toLowerCase();
				if (text.includes(q)) {
					matches.push({
						slug: d.slug,
						title: `${d.title}: ${s.heading}`,
						sub: s.paragraphs?.[0] ?? s.callouts?.[0]?.body ?? d.description,
						hash: `#${s.id}`
					});
				}
			}
		}
		return matches.slice(0, 8);
	});

	function onKeydown(e: KeyboardEvent) {
		if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === 'k') {
			e.preventDefault();
			searchOpen = !searchOpen;
		} else if (e.key === 'Escape' && searchOpen) {
			searchOpen = false;
		}
	}

	function jumpTo(slug: string, hash: string) {
		searchOpen = false;
		query = '';
		goto(`${resolve('/docs/[slug]', { slug })}${hash}`);
	}
</script>

<svelte:window onkeydown={onKeydown} />

<header class="navbar">
	<div class="nav-inner">
		<div class="nav-left">
			<a href={resolve('/')} class="brand">
				<span class="brand-mark">K</span>
				<span class="brand-name">Korent</span>
				<span class="version-pill">v{korentVersion}</span>
			</a>
			<nav class="nav-links">
				<a href={resolve('/docs/[slug]', { slug: 'quickstart' })} class:active={page.url.pathname.includes('/docs')}>Docs</a>
				<a href={resolve('/docs/[slug]', { slug: 'routing' })} class:active={page.url.pathname.endsWith('/docs/routing')}>Routing</a>
				<a href={resolve('/docs/[slug]', { slug: 'orm' })} class:active={page.url.pathname.endsWith('/docs/orm')}>ORM</a>
				<a href={resolve('/docs/[slug]', { slug: 'deployment' })} class:active={page.url.pathname.endsWith('/docs/deployment')}>Deploy</a>
				<a href={resolve('/releases')} class:active={page.url.pathname.startsWith('/releases')}>Releases</a>
				<a href={resolve('/contributing')} class:active={page.url.pathname.startsWith('/contributing')}>Contribute</a>
			</nav>
		</div>

		<div class="nav-right">
			<button class="search-trigger" onclick={() => (searchOpen = true)}>
				<span class="search-trigger-label">
					<Icon name="search" size={14} />
					<span>Search docs...</span>
				</span>
				<kbd>Ctrl K</kbd>
			</button>
			<button class="icon-btn" onclick={toggleTheme} aria-label="Toggle theme">
				<Icon name={dark ? 'sun' : 'moon'} size={15} />
				<span>{dark ? 'Light' : 'Dark'}</span>
			</button>
			<a
				class="icon-btn"
				href="https://github.com/Kokoserver/korent"
				target="_blank"
				rel="noreferrer"
			>
				GitHub
			</a>
		</div>
	</div>
</header>

{@render children()}

<footer class="site-footer">
	<div class="footer-inner">
		<span>Korent · Zig web framework</span>
		<nav aria-label="More">
			<a href={resolve('/releases')}>Releases</a>
			<a href={resolve('/contributing')}>Contributing</a>
			<a href="https://github.com/Kokoserver/korent" target="_blank" rel="noreferrer">GitHub</a>
		</nav>
	</div>
</footer>

{#if searchOpen}
	<div
		class="modal-backdrop"
		role="button"
		tabindex="0"
		onclick={() => (searchOpen = false)}
		onkeydown={(e) => e.key === 'Escape' && (searchOpen = false)}
	>
		<div class="modal-box" role="dialog" tabindex="-1" aria-label="Search documentation" onclick={(e) => e.stopPropagation()} onkeydown={(e) => e.stopPropagation()}>
			<input
				bind:this={searchInputEl}
				class="search-input"
				type="search"
				placeholder="Search Korent docs (e.g. JWT, ORM, ArrayField, SSE)..."
				bind:value={query}
			/>
			<div class="search-results">
				{#if results.length === 0}
					<p class="empty-search">No matching documentation sections.</p>
				{:else}
					{#each results as r}
						<button class="result-item" onclick={() => jumpTo(r.slug, r.hash)}>
							<span class="result-title">{stripInlineMarkdown(r.title)}</span>
							<span class="result-sub">{stripInlineMarkdown(r.sub)}</span>
						</button>
					{/each}
				{/if}
			</div>
		</div>
	</div>
{/if}

<style>
	.navbar {
		position: sticky;
		top: 0;
		z-index: 40;
		height: var(--nav-height);
		background: color-mix(in srgb, var(--bg) 88%, transparent);
		backdrop-filter: blur(10px);
		border-bottom: 1px solid var(--border);
	}

	.nav-inner {
		max-width: 1360px;
		height: 100%;
		margin: 0 auto;
		padding: 0 1.25rem;
		display: flex;
		align-items: center;
		justify-content: space-between;
		gap: 1rem;
	}

	.nav-left {
		display: flex;
		align-items: center;
		gap: 2rem;
	}

	.brand {
		display: inline-flex;
		align-items: center;
		gap: 0.55rem;
		font-weight: 700;
		font-size: 1rem;
		letter-spacing: -0.02em;
	}

	.brand-mark {
		width: 26px;
		height: 26px;
		border-radius: 6px;
		background: var(--accent);
		color: #09090b;
		display: grid;
		place-items: center;
		font-weight: 800;
		font-size: 0.9rem;
	}

	.version-pill {
		font-size: 0.72rem;
		font-weight: 600;
		font-family: var(--font-mono);
		padding: 0.1rem 0.45rem;
		border-radius: 999px;
		background: var(--accent-soft);
		color: var(--accent-text);
	}

	.nav-links {
		display: flex;
		align-items: center;
		gap: 1.25rem;
		font-size: 0.9rem;
		color: var(--text-muted);
	}

	.nav-links a:hover,
	.nav-links a.active {
		color: var(--text);
		font-weight: 500;
	}

	.nav-right {
		display: flex;
		align-items: center;
		gap: 0.55rem;
	}

	.search-trigger {
		display: inline-flex;
		align-items: center;
		gap: 1.25rem;
		padding: 0.38rem 0.7rem;
		border-radius: 7px;
		border: 1px solid var(--border);
		background: var(--bg-subtle);
		color: var(--text-muted);
		font-size: 0.84rem;
	}

	.search-trigger:hover {
		border-color: var(--border-strong);
		color: var(--text);
	}

	kbd {
		font-family: var(--font-mono);
		font-size: 0.7rem;
		padding: 0.1rem 0.35rem;
		border-radius: 4px;
		border: 1px solid var(--border);
		background: var(--bg);
	}

	.search-trigger-label {
		display: inline-flex;
		align-items: center;
		gap: 0.45rem;
	}

	.icon-btn {
		display: inline-flex;
		align-items: center;
		gap: 0.4rem;
		padding: 0.38rem 0.7rem;
		border-radius: 7px;
		border: 1px solid var(--border);
		background: transparent;
		color: var(--text-muted);
		font-size: 0.84rem;
		font-weight: 500;
	}

	.icon-btn:hover {
		border-color: var(--border-strong);
		color: var(--text);
	}

	.modal-backdrop {
		position: fixed;
		inset: 0;
		z-index: 80;
		background: rgba(0, 0, 0, 0.55);
		display: grid;
		place-items: start center;
		padding-top: 12vh;
	}

	.modal-box {
		width: min(580px, 92vw);
		background: var(--bg);
		border: 1px solid var(--border-strong);
		border-radius: 10px;
		overflow: hidden;
		box-shadow: 0 24px 48px rgba(0, 0, 0, 0.35);
	}

	.search-input {
		width: 100%;
		padding: 0.95rem 1.1rem;
		border: 0;
		border-bottom: 1px solid var(--border);
		background: transparent;
		color: var(--text);
		font-size: 0.95rem;
		outline: none;
	}

	.search-results {
		max-height: 55vh;
		overflow-y: auto;
		padding: 0.45rem;
	}

	.result-item {
		width: 100%;
		text-align: left;
		display: flex;
		flex-direction: column;
		gap: 0.15rem;
		padding: 0.65rem 0.75rem;
		border: 0;
		border-radius: 7px;
		background: transparent;
		color: var(--text);
	}

	.result-item:hover {
		background: var(--bg-muted);
	}

	.result-title {
		font-weight: 600;
		font-size: 0.9rem;
	}

	.result-sub {
		font-size: 0.8rem;
		color: var(--text-muted);
		white-space: nowrap;
		overflow: hidden;
		text-overflow: ellipsis;
	}

	.empty-search {
		padding: 1.5rem;
		text-align: center;
		color: var(--text-muted);
		font-size: 0.9rem;
		margin: 0;
	}

	.site-footer {
		border-top: 1px solid var(--border);
	}

	.footer-inner {
		max-width: 1360px;
		margin: 0 auto;
		padding: 1.25rem;
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		justify-content: space-between;
		gap: 1rem;
		color: var(--text-faint);
		font-size: 0.82rem;
	}

	.footer-inner nav {
		display: flex;
		flex-wrap: wrap;
		gap: 1rem;
	}

	.footer-inner a:hover {
		color: var(--text);
	}

	@media (max-width: 760px) {
		.nav-links,
		.search-trigger kbd {
			display: none;
		}
	}
</style>
