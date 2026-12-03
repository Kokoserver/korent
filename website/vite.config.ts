import adapter from '@sveltejs/adapter-static';
import { sveltekit } from '@sveltejs/kit/vite';
import { defineConfig, loadEnv } from 'vite';

export default defineConfig(({ mode }) => {
	const env = loadEnv(mode, '.', '');
	return {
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
