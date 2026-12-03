import { createLlmsIndex } from '$lib/llms';

export const prerender = true;

export function GET() {
	return new Response(createLlmsIndex(), {
		headers: { 'content-type': 'text/plain; charset=utf-8' }
	});
}
