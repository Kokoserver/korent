import { docs } from '$lib/docs';

const siteUrl = 'https://kokoserver.github.io/korent';
const repositoryUrl = 'https://github.com/Kokoserver/korent';

export function createLlmsIndex(): string {
	const links = docs.map(
		(doc) => `- [${doc.title}](${siteUrl}/docs/${doc.slug}): ${doc.description}`
	);

	return [
		'# Korent',
		'',
		'> Batteries-included, compile-time-typed web framework for Zig 0.16.0.',
		'',
		'Use these guides to learn Korent APIs, security defaults, database patterns, and deployment.',
		'',
		'## Documentation',
		'',
		...links,
		'',
		'## Complete documentation',
		'',
		`- [Full documentation bundle](${siteUrl}/llms-full.txt): all guides with their code examples.`,
		'',
		'## Project',
		'',
		`- [GitHub repository](${repositoryUrl})`,
		`- [README](${repositoryUrl}/blob/main/README.md)`,
		''
	].join('\n');
}

function codeFence(code: string): string {
	const longestRun = Math.max(0, ...(code.match(/`+/g) ?? []).map((run) => run.length));
	return '`'.repeat(Math.max(3, longestRun + 1));
}

export function createLlmsFullText(): string {
	const output = [
		'# Korent — Full Documentation',
		'',
		'> Batteries-included, compile-time-typed web framework for Zig 0.16.0.',
		`> Source: ${repositoryUrl}`,
		''
	];

	for (const doc of docs) {
		output.push(`# ${doc.title}`, '', `Category: ${doc.group}`, '', doc.description, '');

		for (const section of doc.sections) {
			output.push(`## ${section.heading}`, '');

			for (const paragraph of section.paragraphs ?? []) {
				output.push(paragraph, '');
			}

			for (const bullet of section.bullets ?? []) {
				output.push(`- ${bullet}`);
			}
			if (section.bullets?.length) output.push('');

			for (const example of section.code ?? []) {
				if (example.title) output.push(`### ${example.title}`, '');
				const fence = codeFence(example.code);
				output.push(`${fence}${example.lang}`, example.code, fence, '');
			}

			if (section.note) output.push(`> Note: ${section.note}`, '');
		}
	}

	return `${output.join('\n').trimEnd()}\n`;
}
