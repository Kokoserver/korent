<script lang="ts">
	import { page } from '$app/state';
	import { resolve } from '$app/paths';
	import { docs, navGroups, type NavGroup } from '#lib/docs/index.js';
	import Icon from '#lib/components/Icon.svelte';

	let { children } = $props();
	let mobileOpen = $state(false);

	let activeDoc = $derived(docs.find((d) => page.url.pathname.endsWith(`/docs/${d.slug}`)));

	function activeGroupForPath(pathname: string): NavGroup | undefined {
		return docs.find((d) => pathname.endsWith(`/docs/${d.slug}`))?.group;
	}

	let openGroups = $state<Record<NavGroup, boolean>>({
		'Getting Started': true,
		'User Guide': true,
		'Data & Authentication': false,
		'Batteries Included': false,
		Operations: false
	});

	$effect(() => {
		const activeGroup = activeGroupForPath(page.url.pathname);
		if (activeGroup && !openGroups[activeGroup]) {
			openGroups[activeGroup] = true;
		}
		mobileOpen = false;
	});

	function toggleGroup(group: NavGroup) {
		openGroups[group] = !openGroups[group];
	}

	function onKeydown(e: KeyboardEvent) {
		if (e.key === 'Escape' && mobileOpen) {
			mobileOpen = false;
		}
	}
</script>

<svelte:window onkeydown={onKeydown} />

