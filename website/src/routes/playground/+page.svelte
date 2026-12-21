<script lang="ts">
	import { onMount } from 'svelte';
	import { resolve } from '$app/paths';
	import Prism from 'prismjs';
	import 'prismjs/components/prism-markup';
	import 'prismjs/components/prism-zig';
	import CodeBlock from '$lib/components/CodeBlock.svelte';
	import Icon from '$lib/components/Icon.svelte';
	import {
		PRESETS,
		evaluateKoraTemplate,
		generateCodegen,
		generateSqlDdlAndQueries,
		nextCronRuns,
		parseKorentProgram,
		simulateHttpRequest,
		type Dialect,
		type OutputTab,
		type PresetKey
	} from '$lib/playground';

	let activePreset = $state<PresetKey>('rest');
	let sourceCode = $state(PRESETS[0].code);
	let activeTab = $state<OutputTab>('http');
	let dialect = $state<Dialect>('postgres');
	let codegenTab = $state<'ts' | 'valibot' | 'openapi'>('ts');

	let reqMethod = $state<'GET' | 'POST'>(PRESETS[0].sampleMethod);
	let reqPath = $state(PRESETS[0].samplePath);
	let reqBody = $state(PRESETS[0].sampleBody);
	let reqRole = $state<'none' | 'user' | 'admin'>(PRESETS[0].sampleRole);
	let reqAcceptEncoding = $state(PRESETS[0].sampleAcceptEncoding);
	let koraContext = $state(PRESETS[3].sampleKoraContext);

	let copiedCode = $state(false);
	let sharedUrl = $state(false);
	let scrollTop = $state(0);
	let scrollLeft = $state(0);

	let currentPreset = $derived(PRESETS.find((p) => p.id === activePreset) ?? PRESETS[0]);
	let program = $derived(parseKorentProgram(sourceCode));
	let sqlOutput = $derived(generateSqlDdlAndQueries(program, dialect));
	let codegenOutput = $derived(generateCodegen(program, reqMethod, reqPath));
	let httpSim = $derived(
		simulateHttpRequest(program, {
			method: reqMethod,
			path: reqPath,
			body: reqBody,
			acceptEncoding: reqAcceptEncoding,
			role: reqRole
		})
	);
	let koraResult = $derived(evaluateKoraTemplate(sourceCode, koraContext));

	let lineCount = $derived(sourceCode.split('\n').length);
	let highlightedEditor = $derived.by(() => {
		const lang = currentPreset.lang === 'kora' ? 'markup' : 'zig';
		const grammar = Prism.languages[lang];
		const safeCode = sourceCode.endsWith('\n') ? `${sourceCode} ` : sourceCode;
		return grammar ? Prism.highlight(safeCode, grammar, lang) : Prism.util.encode(safeCode);
	});

	onMount(() => {
		const hash = window.location.hash;
		if (!hash.startsWith('#')) return;
		const params = new URLSearchParams(hash.slice(1));
		const p = params.get('preset') as PresetKey | null;
		const c = params.get('code');
		if (p && PRESETS.some((x) => x.id === p)) {
			selectPreset(p);
		}
		if (c) {
			try {
				sourceCode = decodeURIComponent(escape(atob(c)));
			} catch {
				// Ignore malformed share hash
			}
		}
	});

	function selectPreset(key: PresetKey) {
		const p = PRESETS.find((x) => x.id === key)!;
		activePreset = p.id;
		sourceCode = p.code;
		activeTab = p.defaultTab;
		reqMethod = p.sampleMethod;
		reqPath = p.samplePath;
		reqBody = p.sampleBody;
		reqRole = p.sampleRole;
		reqAcceptEncoding = p.sampleAcceptEncoding;
		if (p.id === 'kora') {
			koraContext = p.sampleKoraContext;
		}
	}

	function resetPreset() {
		selectPreset(activePreset);
	}

	function handleEditorKeydown(e: KeyboardEvent) {
		if (e.key !== 'Tab') return;
		e.preventDefault();
		const el = e.currentTarget as HTMLTextAreaElement;
		const start = el.selectionStart;
		const end = el.selectionEnd;
		sourceCode = `${sourceCode.slice(0, start)}    ${sourceCode.slice(end)}`;
		requestAnimationFrame(() => {
			el.selectionStart = el.selectionEnd = start + 4;
		});
	}

	function handleEditorScroll(e: Event) {
		const el = e.currentTarget as HTMLTextAreaElement;
		scrollTop = el.scrollTop;
		scrollLeft = el.scrollLeft;
	}

	async function copyEditorCode() {
		await navigator.clipboard.writeText(sourceCode);
		copiedCode = true;
		setTimeout(() => (copiedCode = false), 1500);
	}

	async function shareSnippet() {
		try {
			const encoded = btoa(unescape(encodeURIComponent(sourceCode)));
			const url = `${window.location.origin}${window.location.pathname}#preset=${activePreset}&code=${encodeURIComponent(encoded)}`;
			window.history.replaceState(null, '', url);
			await navigator.clipboard.writeText(url);
			sharedUrl = true;
			setTimeout(() => (sharedUrl = false), 1800);
		} catch {
			// Ignore if clipboard unavailable
		}
	}

	function applyScenario(kind: 'valid' | 'invalid_email' | 'bad_age' | 'guest' | 'user' | 'zstd' | 'gzip' | 'plain') {
		if (kind === 'valid') {
			reqBody = currentPreset.sampleBody;
			reqRole = 'admin';
			reqAcceptEncoding = 'zstd, gzip';
		} else if (kind === 'invalid_email') {
			reqBody = JSON.stringify({ username: 'ad', email: 'not-an-email', slug: 'Bad Slug!', age: 29 }, null, 2);
		} else if (kind === 'bad_age') {
			reqBody = JSON.stringify({ username: 'ada_lovelace', email: 'ada@korent.dev', slug: 'ada-lovelace', age: 8 }, null, 2);
		} else if (kind === 'guest') {
			reqRole = 'none';
		} else if (kind === 'user') {
			reqRole = 'user';
		} else if (kind === 'zstd') {
			reqAcceptEncoding = 'zstd, gzip, deflate';
		} else if (kind === 'gzip') {
			reqAcceptEncoding = 'gzip, deflate';
		} else if (kind === 'plain') {
			reqAcceptEncoding = 'identity';
		}
	}

	function injectXssTest() {
		try {
			const parsed = JSON.parse(koraContext);
			parsed.user = { ...(parsed.user ?? {}), name: '<script>alert("xss")<' + '/script>' };
			koraContext = JSON.stringify(parsed, null, 2);
		} catch {
			// Ignore invalid JSON
		}
	}

	function computeRetryDelays(base: number, max: number, count: number): number[] {
		const delays: number[] = [];
		for (let i = 0; i < Math.min(count, 6); i++) {
			delays.push(Math.min(max, base * Math.pow(2, i)));
		}
		return delays;
	}
