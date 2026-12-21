export type NavGroup =
	| 'Getting Started'
	| 'User Guide'
	| 'Data & Authentication'
	| 'Batteries Included'
	| 'Operations';

export const navGroups: NavGroup[] = [
	'Getting Started',
	'User Guide',
	'Data & Authentication',
	'Batteries Included',
	'Operations'
];

export interface CodeExample {
	lang: string;
	title?: string;
	code: string;
	caption?: string;
}

export type CalloutKind = 'info' | 'tip' | 'warning' | 'technical' | 'check';

export interface DocCallout {
	kind: CalloutKind;
	title?: string;
	body: string;
}

export interface DocStep {
	title: string;
	detail: string;
}

export interface DocTable {
	headers: string[];
	rows: string[][];
}

export interface DocDetails {
	summary: string;
	body: string;
	code?: CodeExample;
}

export interface DocSection {
	id: string;
	heading: string;
	paragraphs?: string[];
	steps?: DocStep[];
	bullets?: string[];
	table?: DocTable;
	code?: CodeExample[];
	callouts?: DocCallout[];
	details?: DocDetails[];
	/** Legacy single note support */
	note?: string;
}

export interface DocPage {
	slug: string;
	title: string;
	group: NavGroup;
	/** Optional parent doc slug for nested subdirectory pages (e.g. `'orm'` for `'orm/fields'`). */
	parentSlug?: string;
	description: string;
	sections: DocSection[];
}
