---
version: 1
slug: "website-src-routes-releases-page-svelte"
primary_target: "website/src/routes/releases/+page.svelte"
related_targets: ["website/src/routes/contributing/+page.svelte"]
---

## Scope
Read-mode release history and contribution pages inside the existing Korent docs site.

## Direction contract
THESIS: The release page makes the current version and its changes easy to verify; the contribution page connects the project's origin to a concrete next step.
OWN-WORLD: Inherit the existing Korent docs navigation, amber accent, restrained surfaces, typography, and readable column. Do not invent a separate visual identity.
STORY: Readers see the current release before its history. Contributors hear the creator's Python-to-Zig performance motivation, then find verified setup and contribution steps.
FIRST VIEWPORT: Releases opens with the current version, release date, concise notes, and GitHub release link, followed by chronological entries. Contributing opens with the creator's supplied story, then presents the first practical steps and links to CONTRIBUTING.md and GitHub issues.
FORM: Pinned by the user: "Latest release first, then chronological history with GitHub release links"; "Short Python-to-Zig origin story, then practical first steps and links to CONTRIBUTING.md/issues." seed: none (pinned).
FINISH: unreviewed and undocumented is unfinished; this build ends with the finish review, the verdict, DESIGN.md, and every shipping raster carrying its provenance
