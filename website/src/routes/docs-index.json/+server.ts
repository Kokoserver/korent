import { createDocsJsonIndex } from '#lib/llms.js';

export const prerender = true;

export function GET() {
	return new Response(JSON.stringify(createDocsJsonIndex(), null, 2), {
		headers: { 'content-type': 'application/json; charset=utf-8' }
	});
}
