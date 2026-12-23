<script lang="ts">
	import { resolve } from '$app/paths';
	import CodeBlock from '#lib/components/CodeBlock.svelte';
	import Icon from '#lib/components/Icon.svelte';
	import { formatInline, stripInlineMarkdown } from '#lib/format.js';
	import { siteUrl } from '#lib/llms.js';
	import type { CalloutKind } from '#lib/docs/types.js';

	let { data } = $props();
	let activeSectionId = $state('');
	let copiedMd = $state(false);
	let mobileTocOpen = $state(false);

	const markdownHref = $derived(`${resolve('/docs/[...slug]', { slug: data.doc.slug })}.md`);
	const jsonLd = $derived(
		JSON.stringify({
			'@context': 'https://schema.org',
			'@type': 'TechArticle',
			headline: data.doc.title,
			description: stripInlineMarkdown(data.doc.description),
			url: `${siteUrl}/docs/${data.doc.slug}`,
			inLanguage: 'en',
			isPartOf: {
				'@type': 'WebSite',
				name: 'Korent Documentation',
				url: siteUrl
			}
		})
	);

	async function copyMarkdown() {
		try {
			await navigator.clipboard.writeText(data.markdown);
			copiedMd = true;
			setTimeout(() => (copiedMd = false), 1800);
		} catch {
			// Clipboard unavailable in restricted contexts.
		}
	}

	const calloutDefaults: Record<CalloutKind, string> = {
		info: 'Info',
		tip: 'Tip',
		warning: 'Warning',
		technical: 'Technical Details',
		check: 'Recap'
	};

	$effect(() => {
		const sections = data.doc.sections;
		activeSectionId = sections[0]?.id ?? '';

		const elements = sections
			.map((s) => document.getElementById(s.id))
			.filter((el): el is HTMLElement => el !== null);

		if (elements.length === 0 || typeof IntersectionObserver === 'undefined') return;

		const observer = new IntersectionObserver(
			(entries) => {
				for (const entry of entries) {
					if (entry.isIntersecting) {
						activeSectionId = entry.target.id;
					}
				}
			},
			{ rootMargin: '-80px 0px -65% 0px', threshold: 0 }
		);

		for (const el of elements) observer.observe(el);
		return () => observer.disconnect();
	});
</script>

<svelte:head>
	<title>{data.doc.title} | Korent Docs</title>
	<meta name="description" content={stripInlineMarkdown(data.doc.description)} />
	<link rel="alternate" type="text/markdown" href={`${siteUrl}/docs/${data.doc.slug}.md`} title={`${data.doc.title} (Markdown)`} />
	{@html `<script type="application/ld+json">${jsonLd}</script>`}
</svelte:head>

