import adapter from '@sveltejs/adapter-static';
import { sveltekit } from '@sveltejs/kit/vite';
import { defineConfig, loadEnv } from 'vite';
import { readFileSync } from 'node:fs';

function readKorentVersion(): string {
	const manifest = readFileSync(new URL('../build.zig.zon', import.meta.url), 'utf8');
	const match = manifest.match(/^\s*\.version\s*=\s*"([^"]+)"/m);
	if (!match) throw new Error('Unable to read Korent version from build.zig.zon');
	return match[1];
}

export default defineConfig(({ mode }) => {
	const env = loadEnv(mode, '.', '');
	return {
		define: {
			__KORENT_VERSION__: JSON.stringify(readKorentVersion())
		},
		plugins: [
			sveltekit({
				adapter: adapter({
					pages: 'build',
					assets: 'build',
					fallback: undefined,
					precompress: false,
					strict: true
				}),
				alias: {
					$lib: 'src/lib'
				},
				paths: {
					base: (env.BASE_PATH || '') as '' | `/${string}`
				}
			})
		]
	};
});
