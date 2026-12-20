# Fabula

A 3D game engine in Zig with a Janet scripting layer and WASM as a
first-class target.

## Read first

Read these docs before doing anything. They are the project memory.

1. `docs/architecture.md` — stack, principles, platform policy
2. `docs/protocol.md` — the Janet-facing API contract (human-maintained;
   do not extend it without explicit sign-off)
3. `docs/scripting.md` — conventions for Janet game scripts
4. `docs/roadmap.md` — current phase and acceptance gates
5. `docs/journal.md` — decision log; latest entries are current truth

## Session rules

- Do one milestone from `docs/roadmap.md` per session. Not more.
- A session is done when: `zig build test` passes, the native build runs,
  the wasm build compiles, and `docs/journal.md` has an entry appended.
- Do not bump vendored dependency versions, add dependencies, or change
  renderer/physics/scripting choices unless the task explicitly says so.
- Keep third-party code vendored and pinned under `vendor/`.
- Do not add API surface outside `docs/protocol.md` namespaces.
- Do not create summary or status report files. `docs/journal.md` is the
  only progress record.
- Do not add a README Credits entry for every asset generated for Fabula.
  Third-party assets still need attribution; generated assets are covered
  by the single CC0 line in the Fabula Credits section of `README.md`.

## Scripts layout

- Keep downstream contract paths at the `scripts/` root:
  `scripts/lib/` (fbl stubs preloaded at `/scripts/lib`),
  `scripts/wasm-build`, and `scripts/install-tools`. Template and game
  `build.zig` files resolve them through `fabula.path(...)`.
- Keep repo-only tools in purpose folders: `scripts/web/` (web build,
  example catalog, guard, hot reload, injected JS in `scripts/web/js/`)
  and `scripts/site/` (Pages build, example index, Stabilis install).
  `scripts/check` stays at the root as the repo gate.
- Put new scripts in the matching folder, not at the `scripts/` root.

## Documentation style

- Write docs, docstrings, comments, and messages in simple
  international English for international engineers. Use short direct
  sentences and common words. Explain uncommon terms and keep the
  technical meaning exact.
- Keep documentation minimal and human-based. Explain purpose, key
  decisions, and gotchas, not implementation narration or change logs.
- Keep inline comments sparse: only non-obvious why. Put lasting
  explanations in `docs/`, not inline.
