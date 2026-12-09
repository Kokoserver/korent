<script lang="ts">
	import { page } from '$app/state';
	import { resolve } from '$app/paths';
	import { docs, navGroups } from '$lib/docs';
	import Icon from '$lib/components/Icon.svelte';

	let { children } = $props();
	let mobileOpen = $state(false);
</script>

<div class="docs-shell">
	<button class="mobile-toggle" onclick={() => (mobileOpen = !mobileOpen)}>
		<Icon name={mobileOpen ? 'close' : 'menu'} size={15} />
		<span>{mobileOpen ? 'Close Menu' : 'Docs Menu'}</span>
	</button>

	<aside class="sidebar" class:open={mobileOpen} aria-label="Documentation navigation">
		{#each navGroups as group}
			{@const items = docs.filter((d) => d.group === group)}
			{#if items.length > 0}
				<div class="nav-group">
					<div class="group-label">{group}</div>
					{#each items as item}
						<a
							href={resolve('/docs/[slug]', { slug: item.slug })}
							class="sidebar-link"
							class:active={page.url.pathname.endsWith(`/docs/${item.slug}`)}
							onclick={() => (mobileOpen = false)}
						>
							{item.title}
						</a>
					{/each}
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
		grid-template-columns: 265px minmax(0, 1fr);
		min-height: calc(100vh - var(--nav-height));
	}

	.mobile-toggle {
		display: none;
	}

	.sidebar {
		position: sticky;
		top: var(--nav-height);
		height: calc(100vh - var(--nav-height));
		overflow-y: auto;
		padding: 1.5rem 1rem 2.5rem 1.25rem;
		border-right: 1px solid var(--border);
	}

	.nav-group {
		margin-bottom: 1.45rem;
	}

	.group-label {
		font-size: 0.72rem;
		font-weight: 700;
		text-transform: uppercase;
		letter-spacing: 0.06em;
		color: var(--text-faint);
		padding: 0 0.65rem;
		margin-bottom: 0.45rem;
	}

	.sidebar-link {
		display: block;
		padding: 0.4rem 0.65rem;
		border-radius: 6px;
		font-size: 0.88rem;
		color: var(--text-muted);
		margin-bottom: 0.12rem;
		line-height: 1.35;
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

	.docs-content {
		min-width: 0;
		padding: 2.25rem 2.25rem 4.5rem;
	}

	@media (max-width: 900px) {
		.docs-shell {
			grid-template-columns: 1fr;
		}
		.mobile-toggle {
			display: inline-flex;
			align-items: center;
			gap: 0.45rem;
			margin: 1rem 1.25rem 0;
			padding: 0.5rem 0.85rem;
			border-radius: 7px;
			border: 1px solid var(--border);
			background: var(--bg-subtle);
			color: var(--text);
			font-size: 0.88rem;
			text-align: left;
		}
		.sidebar {
			display: none;
			position: static;
			height: auto;
			border-right: 0;
			border-bottom: 1px solid var(--border);
		}
		.sidebar.open {
			display: block;
		}
		.docs-content {
			padding: 1.5rem 1.25rem 3rem;
		}
	}
</style>
