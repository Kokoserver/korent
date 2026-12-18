<script lang="ts">
	import changelog from '../../../../CHANGELOG.md?raw';

	type ReleaseSection = {
		heading: string;
		items: string[];
	};

	type Release = {
		version: string;
		date: string;
		sections: ReleaseSection[];
	};

	function parseReleases(source: string): Release[] {
		const releases: Release[] = [];
		let current: Release | undefined;
		let section: ReleaseSection | undefined;

		for (const line of source.split(/\r?\n/)) {
			const releaseMatch = line.match(/^## (v\d+\.\d+\.\d+)(?:\s+-\s+(.+))?$/);
			if (releaseMatch) {
				current = {
					version: releaseMatch[1],
					date: releaseMatch[2] ?? '',
					sections: []
				};
				releases.push(current);
				section = undefined;
				continue;
			}

			if (!current) continue;

			const sectionMatch = line.match(/^### (.+)$/);
			if (sectionMatch) {
				section = { heading: sectionMatch[1], items: [] };
				current.sections.push(section);
				continue;
			}

			const itemMatch = line.match(/^- (.+)$/);
			if (itemMatch) {
				if (!section) {
					section = { heading: 'Highlights', items: [] };
					current.sections.push(section);
				}
				section.items.push(itemMatch[1]);
			}
		}

		return releases;
	}

	const releases = parseReleases(changelog);
	const latestRelease = releases[0];
	const historicalReleases = releases.slice(1);

	function releaseUrl(version: string): string {
		const path = version === 'v0.1.0' || version === 'v0.2.0' ? 'tree' : 'releases/tag';
		return `https://github.com/Kokoserver/korent/${path}/${version}`;
	}

	function releaseLinkLabel(version: string): string {
		return version === 'v0.1.0' || version === 'v0.2.0' ? 'View source tag' : 'GitHub release';
	}

	type InlinePart = { text: string; kind: 'text' | 'code' | 'strong' };

	function inlineParts(text: string): InlinePart[] {
		const out: InlinePart[] = [];
		for (const seg of text.split(/(\*\*[^*]+\*\*|`[^`]+`)/g)) {
			if (!seg) continue;
			if (seg.startsWith('**') && seg.endsWith('**')) {
				out.push({ text: seg.slice(2, -2).replace(/`/g, ''), kind: 'strong' });
			} else if (seg.startsWith('`') && seg.endsWith('`')) {
				out.push({ text: seg.slice(1, -1), kind: 'code' });
			} else {
				out.push({ text: seg, kind: 'text' });
			}
		}
		return out;
	}
</script>

<svelte:head>
	<title>Releases | Korent</title>
	<meta name="description" content="Korent release notes, newest first." />
</svelte:head>