</script>

<svelte:head>
	<title>Interactive Playground · Korent</title>
	<meta
		name="description"
		content="Interactive Korent workbench: edit Zig routes, models, Kora templates, and cron schedules with live HTTP validation, multi-DB SQL DDL, TypeScript/Valibot/OpenAPI codegen, and pipeline traces."
	/>
</svelte:head>

<main class="pg-shell">
	<header class="pg-hero">
		<div class="hero-copy">
			<p class="eyebrow">Interactive Workbench</p>
			<h1>Korent Playground</h1>
			<p class="subtitle">
				Edit real Korent Zig structs, models, Kora templates, and cron jobs to inspect live HTTP validation,
				middleware traces, multi-DB SQL DDL, and OpenAPI / TypeScript / Valibot codegen instantly.
			</p>
		</div>

		<div class="preset-bar" role="tablist" aria-label="Playground presets">
			{#each PRESETS as preset}
				<button
					type="button"
					class="preset-btn"
					class:active={activePreset === preset.id}
					onclick={() => selectPreset(preset.id)}
				>
					<Icon name={preset.icon} size={14} />
					<span>{preset.label}</span>
				</button>
			{/each}
		</div>
	</header>

	<section class="workbench">
		<!-- LEFT: Syntax-highlighted IDE Editor -->
		<div class="pane editor-pane">
			<div class="pane-head editor-head">
				<div class="file-meta">
					<Icon name="file-code" size={14} class="file-icon" />
					<span class="file-name">{currentPreset.fileName}</span>
				</div>
				<div class="head-actions">
					<button type="button" class="dark-btn" onclick={resetPreset} title="Reset preset">
						<Icon name="rotate-ccw" size={13} />
						<span>Reset</span>
					</button>
					<button type="button" class="dark-btn" onclick={shareSnippet} title="Copy shareable link">
						<Icon name={sharedUrl ? 'copied' : 'share'} size={13} />
						<span>{sharedUrl ? 'Link Copied' : 'Share'}</span>
					</button>
					<button type="button" class="dark-btn" onclick={copyEditorCode} title="Copy code">
						<Icon name={copiedCode ? 'copied' : 'copy'} size={13} />
						<span>{copiedCode ? 'Copied' : 'Copy'}</span>
					</button>
				</div>
			</div>

			<div class="editor-stage">
				<div class="gutter" aria-hidden="true" style="transform: translateY(-{scrollTop}px)">
					{#each Array(lineCount) as _, i}
						<div class="line-num">{i + 1}</div>
					{/each}
				</div>
				<div class="editor-surface">
					<pre
						class="editor-highlight"
						aria-hidden="true"
						style="transform: translate(-{scrollLeft}px, -{scrollTop}px)"
					><code class="language-{currentPreset.lang === 'kora' ? 'markup' : 'zig'}">{@html highlightedEditor}</code></pre>
					<textarea
						class="editor-textarea"
						bind:value={sourceCode}
						onkeydown={handleEditorKeydown}
						onscroll={handleEditorScroll}
						spellcheck="false"
						autocapitalize="off"
						autocomplete="off"
						aria-label="Korent code editor"
					></textarea>
				</div>
			</div>

			<div class="pane-foot editor-foot">
				<span>{currentPreset.summary}</span>
				<a class="foot-link" href={resolve('/docs/[...slug]', { slug: 'quickstart' })}>
					<span>Run natively with <code>korent new</code></span>
					<Icon name="arrow-right" size={13} />
				</a>
			</div>
		</div>

		<!-- RIGHT: Multi-Tab Live Inspector -->
		<div class="pane output-pane">
			<div class="pane-head tabs-head">
				<div class="tabs" role="tablist">
					<button type="button" class="tab" class:active={activeTab === 'http'} onclick={() => (activeTab = 'http')}>
						<Icon name="globe" size={13} />
						<span>HTTP &amp; Pipeline</span>
					</button>
					<button type="button" class="tab" class:active={activeTab === 'sql'} onclick={() => (activeTab = 'sql')}>
						<Icon name="database" size={13} />
						<span>SQL &amp; ORM</span>
					</button>
					<button type="button" class="tab" class:active={activeTab === 'codegen'} onclick={() => (activeTab = 'codegen')}>
						<Icon name="technical" size={13} />
						<span>Codegen</span>
					</button>
					<button type="button" class="tab" class:active={activeTab === 'kora'} onclick={() => (activeTab = 'kora')}>
						<Icon name="layout" size={13} />
						<span>Kora HTML</span>
					</button>
					<button type="button" class="tab" class:active={activeTab === 'cron'} onclick={() => (activeTab = 'cron')}>
						<Icon name="clock" size={13} />
						<span>Jobs &amp; Cron</span>
					</button>
				</div>
			</div>

			<div class="output-body">
				{#if activeTab === 'http'}
					<div class="scenario-bar">
						<span class="bar-label">Quick tests:</span>
						<button type="button" class="chip" onclick={() => applyScenario('valid')}>Valid</button>
						{#if reqMethod === 'POST'}
							<button type="button" class="chip" onclick={() => applyScenario('invalid_email')}>422 Validation</button>
							<button type="button" class="chip" onclick={() => applyScenario('bad_age')}>Min Value</button>
						{/if}
						{#if program.requiredRole}
							<button type="button" class="chip" onclick={() => applyScenario('guest')}>401 Guest</button>
							<button type="button" class="chip" onclick={() => applyScenario('user')}>403 User</button>
						{/if}
						<button type="button" class="chip" onclick={() => applyScenario('zstd')}>zstd</button>
						<button type="button" class="chip" onclick={() => applyScenario('gzip')}>gzip</button>
						<button type="button" class="chip" onclick={() => applyScenario('plain')}>No Compress</button>
					</div>

					<div class="http-controls">
						<select bind:value={reqMethod} aria-label="HTTP method">
							<option value="POST">POST</option>
							<option value="GET">GET</option>
						</select>
						<input type="text" bind:value={reqPath} aria-label="Request path" />
						<select bind:value={reqRole} aria-label="JWT Role">
							<option value="admin">JWT: admin</option>
							<option value="user">JWT: user</option>
							<option value="none">No Auth</option>
						</select>
					</div>

					<div class="dual-row">
						<label class="field-label">
							<span>Accept-Encoding</span>
							<input type="text" bind:value={reqAcceptEncoding} />
						</label>
					</div>

					{#if reqMethod === 'POST'}
						<label class="field-label">
							<span>JSON Request Body (live validated against <code>{program.structs[0]?.structName ?? 'Body'}</code>)</span>
							<textarea class="json-input" rows="5" bind:value={reqBody} spellcheck="false"></textarea>
						</label>
					{/if}

					<!-- Pipeline trace -->
					<div class="trace-card">
						<div class="trace-head">
							<span class="status-pill" class:ok={httpSim.status < 300} class:err={httpSim.status >= 400}>
								HTTP {httpSim.status}
							</span>
							<span class="metric-text">
								{httpSim.rawBytes} B
								{#if httpSim.encoding}
									<Icon name="arrow-right" size={12} /> <strong>{httpSim.wireBytes} B</strong> ({httpSim.encoding}, -{Math.round((1 - httpSim.wireBytes / httpSim.rawBytes) * 100)}%)
								{/if}
							</span>
							<span class="metric-text">
								Total: <strong>{httpSim.pipeline.reduce((a, b) => a + b.us, 0)} µs</strong>
							</span>
						</div>

						<div class="pipeline-list">
							{#each httpSim.pipeline as step}
								<div class="pipe-row {step.status}">
									<span class="pipe-icon">
										<Icon name={step.status === 'pass' ? 'check' : step.status === 'fail' ? 'x-circle' : 'info'} size={13} />
									</span>
									<span class="pipe-stage">{step.stage}</span>
									<span class="pipe-detail">{step.detail}</span>
									<span class="pipe-us">{step.us} µs</span>
								</div>
							{/each}
						</div>

						<div class="hdr-strip">
							{#each Object.entries(httpSim.headers) as [k, v]}
								<span class="hdr-chip"><code>{k}: {v}</code></span>
							{/each}
						</div>
					</div>

					<CodeBlock code={httpSim.body} lang="json" title="Response Body" />
				{:else if activeTab === 'sql'}
					<div class="dialect-row">
						<span class="bar-label">Target database dialect:</span>
						{#each (['postgres', 'sqlite', 'mysql'] as const) as d}
							<button
								type="button"
								class="chip"
								class:active={dialect === d}
								onclick={() => (dialect = d)}
							>
								{d === 'postgres' ? 'PostgreSQL ($1)' : d === 'sqlite' ? 'SQLite3 (?)' : 'MySQL (?)'}
							</button>
						{/each}
					</div>
					<CodeBlock code={sqlOutput.ddl} lang="sql" title="Comptime Auto-Migration DDL ({dialect})" />
					<CodeBlock code={sqlOutput.queries} lang="sql" title="Generated Model(T) Queries" />
				{:else if activeTab === 'codegen'}
					<div class="dialect-row">
						<button type="button" class="chip" class:active={codegenTab === 'ts'} onclick={() => (codegenTab = 'ts')}>
							TypeScript Client (gen:ts)
						</button>
						<button type="button" class="chip" class:active={codegenTab === 'valibot'} onclick={() => (codegenTab = 'valibot')}>
							Valibot v1 (gen:valibot)
						</button>
						<button type="button" class="chip" class:active={codegenTab === 'openapi'} onclick={() => (codegenTab = 'openapi')}>
							OpenAPI 3.1 (/openapi.json)
						</button>
					</div>

					{#if codegenTab === 'ts'}
						<CodeBlock code={codegenOutput.tsClient} lang="ts" title="src/lib/api.ts" />
					{:else if codegenTab === 'valibot'}
						<CodeBlock code={codegenOutput.valibot} lang="ts" title="src/lib/schemas.ts" />
					{:else}
						<CodeBlock code={codegenOutput.openapiJson} lang="json" title="/openapi.json" />
					{/if}
				{:else if activeTab === 'kora'}
					<div class="dialect-row">
						<span class="bar-label">Kora Engine:</span>
						<button type="button" class="chip" onclick={injectXssTest}>Test XSS Auto-Escaping</button>
						<button
							type="button"
							class="chip"
							onclick={() => (koraContext = PRESETS[3].sampleKoraContext)}
						>
							Reset Context
						</button>
					</div>

					<label class="field-label">
						<span>Template Context JSON (edit to re-render live)</span>
						<textarea class="json-input" rows="5" bind:value={koraContext} spellcheck="false"></textarea>
					</label>

					{#if koraResult.error}
						<div class="error-banner">{koraResult.error}</div>
					{:else}
						<div class="preview-shell">
							<div class="preview-label">Live Rendered Output</div>
							<div class="kora-preview">
								{@html koraResult.html}
							</div>
						</div>
						<CodeBlock code={koraResult.html} lang="html" title="Compiled HTML" />
					{/if}
				{:else}
					{#if program.workers.length === 0 && program.schedules.length === 0}
						<div class="empty-card">
							<p>No <code>Worker(...)</code> or <code>Schedule(...)</code> definitions found in the editor.</p>
							<button type="button" class="chip active" onclick={() => selectPreset('jobs')}>
								Load Jobs &amp; Cron Preset
							</button>
						</div>
					{:else}
						{#if program.workers.length > 0}
							<h3 class="section-label">Background Workers &amp; Exponential Backoff</h3>
							<div class="cards-stack">
								{#each program.workers as w}
									<div class="job-card">
										<div class="job-top">
											<strong>Queue: <code>{w.queue}</code></strong>
											<span class="job-fn">handler: <code>{w.handler}</code></span>
										</div>
										<div class="backoff-track">
											{#each computeRetryDelays(w.baseDelay, w.maxDelay, w.maxRetries) as delay, idx}
												<span class="backoff-pill">Retry {idx + 1}: {delay}s</span>
											{/each}
											<span class="backoff-pill dlq">DLQ: {w.queue}:dead</span>
										</div>
									</div>
								{/each}
							</div>
						{/if}

						{#if program.schedules.length > 0}
							<h3 class="section-label">5-Field UTC Cron Schedules (Next 5 Runs)</h3>
							<div class="cards-stack">
								{#each program.schedules as s}
									<div class="job-card">
										<div class="job-top">
											<strong>{s.name}</strong>
											<code>{s.cron}</code>
										</div>
										<ul class="cron-list">
											{#each nextCronRuns(s.cron, 5) as run}
												<li><code>{run}</code></li>
											{/each}
										</ul>
									</div>
								{/each}
							</div>
						{/if}
					{/if}
				{/if}
			</div>
		</div>
	</section>
</main>

<style>
	.pg-shell {
		max-width: 1380px;
		margin: 0 auto;
		padding: 1.75rem 1.25rem 4rem;
	}

	.pg-hero {
		display: flex;
		flex-wrap: wrap;
		align-items: flex-end;
		justify-content: space-between;
		gap: 1.25rem;
		margin-bottom: 1.35rem;
	}

	.eyebrow {
		font-size: 0.74rem;
		font-weight: 600;
		text-transform: uppercase;
		letter-spacing: 0.08em;
		color: var(--accent-text);
		margin: 0 0 0.3rem;
	}

	h1 {
		margin: 0 0 0.35rem;
		font-size: clamp(1.55rem, 2.8vw, 2.15rem);
		letter-spacing: -0.025em;
	}

	.subtitle {
		margin: 0;
		max-width: 640px;
		color: var(--text-muted);
		font-size: 0.93rem;
		line-height: 1.55;
	}

	.preset-bar {
		display: flex;
		flex-wrap: wrap;
		gap: 0.45rem;
	}

	.preset-btn {
		display: inline-flex;
		align-items: center;
		gap: 0.45rem;
		padding: 0.42rem 0.78rem;
		border-radius: 8px;
		border: 1px solid var(--border);
		background: var(--bg-subtle);
		color: var(--text-muted);
		font-size: 0.82rem;
		font-weight: 500;
		transition: border-color 120ms ease, background 120ms ease, color 120ms ease;
	}

	.preset-btn.active,
	.preset-btn:hover {
		border-color: var(--accent);
		color: var(--text);
		background: var(--accent-soft);
	}

	.workbench {
		display: grid;
		grid-template-columns: minmax(0, 1.02fr) minmax(0, 0.98fr);
		gap: 1.15rem;
		align-items: stretch;
	}

	.pane {
		display: flex;
		flex-direction: column;
		border: 1px solid var(--border);
		border-radius: 10px;
		background: var(--bg-subtle);
		overflow: hidden;
		min-height: 600px;
	}

	.editor-pane {
		background: var(--code-bg);
		border-color: var(--code-border);
	}

	.pane-head {
		display: flex;
		align-items: center;
		justify-content: space-between;
		gap: 0.75rem;
		padding: 0.58rem 0.9rem;
		border-bottom: 1px solid var(--border);
		background: var(--bg);
	}

	.editor-head {
		background: var(--code-header-bg);
		border-bottom-color: var(--code-border);
	}

	.file-meta {
		display: flex;
		align-items: center;
		gap: 0.45rem;
		min-width: 0;
		color: #a1a1aa;
	}

	.file-name {
		font-family: var(--font-mono);
		font-size: 0.78rem;
		color: #a1a1aa;
		overflow: hidden;
		text-overflow: ellipsis;
		white-space: nowrap;
	}

	.head-actions {
		display: flex;
		align-items: center;
		gap: 0.4rem;
		flex-shrink: 0;
	}

	.dark-btn {
		display: inline-flex;
		align-items: center;
		gap: 0.32rem;
		padding: 0.22rem 0.55rem;
		border-radius: 5px;
		border: 1px solid #3f3f46;
		background: transparent;
		color: #d4d4d8;
		font-size: 0.74rem;
	}

	.dark-btn:hover {
		background: #27272a;
		border-color: #71717a;
		color: #fff;
	}

	/* Syntax-highlighted IDE editor */
	.editor-stage {
		position: relative;
		flex: 1;
		display: flex;
		min-height: 460px;
		overflow: hidden;
		background: var(--code-bg);
		font-family: var(--font-mono);
		font-size: 0.81rem;
		line-height: 1.62;
	}

	.gutter {
		width: 44px;
		flex-shrink: 0;
		padding: 0.9rem 0.55rem 0.9rem 0;
		text-align: right;
		color: #52525b;
		user-select: none;
		border-right: 1px solid #202026;
		background: #101014;
	}

	.line-num {
		height: 1.62em;
	}

	.editor-surface {
		position: relative;
		flex: 1;
		overflow: hidden;
	}

	.editor-highlight,
	.editor-textarea {
		position: absolute;
		inset: 0;
		margin: 0;
		padding: 0.9rem 1rem;
		font-family: inherit;
		font-size: inherit;
		line-height: inherit;
		letter-spacing: 0;
		tab-size: 4;
		white-space: pre;
		border: 0;
		box-sizing: border-box;
	}

	.editor-highlight {
		pointer-events: none;
		color: var(--code-text);
		overflow: visible;
	}

	.editor-highlight code {
		font-family: inherit;
		font-size: inherit;
		line-height: inherit;
	}

	.editor-textarea {
		width: 100%;
		height: 100%;
		resize: none;
		background: transparent;
		color: transparent;
		caret-color: #fbbf24;
		outline: none;
		overflow: auto;
	}

	.pane-foot {
		display: flex;
		flex-wrap: wrap;
		justify-content: space-between;
		gap: 0.5rem;
		padding: 0.6rem 0.9rem;
		border-top: 1px solid var(--border);
		font-size: 0.78rem;
		color: var(--text-muted);
		background: var(--bg);
	}

	.editor-foot {
		background: var(--code-header-bg);
		border-top-color: var(--code-border);
		color: #a1a1aa;
	}

	.editor-foot .foot-link {
		display: inline-flex;
		align-items: center;
		gap: 0.35rem;
		color: #fbbf24;
		font-weight: 500;
	}

	.editor-foot code {
		background: #27272a;
		border-color: #3f3f46;
		color: #f4f4f5;
	}

	.tabs {
		display: flex;
		flex-wrap: wrap;
		gap: 0.3rem;
	}

	.tab {
		display: inline-flex;
		align-items: center;
		gap: 0.36rem;
		padding: 0.34rem 0.68rem;
		border-radius: 6px;
		border: 1px solid transparent;
		background: transparent;
		color: var(--text-muted);
		font-size: 0.8rem;
		font-weight: 500;
	}

	.tab:hover {
		color: var(--text);
		background: var(--bg-muted);
	}

	.tab.active {
		background: var(--accent-soft);
		color: var(--accent-text);
		border-color: var(--accent);
	}

	.output-body {
		padding: 0.95rem;
		display: flex;
		flex-direction: column;
		gap: 0.75rem;
		overflow: auto;
		max-height: 760px;
	}

	.scenario-bar,
	.dialect-row {
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		gap: 0.4rem;
	}

	.bar-label {
		font-size: 0.76rem;
		font-weight: 600;
		color: var(--text-faint);
		margin-right: 0.15rem;
	}

	.chip {
		padding: 0.24rem 0.58rem;
		border-radius: 999px;
		border: 1px solid var(--border);
		background: var(--bg);
		color: var(--text-muted);
		font-size: 0.74rem;
		font-weight: 500;
	}

	.chip.active,
	.chip:hover {
		border-color: var(--accent);
		color: var(--accent-text);
		background: var(--accent-soft);
	}

	.http-controls {
		display: flex;
		gap: 0.45rem;
	}

	.http-controls select,
	.http-controls input,
	.field-label input,
	.json-input {
		border: 1px solid var(--border);
		border-radius: 6px;
		background: var(--bg);
		color: var(--text);
		padding: 0.42rem 0.62rem;
		font-family: var(--font-mono);
		font-size: 0.79rem;
	}

	.http-controls input {
		flex: 1;
		min-width: 0;
	}

	.field-label {
		display: flex;
		flex-direction: column;
		gap: 0.28rem;
		font-size: 0.76rem;
		color: var(--text-muted);
	}

	.trace-card {
		border: 1px solid var(--border);
		border-radius: 8px;
		background: var(--bg);
		padding: 0.75rem;
		display: flex;
		flex-direction: column;
		gap: 0.6rem;
	}

	.trace-head {
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		justify-content: space-between;
		gap: 0.5rem;
	}

	.status-pill {
		font-family: var(--font-mono);
		font-size: 0.74rem;
		font-weight: 700;
		padding: 0.14rem 0.55rem;
		border-radius: 999px;
	}
	.status-pill.ok {
		background: rgba(34, 197, 94, 0.16);
		color: #16a34a;
	}
	.status-pill.err {
		background: rgba(239, 68, 68, 0.16);
		color: #dc2626;
	}

	.metric-text {
		font-size: 0.76rem;
		color: var(--text-muted);
		font-family: var(--font-mono);
	}

	.pipeline-list {
		display: flex;
		flex-direction: column;
		gap: 0.28rem;
	}

	.pipe-row {
		display: grid;
		grid-template-columns: 16px minmax(140px, 0.9fr) minmax(0, 1.3fr) auto;
		align-items: center;
		gap: 0.5rem;
		font-size: 0.76rem;
		padding: 0.3rem 0.48rem;
		border-radius: 5px;
		background: var(--bg-subtle);
	}

	.pipe-icon {
		display: inline-flex;
		align-items: center;
		justify-content: center;
	}
	.pipe-row.pass .pipe-icon { color: #22c55e; }
	.pipe-row.fail .pipe-icon { color: #ef4444; }
	.pipe-row.info .pipe-icon { color: #f59e0b; }

	.pipe-stage {
		font-weight: 600;
		color: var(--text);
	}

	.pipe-detail {
		color: var(--text-muted);
		overflow: hidden;
		text-overflow: ellipsis;
		white-space: nowrap;
	}

	.pipe-us {
		font-family: var(--font-mono);
		font-size: 0.7rem;
		color: var(--text-faint);
	}

	.hdr-strip {
		display: flex;
		flex-wrap: wrap;
		gap: 0.35rem;
	}

	.hdr-chip {
		font-size: 0.7rem;
		padding: 0.1rem 0.42rem;
		border-radius: 4px;
		border: 1px solid var(--border);
		background: var(--bg-subtle);
		color: var(--text-muted);
	}

	.preview-shell {
		border: 1px solid var(--border);
		border-radius: 8px;
		background: var(--bg);
		overflow: hidden;
	}

	.preview-label {
		font-size: 0.72rem;
		font-weight: 600;
		text-transform: uppercase;
		letter-spacing: 0.06em;
		padding: 0.4rem 0.75rem;
		border-bottom: 1px solid var(--border);
		color: var(--text-faint);
		background: var(--bg-subtle);
	}

	.kora-preview {
		padding: 1rem;
		font-size: 0.9rem;
	}

	.kora-preview :global(.kora-card) {
		display: flex;
		flex-direction: column;
		gap: 0.75rem;
	}

	.kora-preview :global(.kora-head) {
		display: flex;
		align-items: center;
		justify-content: space-between;
		gap: 0.5rem;
	}

	.kora-preview :global(.kora-head h2) {
		margin: 0;
		font-size: 1.1rem;
	}

	.kora-preview :global(.kora-pill) {
		font-family: var(--font-mono);
		font-size: 0.7rem;
		font-weight: 700;
		padding: 0.14rem 0.5rem;
		border-radius: 999px;
		background: var(--accent-soft);
		color: var(--accent-text);
	}

	.kora-preview :global(.kora-list) {
		margin: 0;
		padding: 0;
		list-style: none;
		display: flex;
		flex-direction: column;
		gap: 0.4rem;
	}

	.kora-preview :global(.kora-list li) {
		display: flex;
		justify-content: space-between;
		padding: 0.45rem 0.65rem;
		border-radius: 6px;
		border: 1px solid var(--border);
		background: var(--bg-subtle);
		font-size: 0.84rem;
	}

	.kora-preview :global(.kora-form button) {
		padding: 0.42rem 0.85rem;
		border-radius: 6px;
		border: 0;
		background: var(--accent);
		color: #111;
		font-weight: 600;
		font-size: 0.82rem;
	}

	.error-banner {
		padding: 0.7rem 0.85rem;
		border-radius: 7px;
		border: 1px solid rgba(239, 68, 68, 0.4);
		background: rgba(239, 68, 68, 0.1);
		color: #ef4444;
		font-size: 0.82rem;
	}

	.section-label {
		margin: 0.2rem 0 0;
		font-size: 0.82rem;
		font-weight: 600;
		color: var(--text-muted);
	}

	.cards-stack {
		display: flex;
		flex-direction: column;
		gap: 0.65rem;
	}

	.job-card,
	.empty-card {
		border: 1px solid var(--border);
		border-radius: 8px;
		background: var(--bg);
		padding: 0.8rem 0.9rem;
		display: flex;
		flex-direction: column;
		gap: 0.55rem;
	}

	.job-top {
		display: flex;
		align-items: center;
		justify-content: space-between;
		gap: 0.5rem;
		font-size: 0.84rem;
	}

	.job-fn {
		font-size: 0.76rem;
		color: var(--text-muted);
	}

	.backoff-track {
		display: flex;
		flex-wrap: wrap;
		gap: 0.35rem;
	}

	.backoff-pill {
		font-family: var(--font-mono);
		font-size: 0.72rem;
		padding: 0.16rem 0.48rem;
		border-radius: 5px;
		border: 1px solid var(--border);
		background: var(--bg-subtle);
		color: var(--text-muted);
	}

	.backoff-pill.dlq {
		border-color: rgba(239, 68, 68, 0.35);
		background: rgba(239, 68, 68, 0.08);
		color: #dc2626;
	}

	.cron-list {
		margin: 0;
		padding-left: 1.15rem;
		display: flex;
		flex-direction: column;
		gap: 0.2rem;
		font-size: 0.78rem;
		color: var(--text-muted);
	}

	@media (max-width: 1024px) {
		.workbench {
			grid-template-columns: 1fr;
		}
		.pane {
			min-height: 460px;
		}
		.output-body {
			max-height: none;
		}
	}

	@media (max-width: 640px) {
		.pipe-row {
			grid-template-columns: 16px 1fr auto;
		}
		.pipe-detail {
			display: none;
		}
		.http-controls {
			flex-wrap: wrap;
		}
	}
</style>
