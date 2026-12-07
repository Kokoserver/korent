<svelte:head>
	<title>Contributing — Korent</title>
	<meta name="description" content="Why Korent began, and how to contribute to the Zig web framework." />
</svelte:head>

<main class="contributing-page">
	<header class="page-header">
		<h1>Contributing to Korent</h1>
		<p class="origin-story">
			I came from Python and wanted more performance, so I started building Korent in Zig.
		</p>
		<p>
			If you build backend services in Zig or are making the move from Python, contributions are
			welcome. Start with a focused change, run the checks, and open an issue if you are unsure where
			to begin.
		</p>
	</header>

	<section class="next-step" aria-labelledby="next-step-title">
		<h2 id="next-step-title">Pick a useful next step</h2>
		<p>
			Read the contribution guide for the full workflow, or browse open issues to find a task or
			discuss an idea before you start.
		</p>
		<div class="actions">
			<a
				class="primary-link"
				href="https://github.com/Kokoserver/korent/blob/main/CONTRIBUTING.md"
				target="_blank"
				rel="noreferrer"
			>
				Read CONTRIBUTING.md
			</a>
			<a
				class="secondary-link"
				href="https://github.com/Kokoserver/korent/issues"
				target="_blank"
				rel="noreferrer"
			>
				Browse GitHub issues
			</a>
		</div>
	</section>

	<section aria-labelledby="first-steps">
		<h2 id="first-steps">Start with the project</h2>
		<ol class="steps">
			<li>
				<h3>Install Zig 0.16.0</h3>
				<p>Korent currently targets Zig 0.16.0.</p>
			</li>
			<li>
				<h3>Find the right place to work</h3>
				<p>
					The contributor guide maps the source, tests, and examples so you can find the subsystem
					that owns your change.
				</p>
			</li>
			<li>
				<h3>Run the checks</h3>
				<p>Before opening a pull request, run the test suite and Linux musl cross-build:</p>
				<pre><code>zig build test
zig build -Doptimize=ReleaseSafe -Dtarget=x86_64-linux-musl</code></pre>
			</li>
		</ol>
	</section>

</main>

<style>
	.contributing-page {
		width: min(100% - 2.5rem, 760px);
		margin: 0 auto;
		padding: 3.25rem 0 5rem;
	}

	.page-header {
		padding-bottom: 2rem;
		border-bottom: 1px solid var(--border);
	}

	h1 {
		margin: 0 0 1rem;
		font-size: clamp(2.1rem, 5vw, 2.8rem);
		letter-spacing: -0.035em;
		line-height: 1.12;
	}

	.page-header p,
	section > p,
	.steps p {
		color: var(--text-muted);
	}

	.page-header p {
		margin: 0.8rem 0 0;
		max-width: 68ch;
	}

	.page-header .origin-story {
		margin-top: 0;
		color: var(--text);
		font-size: 1.28rem;
		font-weight: 550;
		letter-spacing: -0.02em;
		line-height: 1.45;
	}

	section {
		padding-top: 2rem;
	}

	h2 {
		margin: 0 0 1rem;
		font-size: 1.4rem;
		letter-spacing: -0.025em;
	}

	.steps {
		margin: 0;
		padding-left: 1.25rem;
	}

	.steps li {
		padding-left: 0.35rem;
		margin: 1.25rem 0;
	}

	.steps h3 {
		margin: 0 0 0.3rem;
		font-size: 1rem;
	}

	.steps p {
		margin: 0.3rem 0;
	}

	pre {
		overflow-x: auto;
		margin: 0.8rem 0 0;
		padding: 0.9rem 1rem;
		border: 1px solid var(--code-border);
		border-radius: var(--radius);
		background: var(--code-bg);
		color: var(--code-text);
		font-family: var(--font-mono);
		font-size: 0.84rem;
		line-height: 1.7;
	}

	.next-step {
		margin-top: 2.25rem;
		padding: 1.4rem;
		border: 1px solid var(--border);
		border-radius: var(--radius);
		background: var(--bg-subtle);
	}

	.next-step > p {
		margin: -0.4rem 0 1.2rem;
	}

	.actions {
		display: flex;
		flex-wrap: wrap;
		gap: 0.7rem;
	}

	.primary-link,
	.secondary-link {
		display: inline-flex;
		align-items: center;
		justify-content: center;
		min-height: 2.5rem;
		padding: 0.45rem 0.85rem;
		border: 1px solid var(--border-strong);
		border-radius: 7px;
		font-size: 0.88rem;
		font-weight: 600;
	}

	.primary-link {
		border-color: var(--accent);
		background: var(--accent);
		color: #09090b;
	}

	.secondary-link:hover {
		background: var(--bg-muted);
	}

	@media (max-width: 600px) {
		.contributing-page {
			width: min(100% - 2rem, 760px);
			padding-top: 2.25rem;
		}

		.next-step {
			padding: 1.1rem;
		}
	}
</style>
