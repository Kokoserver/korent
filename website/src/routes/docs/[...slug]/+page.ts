import { error } from '@sveltejs/kit';
import { docs, getDocBySlug } from '#lib/docs/index.js';
import { renderDocMarkdown } from '#lib/llms.js';
import type { EntryGenerator, PageLoad } from './$types';

export const entries: EntryGenerator = () => {
	return docs.map((d) => ({ slug: d.slug }));
};

export const load: PageLoad = ({ params }) => {
	const doc = getDocBySlug(params.slug);
	if (!doc) error(404, 'Documentation page not found');

	const idx = docs.findIndex((d) => d.slug === params.slug);
	return {
		doc,
		markdown: renderDocMarkdown(doc),
		prev: idx > 0 ? docs[idx - 1] : null,
		next: idx < docs.length - 1 ? docs[idx + 1] : null
	};
};
