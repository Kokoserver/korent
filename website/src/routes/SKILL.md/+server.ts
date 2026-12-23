import { createSkillMarkdown } from '#lib/llms.js';

export const prerender = true;

export function GET() {
	return new Response(createSkillMarkdown(), {
		headers: { 'content-type': 'text/markdown; charset=utf-8' }
	});
}
