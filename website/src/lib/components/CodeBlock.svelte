<script lang="ts">
	import Prism from 'prismjs';
	import Icon from '#lib/components/Icon.svelte';
	import 'prismjs/components/prism-bash';
	import 'prismjs/components/prism-docker';
	import 'prismjs/components/prism-http';
	import 'prismjs/components/prism-json';
	import 'prismjs/components/prism-markup';
	import 'prismjs/components/prism-sql';
	import 'prismjs/components/prism-typescript';
	import 'prismjs/components/prism-zig';

	let {
		code,
		lang = 'zig',
		title = '',
		caption = ''
	}: {
		code: string;
		lang?: string;
		title?: string;
		caption?: string;
	} = $props();

	let copied = $state(false);
	const prismLang = $derived(lang === 'html' || lang === 'kora' ? 'markup' : lang === 'ts' ? 'typescript' : lang);
	let highlightedCode = $derived.by(() => {
		const grammar = Object.hasOwn(Prism.languages, prismLang) ? Prism.languages[prismLang] : undefined;
		return grammar ? Prism.highlight(code, grammar, prismLang) : Prism.util.encode(code);
	});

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

<figure class="code-figure">
	<div class="code-card">
		<div class="code-header">
			<span class="code-title">{title || lang}</span>
			<div class="code-actions">
				{#if title}
					<span class="code-lang">{lang}</span>
				{/if}
				<button class="copy-btn" onclick={copyCode} aria-label="Copy code">
					<Icon name={copied ? 'copied' : 'copy'} size={13} />
					<span>{copied ? 'Copied' : 'Copy'}</span>
				</button>
			</div>
		</div>
		<pre><code class="language-{prismLang}">{@html highlightedCode}</code></pre>
	</div>
	{#if caption}
		<figcaption class="code-caption">{caption}</figcaption>
	{/if}
</figure>

<style>
	.code-figure {
		margin: 1rem 0 1.35rem;
		min-width: 0;
		max-width: 100%;
	}

	.code-card {
		border: 1px solid var(--code-border);
		border-radius: var(--radius);
		background: var(--code-bg);
		color: var(--code-text);
		overflow: hidden;
		min-width: 0;
		max-width: 100%;
	}

	.code-caption {
		margin-top: 0.45rem;
		font-size: 0.82rem;
		color: var(--text-faint);
	}

	.code-header {
		display: flex;
		align-items: center;
		justify-content: space-between;
		gap: 0.5rem;
		padding: 0.5rem 0.9rem;
		background: var(--code-header-bg);
		border-bottom: 1px solid var(--code-border);
		font-size: 0.76rem;
		color: #a1a1aa;
	}

	.code-title {
		font-family: var(--font-mono);
		letter-spacing: 0;
		min-width: 0;
		overflow: hidden;
		text-overflow: ellipsis;
		white-space: nowrap;
	}

	.code-actions {
		display: flex;
		align-items: center;
		gap: 0.65rem;
		flex-shrink: 0;
	}

	.code-lang {
		text-transform: uppercase;
		font-size: 0.68rem;
		letter-spacing: 0.06em;
		color: #71717a;
	}

	.copy-btn {
		display: inline-flex;
		align-items: center;
		gap: 0.32rem;
		background: transparent;
		border: 1px solid #3f3f46;
		color: #d4d4d8;
		border-radius: 5px;
		padding: 0.18rem 0.55rem;
		font-size: 0.73rem;
		transition: background 120ms ease, border-color 120ms ease, color 120ms ease;
	}

	.copy-btn:hover {
		background: #27272a;
		border-color: #71717a;
		color: #fafafa;
	}

	pre {
		margin: 0;
		padding: 0.9rem 1.05rem;
		max-width: 100%;
		overflow-x: auto;
		-webkit-overflow-scrolling: touch;
		font-size: 0.8rem;
		line-height: 1.56;
		letter-spacing: 0;
	}

	@media (max-width: 640px) {
		.code-header {
			padding: 0.4rem 0.7rem;
		}
		pre {
			padding: 0.75rem 0.85rem;
			font-size: 0.75rem;
			line-height: 1.52;
		}
	}

	pre code {
		font-size: inherit;
	}

	:global(.token.comment),
	:global(.token.prolog),
	:global(.token.doctype),
	:global(.token.cdata) {
		color: #6b7280;
	}

	:global(.token.keyword),
	:global(.token.tag) {
		color: #c792ea;
	}

	:global(.token.operator) {
		color: #89ddff;
	}

	:global(.token.string),
	:global(.token.char),
	:global(.token.attr-value) {
		color: #c3e88d;
	}

	:global(.token.number),
	:global(.token.boolean),
	:global(.token.constant),
	:global(.token.attr-name) {
		color: #f78c6c;
	}

	:global(.token.builtin),
	:global(.token.function),
	:global(.token.property) {
		color: #82aaff;
	}

	:global(.token.class-name) {
		color: #ffcb6b;
	}

	:global(.token.punctuation) {
		color: #9ca3af;
	}
</style>