<div class="doc-grid">
	<main class="prose">
		<div class="doc-topbar">
			<div class="doc-eyebrow">{data.doc.group}</div>
			<div class="agent-actions" aria-label="AI agent actions">
				<button type="button" class="agent-btn" onclick={copyMarkdown}>
					<Icon name={copiedMd ? 'copied' : 'copy'} size={13} />
					<span>{copiedMd ? 'Copied Markdown' : 'Copy Markdown'}</span>
				</button>
				<a class="agent-btn" href={markdownHref} target="_blank" rel="noreferrer">
					<span>View .md</span>
				</a>
			</div>
		</div>
		<h1>{data.doc.title}</h1>
		<p class="doc-desc">{@html formatInline(data.doc.description)}</p>

		{#if data.doc.sections.length > 1}
			<details class="mobile-toc" bind:open={mobileTocOpen}>
				<summary>
					<span>On this page</span>
					<Icon name="chevron-right" size={14} class="mobile-toc-chevron" />
				</summary>
				<nav class="mobile-toc-list" aria-label="On this page">
					{#each data.doc.sections as section}
						<a
							href={`#${section.id}`}
							class="mobile-toc-link"
							class:active={activeSectionId === section.id}
							onclick={() => (mobileTocOpen = false)}
						>
							{stripInlineMarkdown(section.heading)}
						</a>
					{/each}
				</nav>
			</details>
		{/if}

		{#each data.doc.sections as section}
			<section id={section.id} class="doc-section">
				<h2>
					<a href={`#${section.id}`} class="anchor" aria-hidden="true">#</a>
					<span>{@html formatInline(section.heading)}</span>
				</h2>

				{#if section.paragraphs}
					{#each section.paragraphs as p}
						<p>{@html formatInline(p)}</p>
					{/each}
				{/if}

				{#if section.code}
					{#each section.code as ex}
						<CodeBlock code={ex.code} lang={ex.lang} title={ex.title} caption={ex.caption} />
					{/each}
				{/if}

				{#if section.steps}
					<ol class="walkthrough-steps">
						{#each section.steps as step, idx}
							<li class="walkthrough-step">
								<div class="step-badge">Step {idx + 1}</div>
								<div class="step-body">
									<div class="step-title">{@html formatInline(step.title)}</div>
									<p class="step-detail">{@html formatInline(step.detail)}</p>
								</div>
							</li>
						{/each}
					</ol>
				{/if}

				{#if section.bullets}
					<ul>
						{#each section.bullets as b}
							<li>{@html formatInline(b)}</li>
						{/each}
					</ul>
				{/if}

				{#if section.table}
					<div class="table-wrap">
						<table>
							<thead>
								<tr>
									{#each section.table.headers as header}
										<th>{header}</th>
									{/each}
								</tr>
							</thead>
							<tbody>
								{#each section.table.rows as row}
									<tr>
										{#each row as cell}
											<td>{@html formatInline(cell)}</td>
										{/each}
									</tr>
								{/each}
							</tbody>
						</table>
					</div>
				{/if}

				{#if section.callouts}
					{#each section.callouts as c}
						<div class="callout callout-{c.kind}">
							<div class="callout-title">
								<Icon name={c.kind} size={15} />
								<span>{c.title ?? calloutDefaults[c.kind]}</span>
							</div>
							<div class="callout-body">{@html formatInline(c.body)}</div>
						</div>
					{/each}
				{/if}

				{#if section.details}
					{#each section.details as d}
						<details class="tech-details">
							<summary>
								<Icon name="chevron-right" size={15} class="details-chevron" />
								<span>{d.summary}</span>
							</summary>
							<div class="tech-details-body">
								<p>{@html formatInline(d.body)}</p>
								{#if d.code}
									<CodeBlock
										code={d.code.code}
										lang={d.code.lang}
										title={d.code.title}
										caption={d.code.caption}
									/>
								{/if}
							</div>
						</details>
					{/each}
				{/if}

				{#if section.note}
					<div class="callout callout-info">
						<div class="callout-title">
							<Icon name="info" size={15} />
							<span>Note</span>
						</div>
						<div class="callout-body">{@html formatInline(section.note)}</div>
					</div>
				{/if}
			</section>
		{/each}

		<footer class="pager">
			{#if data.prev}
				<a href={resolve('/docs/[...slug]', { slug: data.prev.slug })} class="pager-card">
					<span class="pager-label">
						<Icon name="arrow-left" size={13} />
						<span>Previous</span>
					</span>
					<span class="pager-title">{data.prev.title}</span>
					<span class="pager-group">{data.prev.group}</span>
				</a>
			{:else}
				<div class="pager-spacer"></div>
			{/if}

			{#if data.next}
				<a href={resolve('/docs/[...slug]', { slug: data.next.slug })} class="pager-card right">
					<span class="pager-label">
						<span>Next</span>
						<Icon name="arrow-right" size={13} />
					</span>
					<span class="pager-title">{data.next.title}</span>
					<span class="pager-group">{data.next.group}</span>
				</a>
			{/if}
		</footer>
	</main>

	<aside class="toc" aria-label="Table of contents">
		<div class="toc-title">On this page</div>
		{#each data.doc.sections as section}
			<a
				href={`#${section.id}`}
				class="toc-link"
				class:active={activeSectionId === section.id}
			>
				{stripInlineMarkdown(section.heading)}
			</a>
		{/each}
	</aside>
</div>

<style>
	.doc-grid {
		display: grid;
		grid-template-columns: minmax(0, 820px) 210px;
		gap: 3rem;
		justify-content: space-between;
	}

	.prose {
		min-width: 0;
		width: 100%;
	}

	.mobile-toc {
		display: none;
		margin: 0 0 1.75rem;
		border: 1px solid var(--border);
		border-radius: var(--radius);
		background: var(--bg-subtle);
		overflow: hidden;
	}

	.mobile-toc summary {
		display: flex;
		align-items: center;
		justify-content: space-between;
		gap: 0.5rem;
		padding: 0.65rem 0.9rem;
		font-size: 0.82rem;
		font-weight: 600;
		color: var(--text);
		cursor: pointer;
		list-style: none;
	}

	.mobile-toc summary::-webkit-details-marker {
		display: none;
	}

	.mobile-toc summary :global(.mobile-toc-chevron) {
		color: var(--text-faint);
		transition: transform 140ms ease;
	}

	.mobile-toc[open] summary {
		border-bottom: 1px solid var(--border);
	}

	.mobile-toc[open] summary :global(.mobile-toc-chevron) {
		transform: rotate(90deg);
		color: var(--accent);
	}

	.mobile-toc-list {
		display: flex;
		flex-direction: column;
		padding: 0.45rem 0.65rem;
		gap: 0.1rem;
	}

	.mobile-toc-link {
		padding: 0.35rem 0.45rem;
		border-radius: 5px;
		font-size: 0.84rem;
		color: var(--text-muted);
		line-height: 1.4;
	}

	.mobile-toc-link.active {
		color: var(--accent-text);
		background: var(--accent-soft);
		font-weight: 500;
	}

	.doc-topbar {
		display: flex;
		align-items: center;
		justify-content: space-between;
		gap: 0.75rem;
		flex-wrap: wrap;
		margin-bottom: 0.4rem;
		max-width: 680px;
	}

	.doc-eyebrow {
		font-size: 0.76rem;
		font-weight: 600;
		color: var(--accent);
		letter-spacing: 0.02em;
	}

	.agent-actions {
		display: inline-flex;
		align-items: center;
		flex-wrap: wrap;
		gap: 0.4rem;
	}

	.agent-btn {
		display: inline-flex;
		align-items: center;
		gap: 0.35rem;
		padding: 0.22rem 0.55rem;
		border-radius: 5px;
		border: 1px solid var(--border);
		background: var(--bg-subtle);
		color: var(--text-muted);
		font-size: 0.74rem;
		font-weight: 500;
		line-height: 1.3;
		transition: border-color 120ms ease, color 120ms ease, background 120ms ease;
	}

	.agent-btn:hover {
		border-color: var(--border-strong);
		color: var(--text);
		background: var(--bg-muted);
	}

	h1 {
		font-size: clamp(1.45rem, 3.6vw, 2rem);
		font-weight: 600;
		letter-spacing: -0.03em;
		line-height: 1.18;
		color: var(--text);
		margin: 0 0 0.6rem;
		max-width: 680px;
		overflow-wrap: break-word;
	}

	.doc-desc {
		font-size: 0.95rem;
		line-height: 1.6;
		color: var(--text-muted);
		margin: 0 0 1.75rem;
		padding-bottom: 1.4rem;
		border-bottom: 1px solid var(--border);
		max-width: 680px;
		overflow-wrap: break-word;
	}

	.doc-section {
		scroll-margin-top: calc(var(--nav-height) + 1.5rem);
		margin-bottom: 2rem;
		min-width: 0;
	}

	.doc-section + .doc-section {
		padding-top: 1.75rem;
		border-top: 1px solid var(--border);
	}

	h2 {
		font-size: clamp(1.12rem, 2.8vw, 1.35rem);
		font-weight: 600;
		letter-spacing: -0.02em;
		line-height: 1.3;
		color: var(--text);
		margin: 0 0 0.75rem;
		display: flex;
		align-items: baseline;
		gap: 0.35rem;
		max-width: 680px;
	}

	h2 span {
		min-width: 0;
		overflow-wrap: break-word;
	}

	h2 :global(code) {
		font-size: 0.84em;
		font-weight: 500;
	}

	.anchor {
		color: var(--text-faint);
		font-weight: 400;
		opacity: 0.35;
		flex-shrink: 0;
		transition: opacity 120ms ease, color 120ms ease;
	}

	h2:hover .anchor {
		opacity: 1;
		color: var(--accent);
	}

	.prose p {
		color: var(--text-muted);
		margin: 0 0 0.85rem;
		line-height: 1.68;
		max-width: 680px;
		overflow-wrap: break-word;
	}

	.prose :global(strong) {
		color: var(--text);
		font-weight: 600;
	}

	.prose :global(.inline-link) {
		color: var(--accent-text);
		text-decoration: underline;
		text-underline-offset: 2px;
	}

	.prose :global(.inline-link:hover) {
		color: var(--accent);
	}

	.prose ul {
		margin: 0.4rem 0 1.05rem;
		padding-left: 1.2rem;
		color: var(--text-muted);
		max-width: 680px;
	}

	.prose li {
		margin-bottom: 0.4rem;
		line-height: 1.64;
		overflow-wrap: break-word;
	}

	/* FastAPI-style step-by-step walkthrough */
	.walkthrough-steps {
		list-style: none;
		padding: 0;
		margin: 1.15rem 0 1.5rem;
		display: flex;
		flex-direction: column;
		gap: 0.75rem;
	}

	.walkthrough-step {
		display: grid;
		grid-template-columns: 68px minmax(0, 1fr);
		gap: 0.75rem;
		align-items: start;
		padding: 0.78rem 0.9rem;
		border: 1px solid var(--border);
		border-radius: var(--radius);
		background: var(--bg-subtle);
		margin-bottom: 0;
	}

	.step-badge {
		font-family: var(--font-mono);
		font-size: 0.7rem;
		font-weight: 700;
		text-transform: uppercase;
		letter-spacing: 0.04em;
		color: var(--accent-text);
		background: var(--accent-soft);
		padding: 0.2rem 0.45rem;
		border-radius: 5px;
		text-align: center;
		margin-top: 0.1rem;
	}

	.step-body {
		min-width: 0;
	}

	.step-title {
		font-weight: 600;
		color: var(--text);
		font-size: 0.9rem;
		margin-bottom: 0.2rem;
		overflow-wrap: break-word;
	}

	.step-detail {
		margin: 0 !important;
		font-size: 0.86rem;
		line-height: 1.58;
		color: var(--text-muted);
		overflow-wrap: break-word;
	}

	/* Reference tables */
	.table-wrap {
		width: 100%;
		max-width: 100%;
		overflow-x: auto;
		-webkit-overflow-scrolling: touch;
		margin: 1.1rem 0 1.5rem;
		border: 1px solid var(--border);
		border-radius: var(--radius);
	}

	table {
		width: 100%;
		border-collapse: collapse;
		font-size: 0.84rem;
		line-height: 1.52;
		text-align: left;
	}

	thead {
		background: var(--bg-muted);
	}

	th {
		padding: 0.58rem 0.78rem;
		font-weight: 600;
		color: var(--text);
		border-bottom: 1px solid var(--border);
		white-space: nowrap;
	}

	td {
		padding: 0.58rem 0.78rem;
		color: var(--text-muted);
		border-bottom: 1px solid var(--border);
		vertical-align: top;
	}

	tbody tr:last-child td {
		border-bottom: 0;
	}

	/* Admonition callouts */
	.callout {
		padding: 0.78rem 0.95rem;
		border-left: 3px solid var(--accent);
		border-radius: 0 var(--radius) var(--radius) 0;
		font-size: 0.88rem;
		margin: 1rem 0;
		border-top: 1px solid var(--border);
		border-right: 1px solid var(--border);
		border-bottom: 1px solid var(--border);
	}

	.callout-title {
		display: flex;
		align-items: center;
		gap: 0.38rem;
		font-size: 0.72rem;
		font-weight: 700;
		text-transform: uppercase;
		letter-spacing: 0.05em;
		margin-bottom: 0.3rem;
	}

	.callout-body {
		color: var(--text-muted);
		line-height: 1.58;
		overflow-wrap: break-word;
		min-width: 0;
	}

	.callout-info {
		border-left-color: #2563eb;
		background: rgba(37, 99, 235, 0.07);
	}
	.callout-info .callout-title {
		color: #2563eb;
	}

	.callout-tip {
		border-left-color: #059669;
		background: rgba(5, 150, 105, 0.08);
	}
	.callout-tip .callout-title {
		color: #059669;
	}

	.callout-warning {
		border-left-color: #d97706;
		background: rgba(217, 119, 6, 0.09);
	}
	.callout-warning .callout-title {
		color: #d97706;
	}

	.callout-technical {
		border-left-color: #7c3aed;
		background: rgba(124, 58, 237, 0.07);
	}
	.callout-technical .callout-title {
		color: #7c3aed;
	}

	.callout-check {
		border-left-color: #0d9488;
		background: rgba(13, 148, 136, 0.08);
	}
	.callout-check .callout-title {
		color: #0d9488;
	}

	:global(html.dark) .callout-info .callout-title {
		color: #60a5fa;
	}
	:global(html.dark) .callout-tip .callout-title {
		color: #34d399;
	}
	:global(html.dark) .callout-warning .callout-title {
		color: #fbbf24;
	}
	:global(html.dark) .callout-technical .callout-title {
		color: #a78bfa;
	}
	:global(html.dark) .callout-check .callout-title {
		color: #2dd4bf;
	}

	/* Collapsible Technical Details */
	.tech-details {
		border: 1px solid var(--border);
		border-radius: var(--radius);
		background: var(--bg-subtle);
		margin: 1rem 0 1.25rem;
		overflow: hidden;
	}

	.tech-details summary {
		padding: 0.72rem 1rem;
		font-size: 0.88rem;
		font-weight: 600;
		color: var(--text);
		cursor: pointer;
		list-style: none;
		display: flex;
		align-items: flex-start;
		gap: 0.45rem;
	}

	.tech-details summary::-webkit-details-marker {
		display: none;
	}

	.tech-details summary span {
		min-width: 0;
		overflow-wrap: break-word;
	}

	.tech-details summary :global(.details-chevron) {
		color: var(--accent);
		margin-top: 0.2rem;
		transition: transform 140ms ease;
	}

	.tech-details[open] summary :global(.details-chevron) {
		transform: rotate(90deg);
	}

	.tech-details[open] summary {
		border-bottom: 1px solid var(--border);
	}

	.tech-details-body {
		padding: 0.85rem 1rem 0.5rem;
		font-size: 0.9rem;
		min-width: 0;
		overflow-wrap: break-word;
	}

	/* Pager */
	.pager {
		display: grid;
		grid-template-columns: minmax(0, 1fr) minmax(0, 1fr);
		gap: 1rem;
		margin-top: 3rem;
		padding-top: 1.5rem;
		border-top: 1px solid var(--border);
	}

	.pager-card {
		display: flex;
		flex-direction: column;
		gap: 0.15rem;
		padding: 0.95rem 1.1rem;
		border: 1px solid var(--border);
		border-radius: 8px;
		min-width: 0;
		overflow-wrap: break-word;
		transition: border-color 140ms ease, background 140ms ease;
	}

	.pager-card:hover {
		border-color: var(--accent);
		background: var(--bg-subtle);
	}

	.pager-card.right {
		text-align: right;
		align-items: flex-end;
	}

	.pager-label {
		display: inline-flex;
		align-items: center;
		gap: 0.3rem;
		font-size: 0.74rem;
		color: var(--text-faint);
	}

	.pager-title {
		font-weight: 600;
		font-size: 0.95rem;
		color: var(--text);
	}

	.pager-group {
		font-size: 0.74rem;
		color: var(--text-faint);
	}

	/* Right TOC */
	.toc {
		position: sticky;
		top: calc(var(--nav-height) + 1.5rem);
		align-self: start;
		display: flex;
		flex-direction: column;
		gap: 0.3rem;
		border-left: 1px solid var(--border);
		padding-left: 0.9rem;
	}

	.toc-title {
		font-size: 0.7rem;
		font-weight: 600;
		text-transform: uppercase;
		letter-spacing: 0.08em;
		color: var(--text-faint);
		margin-bottom: 0.4rem;
	}

	.toc-link {
		font-size: 0.8rem;
		color: var(--text-faint);
		padding: 0.22rem 0;
		line-height: 1.4;
		transition: color 120ms ease;
	}

	.toc-link:hover {
		color: var(--text);
	}

	.toc-link.active {
		color: var(--accent-text);
		font-weight: 500;
	}

	@media (max-width: 1180px) {
		.doc-grid {
			grid-template-columns: minmax(0, 1fr);
		}
		.toc {
			display: none;
		}
		.mobile-toc {
			display: block;
		}
	}

	@media (max-width: 900px) {
		.doc-section {
			scroll-margin-top: calc(var(--nav-height) + 4.25rem);
		}
	}

	@media (max-width: 640px) {
		.anchor {
			display: none;
		}
		.doc-desc {
			font-size: 0.88rem;
			margin-bottom: 1.25rem;
			padding-bottom: 1rem;
		}
		.doc-section {
			margin-bottom: 1.65rem;
		}
		.doc-section + .doc-section {
			padding-top: 1.4rem;
		}
		.walkthrough-step {
			grid-template-columns: minmax(0, 1fr);
			gap: 0.35rem;
			padding: 0.72rem 0.8rem;
		}
		.step-badge {
			justify-self: start;
		}
		th,
		td {
			padding: 0.48rem 0.62rem;
			font-size: 0.8rem;
		}
		.callout {
			font-size: 0.84rem;
			padding: 0.7rem 0.82rem;
		}
		.tech-details summary {
			font-size: 0.84rem;
			padding: 0.6rem 0.8rem;
		}
		.tech-details-body {
			font-size: 0.84rem;
			padding: 0.7rem 0.8rem 0.45rem;
		}
		.pager {
			grid-template-columns: minmax(0, 1fr);
			margin-top: 1.75rem;
		}
		.pager-spacer {
			display: none;
		}
	}
</style>
