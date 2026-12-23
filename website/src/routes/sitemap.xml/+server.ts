import { createSitemapXml } from '#lib/llms.js';

export const prerender = true;

export function GET() {
	return new Response(createSitemapXml(), {
		headers: { 'content-type': 'application/xml; charset=utf-8' }
	});
}