<main class="release-page">
	<header class="page-header">
		<h1>Releases</h1>
		<p>What changed in Korent, from the latest release back to the first tag.</p>
	</header>

	{#if latestRelease}
		<section class="latest-release" aria-labelledby="latest-title">
			<div class="release-meta">
				<span class="latest-label">Latest release</span>
				{#if latestRelease.date}
					<time datetime={latestRelease.date}>{latestRelease.date}</time>
				{/if}
			</div>
			<h2 id="latest-title">{latestRelease.version}</h2>
			{#each latestRelease.sections as section}
				<div class="release-section">
					<h3>{section.heading}</h3>
					<ul>
						{#each section.items as item}
							<li>
								{#each inlineParts(item) as part}
									{#if part.kind === 'code'}<code>{part.text}</code>{:else if part.kind === 'strong'}<strong>{part.text}</strong>{:else}{part.text}{/if}
								{/each}
							</li>
						{/each}
					</ul>
				</div>
			{/each}
			<a class="release-link" href={releaseUrl(latestRelease.version)} target="_blank" rel="noreferrer">
				{releaseLinkLabel(latestRelease.version)}
			</a>
		</section>
	{/if}

	<section class="history" aria-labelledby="history-title">
		<h2 id="history-title">Earlier releases</h2>
		<ol>
			{#each historicalReleases as release}
				<li class="history-entry">
					<div class="history-meta">
						<h3>{release.version}</h3>
						{#if release.date}
							<time datetime={release.date}>{release.date}</time>
						{:else}
							<span>Date not listed</span>
						{/if}
					</div>
					<div class="history-content">
						{#each release.sections as section}
							<div class="release-section">
								<h4>{section.heading}</h4>
								<ul>
									{#each section.items as item}
										<li>
											{#each inlineParts(item) as part}
												{#if part.kind === 'code'}<code>{part.text}</code>{:else if part.kind === 'strong'}<strong>{part.text}</strong>{:else}{part.text}{/if}
											{/each}
										</li>
									{/each}
								</ul>
							</div>
						{/each}
						<a class="release-link" href={releaseUrl(release.version)} target="_blank" rel="noreferrer">
							{releaseLinkLabel(release.version)}
						</a>
					</div>
				</li>
			{/each}
		</ol>
	</section>
</main>

<style>
	.release-page {
		width: min(100% - 2.5rem, 880px);
		margin: 0 auto;
		padding: 3.25rem 0 5rem;
	}

	.page-header {
		padding-bottom: 1.75rem;
		border-bottom: 1px solid var(--border);
	}

	h1 {
		margin: 0 0 0.55rem;
		font-size: clamp(2.1rem, 5vw, 2.8rem);
		letter-spacing: -0.035em;
		line-height: 1.12;
	}

	.page-header p {
		margin: 0;
		max-width: 62ch;
		color: var(--text-muted);
		font-size: 1.05rem;
	}

	.latest-release {
		margin: 2rem 0 3.25rem;
		padding: 1.5rem;
		border: 1px solid var(--border);
		border-radius: var(--radius);
		background: var(--bg-subtle);
	}

	.release-meta {
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		gap: 0.8rem;
		color: var(--text-faint);
		font-size: 0.82rem;
		font-variant-numeric: tabular-nums;
	}

	.latest-label {
		padding: 0.16rem 0.48rem;
		border-radius: 999px;
		background: var(--accent-soft);
		color: var(--accent-text);
		font-weight: 600;
	}

	.latest-release h2 {
		margin: 0.65rem 0 1.2rem;
		font-family: var(--font-mono);
		font-size: 1.75rem;
		letter-spacing: -0.04em;
	}

	.release-section {
		margin: 1.2rem 0;
	}

	.release-section h3,
	.release-section h4 {
		margin: 0 0 0.35rem;
		font-size: 0.96rem;
		font-weight: 650;
	}

	.release-section ul {
		margin: 0;
		padding-left: 1.25rem;
		color: var(--text-muted);
	}

	.release-section li {
		padding-left: 0.15rem;
		margin: 0.3rem 0;
	}

	.release-link {
		display: inline-flex;
		align-items: center;
		gap: 0.35rem;
		margin-top: 0.55rem;
		color: var(--accent-text);
		font-size: 0.88rem;
		font-weight: 600;
		text-underline-offset: 0.2em;
	}

	.release-link:hover {
		text-decoration: underline;
	}

	.history > h2 {
		margin: 0 0 0.5rem;
		font-size: 1.45rem;
		letter-spacing: -0.025em;
	}

	.history ol {
		margin: 0;
		padding: 0;
		list-style: none;
	}

	.history-entry {
		display: grid;
		grid-template-columns: minmax(8rem, 0.28fr) minmax(0, 1fr);
		gap: 1.5rem;
		padding: 1.5rem 0;
		border-bottom: 1px solid var(--border);
	}

	.history-meta h3 {
		margin: 0 0 0.3rem;
		font-family: var(--font-mono);
		font-size: 1rem;
		letter-spacing: -0.03em;
	}

	.history-meta time,
	.history-meta span {
		color: var(--text-faint);
		font-size: 0.8rem;
		font-variant-numeric: tabular-nums;
	}

	.history-content {
		min-width: 0;
	}

	.history-content .release-section:first-child {
		margin-top: 0;
	}

	.history-content .release-section:last-child {
		margin-bottom: 0.8rem;
	}

	@media (max-width: 600px) {
		.release-page {
			width: min(100% - 2rem, 880px);
			padding-top: 2.25rem;
		}

		.latest-release {
			padding: 1.1rem;
		}

		.history-entry {
			grid-template-columns: minmax(0, 1fr);
			gap: 0.6rem;
		}
	}
</style>
