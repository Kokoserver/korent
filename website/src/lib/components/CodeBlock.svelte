<script lang="ts">
	let {
		code,
		lang = 'zig',
		title = ''
	}: {
		code: string;
		lang?: string;
		title?: string;
	} = $props();

	let copied = $state(false);

	async function copyCode() {
		try {
			await navigator.clipboard.writeText(code);
			copied = true;
			setTimeout(() => (copied = false), 1800);
		} catch {
			// Clipboard unavailable in restricted contexts.
		}
	}
</script>

<div class="code-card">
	<div class="code-header">
		<span class="code-title">{title || lang}</span>
		<div class="code-actions">
			{#if title}
				<span class="code-lang">{lang}</span>
			{/if}
			<button class="copy-btn" onclick={copyCode} aria-label="Copy code">
				{copied ? 'Copied' : 'Copy'}
			</button>
		</div>
	</div>
	<pre><code>{code}</code></pre>
</div>

<style>
	.code-card {
		border: 1px solid var(--code-border);
		border-radius: var(--radius);
		background: var(--code-bg);
		color: var(--code-text);
		overflow: hidden;
		margin: 1rem 0 1.25rem;
	}

	.code-header {
		display: flex;
		align-items: center;
		justify-content: space-between;
		padding: 0.5rem 0.9rem;
		border-bottom: 1px solid var(--code-border);
		font-size: 0.78rem;
		color: #a1a1aa;
	}

	.code-title {
		font-family: var(--font-mono);
	}

	.code-actions {
		display: flex;
		align-items: center;
		gap: 0.65rem;
	}

	.code-lang {
		text-transform: uppercase;
		font-size: 0.68rem;
		letter-spacing: 0.06em;
		color: #71717a;
	}

	.copy-btn {
		background: transparent;
		border: 1px solid #3f3f46;
		color: #e4e4e7;
		border-radius: 5px;
		padding: 0.18rem 0.55rem;
		font-size: 0.74rem;
		transition: background 120ms ease, border-color 120ms ease;
	}

	.copy-btn:hover {
		background: #27272a;
		border-color: #71717a;
	}

	pre {
		margin: 0;
		padding: 1rem 1.1rem;
		overflow-x: auto;
		font-size: 0.86rem;
		line-height: 1.6;
	}
</style>
