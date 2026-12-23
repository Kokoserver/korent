import { createLlmsIndex } from '#lib/llms.js';

export const prerender = true;

export function GET() {
	return new Response(createLlmsIndex(), {
		headers: { 'content-type': 'text/plain; charset=utf-8' }
	});
}
