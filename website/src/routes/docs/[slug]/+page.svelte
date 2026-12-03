<script lang="ts">
	import { resolve } from '$app/paths';
	import CodeBlock from '$lib/components/CodeBlock.svelte';

	let { data } = $props();
</script>

<svelte:head>
	<title>{data.doc.title} — Korent Docs</title>
	<meta name="description" content={data.doc.description} />
</svelte:head>

<div class="doc-grid">
	<article class="prose">
		<div class="doc-eyebrow">{data.doc.group}</div>
		<h1>{data.doc.title}</h1>
		<p class="doc-desc">{data.doc.description}</p>

		{#each data.doc.sections as section}
			<section id={section.id} class="doc-section">
				<h2>
					<a href={`#${section.id}`} class="anchor">#</a>
					{section.heading}
				</h2>

				{#if section.paragraphs}
					{#each section.paragraphs as p}
						<p>{p}</p>
					{/each}
				{/if}

				{#if section.bullets}
					<ul>
						{#each section.bullets as b}
							<li>{b}</li>
						{/each}
					</ul>
				{/if}

				{#if section.code}
					{#each section.code as ex}
						<CodeBlock code={ex.code} lang={ex.lang} title={ex.title} />
					{/each}
				{/if}

				{#if section.note}
					<div class="callout">{section.note}</div>
				{/if}
			</section>
		{/each}

		<footer class="pager">
			{#if data.prev}
				<a href={resolve('/docs/[slug]', { slug: data.prev.slug })} class="pager-card">
					<span class="pager-label">&larr; Previous</span>
					<span class="pager-title">{data.prev.title}</span>
				</a>
			{:else}
				<div></div>
			{/if}

			{#if data.next}
				<a href={resolve('/docs/[slug]', { slug: data.next.slug })} class="pager-card right">
					<span class="pager-label">Next &rarr;</span>
					<span class="pager-title">{data.next.title}</span>
				</a>
			{/if}
		</footer>
	</article>

	<aside class="toc">
		<div class="toc-title">On this page</div>
		{#each data.doc.sections as section}
			<a href={`#${section.id}`} class="toc-link">{section.heading}</a>
		{/each}
	</aside>
</div>

<style>
	.doc-grid {
		display: grid;
		grid-template-columns: minmax(0, 760px) 210px;
		gap: 3rem;
		justify-content: space-between;
	}

	.doc-eyebrow {
		font-size: 0.78rem;
		font-weight: 600;
		color: var(--accent);
		margin-bottom: 0.35rem;
	}

	h1 {
		font-size: 2rem;
		letter-spacing: -0.03em;
		line-height: 1.15;
		margin: 0 0 0.65rem;
	}

	.doc-desc {
		font-size: 1.05rem;
		color: var(--text-muted);
		margin: 0 0 2rem;
		padding-bottom: 1.5rem;
		border-bottom: 1px solid var(--border);
	}

	.doc-section {
		scroll-margin-top: calc(var(--nav-height) + 1.5rem);
		margin-bottom: 2.5rem;
	}

	h2 {
		font-size: 1.35rem;
		letter-spacing: -0.02em;
		margin: 0 0 0.75rem;
		display: flex;
		align-items: center;
		gap: 0.4rem;
	}

	.anchor {
		color: var(--text-faint);
		font-weight: 400;
		opacity: 0.45;
	}

	h2:hover .anchor {
		opacity: 1;
		color: var(--accent);
	}

	.prose p {
		color: var(--text-muted);
		margin: 0 0 0.9rem;
	}

	.prose ul {
		margin: 0.5rem 0 1.25rem;
		padding-left: 1.25rem;
		color: var(--text-muted);
	}

	.prose li {
		margin-bottom: 0.45rem;
	}

	.callout {
		padding: 0.9rem 1.05rem;
		border-left: 3px solid var(--accent);
		background: var(--accent-soft);
		color: var(--text);
		border-radius: 0 6px 6px 0;
		font-size: 0.92rem;
		margin: 1rem 0;
	}

	.pager {
		display: grid;
		grid-template-columns: 1fr 1fr;
		gap: 1rem;
		margin-top: 3rem;
		padding-top: 1.5rem;
		border-top: 1px solid var(--border);
	}

	.pager-card {
		display: flex;
		flex-direction: column;
		gap: 0.2rem;
		padding: 0.9rem 1.05rem;
		border: 1px solid var(--border);
		border-radius: 8px;
		transition: border-color 140ms ease;
	}

	.pager-card:hover {
		border-color: var(--accent);
	}

	.pager-card.right {
		text-align: right;
	}

	.pager-label {
		font-size: 0.76rem;
		color: var(--text-faint);
	}

	.pager-title {
		font-weight: 600;
		font-size: 0.94rem;
	}

	.toc {
		position: sticky;
		top: calc(var(--nav-height) + 1.5rem);
		align-self: start;
		display: flex;
		flex-direction: column;
		gap: 0.45rem;
	}

	.toc-title {
		font-size: 0.74rem;
		font-weight: 700;
		text-transform: uppercase;
		letter-spacing: 0.06em;
		color: var(--text-faint);
		margin-bottom: 0.25rem;
	}

	.toc-link {
		font-size: 0.84rem;
		color: var(--text-muted);
	}

	.toc-link:hover {
		color: var(--text);
	}

	@media (max-width: 1180px) {
		.doc-grid {
			grid-template-columns: minmax(0, 1fr);
		}
		.toc {
			display: none;
		}
	}
</style>
