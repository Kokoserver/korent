<script lang="ts">
	import '../app.css';
	import { page } from '$app/state';
	import { goto } from '$app/navigation';
	import { asset, resolve } from '$app/paths';
	import { docs } from '#lib/docs/index.js';
	import { stripInlineMarkdown } from '#lib/format.js';
	import Icon from '#lib/components/Icon.svelte';

	const korentVersion = __KORENT_VERSION__;
	let { children } = $props();

	let searchOpen = $state(false);
	let navMenuOpen = $state(false);
	let query = $state('');
	let dark = $state(false);
	let searchDialog = $state<HTMLDialogElement | null>(null);

	$effect(() => {
		dark = document.documentElement.classList.contains('dark');
	});

	$effect(() => {
		page.url.pathname;
		navMenuOpen = false;
	});

	$effect(() => {
		if (searchOpen && searchDialog && !searchDialog.open) {
			searchDialog.showModal();
		}
	});

	function closeSearch() {
		searchDialog?.close();
		searchOpen = false;
	}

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
			navMenuOpen = false;
			if (searchOpen) closeSearch();
			else searchOpen = true;
		} else if (e.key === 'Escape') {
			if (searchOpen) closeSearch();
			if (navMenuOpen) navMenuOpen = false;
		}
	}

	function jumpTo(slug: string, hash: string) {
		closeSearch();
		query = '';
		goto(`${resolve('/docs/[...slug]', { slug })}${hash}`);
	}
</script>

<svelte:window onkeydown={onKeydown} />