<div class="docs-shell">
	<div class="mobile-docs-bar">
		<button
			type="button"
			class="mobile-toggle"
			aria-expanded={mobileOpen}
			aria-controls="docs-sidebar"
			onclick={() => (mobileOpen = !mobileOpen)}
		>
			<Icon name={mobileOpen ? 'close' : 'menu'} size={15} />
			<span>{mobileOpen ? 'Close' : 'Menu'}</span>
		</button>
		{#if activeDoc}
			<span class="mobile-breadcrumb">
				<span class="crumb-group">{activeDoc.group}</span>
				<Icon name="chevron-right" size={13} />
				<span class="crumb-title">{activeDoc.title}</span>
			</span>
		{/if}
	</div>

	{#if mobileOpen}
		<div
			class="sidebar-backdrop"
			aria-hidden="true"
			onclick={() => (mobileOpen = false)}
		></div>
	{/if}

	<aside id="docs-sidebar" class="sidebar" class:open={mobileOpen} aria-label="Documentation navigation">
		{#each navGroups as group}
			{@const items = docs.filter((d) => d.group === group)}
			{#if items.length > 0}
				{@const isOpen = openGroups[group]}
				{@const hasActive = items.some((item) => page.url.pathname.endsWith(`/docs/${item.slug}`))}
				<div class="nav-group" class:expanded={isOpen}>
					<button
						type="button"
						class="group-toggle"
						class:has-active={hasActive}
						aria-expanded={isOpen}
						onclick={() => toggleGroup(group)}
					>
						<span class="group-toggle-left">
							<Icon name="chevron-right" size={14} class="group-chevron" />
							<span class="group-label">{group}</span>
						</span>
						<span class="group-count">{items.length}</span>
					</button>

					{#if isOpen}
						<div class="group-items">
							{#each items.filter((i) => !i.parentSlug) as item}
								{@const subItems = items.filter((sub) => sub.parentSlug === item.slug)}
								<a
									href={resolve('/docs/[...slug]', { slug: item.slug })}
									class="sidebar-link"
									class:active={page.url.pathname.endsWith(`/docs/${item.slug}`)}
									aria-current={page.url.pathname.endsWith(`/docs/${item.slug}`) ? 'page' : undefined}
									onclick={() => (mobileOpen = false)}
								>
									{item.title}
								</a>
								{#if subItems.length > 0}
									<div class="sub-items">
										{#each subItems as sub}
											<a
												href={resolve('/docs/[...slug]', { slug: sub.slug })}
												class="sidebar-link sub-link"
												class:active={page.url.pathname.endsWith(`/docs/${sub.slug}`)}
												aria-current={page.url.pathname.endsWith(`/docs/${sub.slug}`) ? 'page' : undefined}
												onclick={() => (mobileOpen = false)}
											>
												{sub.title}
											</a>
										{/each}
									</div>
								{/if}
							{/each}
						</div>
					{/if}
				</div>
			{/if}
		{/each}
	</aside>

	<div class="docs-content">
		{@render children()}
	</div>
</div>

<style>
	.docs-shell {
		max-width: 1380px;
		margin: 0 auto;
		display: grid;
		grid-template-columns: 270px minmax(0, 1fr);
		min-height: calc(100vh - var(--nav-height));
	}

	.mobile-docs-bar,
	.sidebar-backdrop {
		display: none;
	}

	.sidebar {
		position: sticky;
		top: var(--nav-height);
		height: calc(100vh - var(--nav-height));
		overflow-y: auto;
		padding: 1.25rem 0.9rem 2.5rem 1.15rem;
		background: var(--bg-subtle);
		border-right: 1px solid var(--border);
	}

	.nav-group {
		margin-bottom: 0.45rem;
	}

	.group-toggle {
		width: 100%;
		display: flex;
		align-items: center;
		justify-content: space-between;
		gap: 0.5rem;
		padding: 0.45rem 0.55rem;
		border: 0;
		border-radius: 6px;
		background: transparent;
		color: var(--text-muted);
		text-align: left;
		transition: background 120ms ease, color 120ms ease;
	}

	.group-toggle:hover {
		background: var(--bg-muted);
		color: var(--text);
	}

	.group-toggle.has-active {
		color: var(--text);
	}

	.group-toggle-left {
		display: inline-flex;
		align-items: center;
		gap: 0.4rem;
		min-width: 0;
	}

	.group-toggle :global(.group-chevron) {
		color: var(--text-faint);
		transition: transform 140ms ease, color 120ms ease;
	}

	.nav-group.expanded .group-toggle :global(.group-chevron) {
		transform: rotate(90deg);
		color: var(--accent);
	}

	.group-label {
		font-size: 0.7rem;
		font-weight: 600;
		text-transform: uppercase;
		letter-spacing: 0.08em;
		white-space: nowrap;
		overflow: hidden;
		text-overflow: ellipsis;
	}

	.group-count {
		font-family: var(--font-mono);
		font-size: 0.68rem;
		color: var(--text-faint);
		padding: 0.05rem 0.38rem;
		border-radius: 999px;
		background: var(--bg-muted);
	}

	.group-items {
		margin: 0.25rem 0 0.65rem 0.9rem;
		padding-left: 0.55rem;
		border-left: 1px solid var(--border);
	}

	.sidebar-link {
		display: block;
		padding: 0.36rem 0.65rem;
		border-radius: 6px;
		font-size: 0.85rem;
		font-weight: 450;
		color: var(--text-muted);
		margin-bottom: 0.1rem;
		line-height: 1.4;
		transition: background 120ms ease, color 120ms ease;
	}

	.sidebar-link:hover {
		color: var(--text);
		background: var(--bg-muted);
	}

	.sidebar-link.active {
		color: var(--accent-text);
		background: var(--accent-soft);
		font-weight: 600;
	}

	.sub-items {
		margin: 0.1rem 0 0.35rem 0.75rem;
		padding-left: 0.55rem;
		border-left: 1px dashed var(--border);
	}

	.sidebar-link.sub-link {
		font-size: 0.8rem;
		padding: 0.28rem 0.55rem;
	}

	.docs-content {
		min-width: 0;
		padding: 2.25rem 2.25rem 4.5rem;
	}

	@media (max-width: 900px) {
		.docs-shell {
			grid-template-columns: minmax(0, 1fr);
			min-height: auto;
		}
		.mobile-docs-bar {
			display: flex;
			align-items: center;
			gap: 0.75rem;
			position: sticky;
			top: var(--nav-height);
			z-index: 30;
			padding: 0.6rem 1.25rem;
			background: color-mix(in srgb, var(--bg) 92%, transparent);
			backdrop-filter: blur(10px);
			border-bottom: 1px solid var(--border);
			min-width: 0;
		}
		.mobile-toggle {
			display: inline-flex;
			align-items: center;
			gap: 0.4rem;
			padding: 0.36rem 0.68rem;
			border-radius: 7px;
			border: 1px solid var(--border);
			background: var(--bg-subtle);
			color: var(--text);
			font-size: 0.84rem;
			font-weight: 500;
			flex-shrink: 0;
		}
		.mobile-breadcrumb {
			display: inline-flex;
			align-items: center;
			gap: 0.3rem;
			font-size: 0.82rem;
			color: var(--text-faint);
			min-width: 0;
			overflow: hidden;
		}
		.crumb-group {
			white-space: nowrap;
			flex-shrink: 0;
		}
		.crumb-title {
			color: var(--text);
			font-weight: 500;
			white-space: nowrap;
			overflow: hidden;
			text-overflow: ellipsis;
		}
		.sidebar-backdrop {
			display: block;
			position: fixed;
			inset: var(--nav-height) 0 0 0;
			z-index: 34;
			background: rgba(0, 0, 0, 0.45);
		}
		.sidebar {
			display: none;
			position: fixed;
			top: var(--nav-height);
			left: 0;
			bottom: 0;
			width: min(300px, 86vw);
			height: calc(100dvh - var(--nav-height));
			z-index: 35;
			border-right: 1px solid var(--border);
			box-shadow: 0 12px 32px rgba(0, 0, 0, 0.25);
		}
		.sidebar.open {
			display: block;
		}
		.docs-content {
			padding: 1.5rem 1.25rem 3rem;
		}
	}

	@media (max-width: 640px) {
		.mobile-docs-bar {
			padding: 0.55rem 1rem;
		}
		.crumb-group {
			display: none;
		}
		.mobile-breadcrumb :global(svg) {
			display: none;
		}
		.docs-content {
			padding: 1.25rem 1rem 3rem;
		}
	}
</style>
