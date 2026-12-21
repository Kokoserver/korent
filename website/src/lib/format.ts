import { resolve } from '$app/paths';

function escapeHtml(input: string): string {
	return input
		.replace(/&/g, '&amp;')
		.replace(/</g, '&lt;')
		.replace(/>/g, '&gt;')
		.replace(/"/g, '&quot;')
		.replace(/'/g, '&#39;');
}

/**
 * Safely formats inline documentation prose:
 * - `` `inline code` `` -> `<code>...</code>`
 * - `**bold text**` -> `<strong>...</strong>`
 * - `[label](/docs/slug)` -> internal resolved link
 * - `[label](https://...)` -> external link
 */
export function formatInline(text: string): string {
	// Extract inline code spans first so markdown inside backticks is never transformed.
	const codeTokens: string[] = [];
	let work = text.replace(/`([^`]+)`/g, (_match, inner: string) => {
		const idx = codeTokens.push(`<code>${escapeHtml(inner)}</code>`) - 1;
		return `\u0000CODE${idx}\u0000`;
	});

	work = escapeHtml(work);

	// Links: [label](target)
	work = work.replace(/\[([^\]]+)\]\(([^)]+)\)/g, (_match, label: string, rawHref: string) => {
		const href = rawHref.trim();
		if (href.startsWith('/docs/')) {
			const [pathPart, hashPart] = href.split('#');
			const slug = pathPart.slice('/docs/'.length);
			const resolved = resolve('/docs/[...slug]', { slug });
			const finalHref = hashPart ? `${resolved}#${hashPart}` : resolved;
			return `<a class="inline-link" href="${finalHref}">${label}</a>`;
		}
		if (href.startsWith('https://') || href.startsWith('http://')) {
			return `<a class="inline-link" href="${href}" target="_blank" rel="noreferrer">${label}</a>`;
		}
		if (href.startsWith('#')) {
			return `<a class="inline-link" href="${href}">${label}</a>`;
		}
		return label;
	});

	// Bold: **text**
	work = work.replace(/\*\*([^*]+)\*\*/g, '<strong>$1</strong>');

	// Restore inline code spans
	work = work.replace(/\u0000CODE(\d+)\u0000/g, (_match, idxStr: string) => {
		return codeTokens[Number(idxStr)] ?? '';
	});

	return work;
}

/**
 * Strips inline markdown delimiters (backticks, bold markers, link URLs)
 * for plain-text surfaces such as the right-hand TOC, search previews, and titles.
 */
export function stripInlineMarkdown(text: string): string {
	return text
		.replace(/`([^`]+)`/g, '$1')
		.replace(/\*\*([^*]+)\*\*/g, '$1')
		.replace(/\[([^\]]+)\]\(([^)]+)\)/g, '$1');
}