<header class="navbar">
	<div class="nav-inner">
		<div class="nav-left">
			<a href={resolve('/')} class="brand">
				<img src={asset('logo.svg')} alt="" class="brand-logo" width="26" height="26" />
				<span class="brand-name">Korent</span>
				<span class="version-pill">v{korentVersion}</span>
			</a>
			<nav class="nav-links">
				<a href={resolve('/docs/[...slug]', { slug: 'quickstart' })} class:active={page.url.pathname.includes('/docs')}>Docs</a>
				<a href={resolve('/docs/[...slug]', { slug: 'routing' })} class:active={page.url.pathname.endsWith('/docs/routing')}>Routing</a>
				<a href={resolve('/docs/[...slug]', { slug: 'orm' })} class:active={page.url.pathname.includes('/docs/orm')}>ORM</a>
				<a href={resolve('/docs/[...slug]', { slug: 'deployment' })} class:active={page.url.pathname.endsWith('/docs/deployment')}>Deploy</a>
				<a href={resolve('/playground')} class:active={page.url.pathname.startsWith('/playground')}>Playground</a>
				<a href={resolve('/releases')} class:active={page.url.pathname.startsWith('/releases')}>Releases</a>
				<a href={resolve('/contributing')} class:active={page.url.pathname.startsWith('/contributing')}>Contribute</a>
			</nav>
		</div>

		<div class="nav-right">
			<button
				type="button"
				class="search-trigger"
				aria-label="Search documentation"
				onclick={() => {
					navMenuOpen = false;
					searchOpen = true;
				}}
			>
				<span class="search-trigger-label">
					<Icon name="search" size={14} />
					<span class="search-trigger-text">Search docs...</span>
				</span>
				<kbd>Ctrl K</kbd>
			</button>
			<button type="button" class="icon-btn theme-btn" onclick={toggleTheme} aria-label="Toggle theme">
				<Icon name={dark ? 'sun' : 'moon'} size={15} />
				<span class="btn-label">{dark ? 'Light' : 'Dark'}</span>
			</button>
			<a
				class="icon-btn github-btn"
				href="https://github.com/Kokoserver/korent"
				target="_blank"
				rel="noreferrer"
			>
				GitHub
			</a>
			<button
				type="button"
				class="icon-btn mobile-nav-btn"
				aria-label={navMenuOpen ? 'Close navigation menu' : 'Open navigation menu'}
				aria-expanded={navMenuOpen}
				onclick={() => (navMenuOpen = !navMenuOpen)}
			>
				<Icon name={navMenuOpen ? 'close' : 'menu'} size={16} />
			</button>
		</div>
	</div>

	{#if navMenuOpen}
		<nav class="mobile-nav-drawer" aria-label="Mobile navigation">
			<a href={resolve('/docs/[...slug]', { slug: 'quickstart' })} class:active={page.url.pathname.includes('/docs')} onclick={() => (navMenuOpen = false)}>Docs</a>
			<a href={resolve('/docs/[...slug]', { slug: 'routing' })} class:active={page.url.pathname.endsWith('/docs/routing')} onclick={() => (navMenuOpen = false)}>Routing</a>
			<a href={resolve('/docs/[...slug]', { slug: 'orm' })} class:active={page.url.pathname.includes('/docs/orm')} onclick={() => (navMenuOpen = false)}>ORM</a>
			<a href={resolve('/docs/[...slug]', { slug: 'deployment' })} class:active={page.url.pathname.endsWith('/docs/deployment')} onclick={() => (navMenuOpen = false)}>Deploy</a>
			<a href={resolve('/playground')} class:active={page.url.pathname.startsWith('/playground')} onclick={() => (navMenuOpen = false)}>Playground</a>
			<a href={resolve('/releases')} class:active={page.url.pathname.startsWith('/releases')} onclick={() => (navMenuOpen = false)}>Releases</a>
			<a href={resolve('/contributing')} class:active={page.url.pathname.startsWith('/contributing')} onclick={() => (navMenuOpen = false)}>Contribute</a>
			<a href="https://github.com/Kokoserver/korent" target="_blank" rel="noreferrer" onclick={() => (navMenuOpen = false)}>GitHub</a>
		</nav>
	{/if}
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
	<dialog
		bind:this={searchDialog}
		class="modal-box"
		aria-label="Search documentation"
		onclose={() => (searchOpen = false)}
		oncancel={(event) => {
			event.preventDefault();
			closeSearch();
		}}
		onkeydown={(event) => {
			if (event.key === 'Escape') {
				event.preventDefault();
				event.stopPropagation();
				closeSearch();
			}
		}}
		onclick={(event) => {
			if (event.target === searchDialog) closeSearch();
		}}
	>
		<input
			class="search-input"
			type="search"
			aria-label="Search query"
			placeholder="Search by topic or API name"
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
	</dialog>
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
		min-width: 0;
	}

	.brand {
		display: inline-flex;
		align-items: center;
		gap: 0.55rem;
		font-weight: 700;
		font-size: 1rem;
		letter-spacing: -0.02em;
		flex-shrink: 0;
	}

	.brand-logo {
		width: 26px;
		height: 26px;
		display: block;
		flex-shrink: 0;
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
		flex-shrink: 0;
	}

	.mobile-nav-drawer {
		display: none;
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

	.icon-btn.mobile-nav-btn {
		display: none;
	}

	.modal-box::backdrop {
		background: rgba(0, 0, 0, 0.55);
	}

	.modal-box {
		width: min(580px, calc(100% - 1.5rem));
		margin: max(1rem, 10vh) auto auto;
		padding: 0;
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

	@media (max-width: 1024px) {
		.nav-left {
			gap: 1.25rem;
		}
		.nav-links {
			gap: 0.9rem;
		}
		.search-trigger {
			gap: 0.55rem;
		}
		.search-trigger kbd {
			display: none;
		}
	}

	@media (max-width: 860px) {
		.nav-links {
			display: none;
		}
		.icon-btn.mobile-nav-btn {
			display: inline-flex;
			padding: 0.42rem 0.5rem;
		}
		.mobile-nav-drawer {
			display: flex;
			flex-direction: column;
			padding: 0.65rem 1rem 1rem;
			background: var(--bg);
			border-bottom: 1px solid var(--border);
			box-shadow: 0 12px 24px rgba(0, 0, 0, 0.16);
		}
		.mobile-nav-drawer a {
			padding: 0.55rem 0.65rem;
			border-radius: 6px;
			font-size: 0.92rem;
			color: var(--text-muted);
		}
		.mobile-nav-drawer a:hover,
		.mobile-nav-drawer a.active {
			background: var(--bg-muted);
			color: var(--text);
			font-weight: 500;
		}
	}

	@media (max-width: 640px) {
		.nav-inner {
			padding: 0 0.85rem;
			gap: 0.5rem;
		}
		.nav-right {
			gap: 0.4rem;
		}
		.search-trigger {
			padding: 0.42rem 0.55rem;
			gap: 0;
		}
		.search-trigger-text,
		.theme-btn .btn-label,
		.github-btn {
			display: none;
		}
		.theme-btn {
			padding: 0.42rem 0.55rem;
		}
		.search-input {
			font-size: 16px;
		}
	}

	@media (max-width: 380px) {
		.version-pill {
			display: none;
		}
	}
</style>
