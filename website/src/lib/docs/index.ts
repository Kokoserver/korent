import { gettingStartedDocs } from './getting-started';
import { tutorialDocs } from './tutorial';
import { dataAuthDocs } from './data-auth';
import { batteriesDocs } from './batteries';
import { operationsDocs } from './operations';
import type { DocPage } from './types';

export * from './types';

const repositoryGuides: Record<string, [string, string][]> = {
	quickstart: [['Set up a modular project', 'project-structure.md'], ['Find CLI commands and uninstall instructions', 'cli.md']],
	configuration: [['Find CLI flags and deployment commands', 'cli.md'], ['Configure lifecycle hooks', 'config-and-lifecycle.md']],
	'path-parameters': [['Compose a complete route tree', 'project-structure.md']],
	'query-parameters': [['Test route inputs and error responses', 'testing.md']],
	'request-body': [['Look up validators and XML unwrapping', 'validation.md']],
	'forms-and-files': [['Set up a browser upload', 'storage.md']],
	responses: [['Return XML or JSON from the same handler', 'context-and-responses.md']],
	'cookies-and-headers': [['Set up browser login, refresh, and logout', 'frontend-guide.md']],
	routing: [['Run the modular starter and mount versioned routes', 'project-structure.md']],
	'middleware-and-security': [['Look up supported compression settings', 'middleware-and-security.md'], ['Configure a reverse proxy', 'deployment.md']],
	orm: [['Paginate with a cursor', 'orm.md#crud-projections-relationships--pagination'], ['Bind parameters and manage database connections', 'raw-sql.md']],
	'orm/fields': [['See models in a runnable project', 'project-structure.md']],
	auth: [['Set up sessions and form CSRF', 'sessions.md'], ['Connect auth to a frontend', 'frontend-guide.md']],
	smtp: [['Run email delivery in a worker', 'jobs.md']],
	templates: [['Check the Kora syntax and filter list', 'templates.md']],
	storage: [['Configure local and S3 storage', 'storage.md']],
	caching: [['Choose a cache for sessions across multiple servers', 'sessions.md']],
	jobs: [['Check cron examples and worker behavior', 'jobs.md']],
	realtime: [['Set up LiveKit, issue tokens, and manage recordings', 'calls-guide.md']],
	'http-client': [['Reuse connections and release response allocations', 'http-client.md']],
	frontend: [['Configure proxies, cookies, and server calls', 'frontend-guide.md']],
	utilities: [['Set up JSON logs and metrics', 'utilities.md']],
	observables: [['Queue work that needs retries', 'jobs.md']],
	testing: [['Test database code with SQLite', 'testing.md#test-database-code-with-in-memory-sqlite']],
	deployment: [['Set up systemd, containers, and reverse proxies', 'deployment.md']]
};

export const docs: DocPage[] = [
	...gettingStartedDocs,
	...tutorialDocs,
	...dataAuthDocs,
	...batteriesDocs,
	...operationsDocs
].map((doc) => {
	const guides = repositoryGuides[doc.slug];
	if (!guides) return doc;
	return {
		...doc,
		sections: [
			...doc.sections,
			{
				id: 'related-guides',
				heading: 'Related guides',
				bullets: guides.map(([label, path]) =>
					`[${label}](https://github.com/Kokoserver/korent/blob/main/docs/${path})`
				)
			}
		]
	};
});

export function getDocBySlug(slug: string): DocPage | undefined {
	return docs.find((d) => d.slug === slug);
}
