import { createLlmsFullText } from '#lib/llms.js';

export const prerender = true;

export function GET() {
	return new Response(createLlmsFullText(), {
		headers: { 'content-type': 'text/plain; charset=utf-8' }
	});
}
