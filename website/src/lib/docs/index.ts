import { gettingStartedDocs } from './getting-started';
import { tutorialDocs } from './tutorial';
import { dataAuthDocs } from './data-auth';
import { batteriesDocs } from './batteries';
import { operationsDocs } from './operations';
import type { DocPage } from './types';

export * from './types';

export const docs: DocPage[] = [
	...gettingStartedDocs,
	...tutorialDocs,
	...dataAuthDocs,
	...batteriesDocs,
	...operationsDocs
];

export function getDocBySlug(slug: string): DocPage | undefined {
	return docs.find((d) => d.slug === slug);
}
