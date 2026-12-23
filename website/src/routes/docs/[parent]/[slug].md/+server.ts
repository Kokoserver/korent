import { error } from '@sveltejs/kit';
import { docs, getDocBySlug } from '#lib/docs/index.js';
import { renderDocMarkdown } from '#lib/llms.js';
import type { EntryGenerator, RequestHandler } from './$types';

export const prerender = true;

export const entries: EntryGenerator = () => {
	return docs
		.filter((d) => d.slug.includes('/'))
		.map((d) => {
			const [parent, slug] = d.slug.split('/');
			return { parent, slug };
		});
};

export const GET: RequestHandler = ({ params }) => {
	const doc = getDocBySlug(`${params.parent}/${params.slug}`);
	if (!doc) error(404, 'Documentation page not found');

	return new Response(renderDocMarkdown(doc), {
		headers: { 'content-type': 'text/markdown; charset=utf-8' }
	});
};
