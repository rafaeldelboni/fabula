---
title: Architecture guide
slug: architecture
---

# Fabula architecture

Fabula is a 3D game engine written in Zig. Game code runs in Janet, so
developers can edit scripts and evaluate code against a running game.
See the [scripting guide](scripting.md) for that workflow.

## Stack

| Layer | Choice | Notes |
|---|---|---|
| Language | Zig 0.17.1 | system toolchain on `PATH`; no vendored compiler |
| Renderer | raylib 6.2 | OpenGL 3.3 native, WebGL2 via Emscripten 7 |
| Physics | Jolt 5.3.1 via vendored `zjolt` (zig-gamedev/zphysics + JoltPhysicsC) | single-threaded config; SharedArrayBuffer policy deferred |
| Pathfinding | Recast/Detour via vendored `zrecast` v0.1.1 | upstream is stable, low drift risk |
| Scripting | Janet (vendored single-file build) | Native development builds include a network REPL |

## Principles

1. **Vendored, pinned, owned.** All third-party C/C++/Zig code is vendored
   and committed. Dependency upgrades never ride along with features;
   each upgrade is its own session gated by tests.
2. **WASM is a first-class target, not optional.** Every session ends with
   native build, wasm build, and tests passing. WASM is not retrofitted.
3. **The repository is the memory.** Decisions live in `docs/`, not in
   agent context. Sessions are short and start from these docs.
4. **One protocol.** All observable engine state is reachable from Janet
   through the cfuns in `docs/protocol.md`. There is no second access path.
   Level/asset tooling walks the same protocol the game scripts do.
5. **Levels are glTF/GLB scenes with custom properties.** Fabula is a
   consumer, not an authoring tool: levels are authored in Blender (or
   any glTF exporter carrying node extras) and imported as GLB; custom
   properties cross as glTF node extras and map to entities. No
   tool-specific scene-data JSON is parsed. An in-house editor is a
   possible later phase, not a roadmap deliverable.
6. **No filesystem assumptions.** Assets load through an asset-manager
   abstraction from day one so the wasm virtual-FS build stays trivial.
   Save data goes through `fbl.storage`: native files under the save
   directory, browser storage on the web.

## Renderer

Fabula uses **raylib 6.2** with the OpenGL 3.3 backend on Linux (GLFW/X11)
and macOS (GLFW/Cocoa), and links it with **Emscripten** for WebGL2 in the
browser. Janet game code uses the Fabula rendering API, which keeps
raylib calls inside the engine. The [triangle example](../examples/triangle/)
verifies the renderer on native and web targets.

## Asset pipeline

Static assets come from glTF files, image files, fonts, shaders, audio,
and script-generated data. The render asset handles cover meshes
(glTF, generated, baked, and runtime buffers), images (RGBA8 in CPU
memory), textures (including render textures), fonts, and shaders. The
engine owns handles and validity checks; the host adapter owns raylib
objects through hooks, so the engine test suite stays raylib-free.

Runtime meshes keep dynamic vertex buffers. Same-size updates copy into
the CPU buffers and upload through `UpdateMeshBuffer`; topology changes
rebuild the model under the same handle. Procedural images use raylib's
generator and raw pixel data; scripts can edit pixels and refresh the
texture.

`fbl.assets` queues named loads from a manifest or lazy requests. The
engine steps one job per frame, so loads do not block startup and
scripts poll progress. On web the files still travel inside the bundle
(preloaded by Emscripten); the manifest defers initialization and upload.
The loader stores paths on the engine side and unloads handles on
release or clear.

## Platforms

- Web: the primary, everywhere target. wasm32 (zig objects + emsdk
  link, `scripts/wasm-build` for games). Single-threaded Jolt. Assets
  bundled via Emscripten file system. COOP/COEP only if
  SharedArrayBuffer/threads ever adopted. Web renderer is WebGL2
  (Emscripten), no WebGPU dependency.
- Native (dev loop): builds and runs on Linux and macOS. macOS uses
  the Apple SDK from Xcode or the Command Line Tools. Both native targets
  support script hot reload and the localhost netrepl. Windows remains
  a possible later target.
- The shared host in `src/host.zig` runs the browser loop with
  `requestAnimationFrame`. The [example builder](../scripts/web/compile-examples)
  and [game builder](../scripts/wasm-build) both run `scripts/web/guard`
  to check bundle size, expected physics and navigation libraries, and
  Asyncify settings. The example builder launches all selected bundles
  in parallel and accepts example names to rebuild only those bundles
  (`scripts/web/compile-examples ui-demo`). Example bundles share one
  host object per feature profile (cached by source mtime) and add a
  tiny entry object; native examples build one `fabula-examples`
  launcher, and the `run-<example>` steps pass the example name. Host
  and engine compile once instead of once per example. Every wasm link
  gets a shared 1 MB stack from `scripts/web/build` (`WEBB_STACK_SIZE`
  overrides it; `scripts/wasm-build` exposes `--stack-size`), so new
  bundles do not need their own stack flag.

### Wasm stack overflows

The wasm stack is fixed at link time. A stack overflow from a deep call
or large frame usually appears as `RuntimeError: index out of bounds`,
`memory access out of bounds`, or `unreachable`, often at startup while
the native build works. A later callback may also fail after the first
trap corrupts the stack pointer. Raise the stack with `WEBB_STACK_SIZE`
for engine builds, `scripts/wasm-build --stack-size=<bytes>` for game
bundles, or `zig build wasm -Dwasm-stack-size=<bytes>` in the template.

## Distribution

Fabula ships as a Zig library and provides a starter template for games.
See the [template guide](../template/README.md) for build commands.

- **Engine lib**: the repo is the `build.zig.zon` dependency. Its build
  publishes the engine and host modules under fixed names
  (`b.addModule("engine")` / `b.addModule("host")`), so a game's
  `build.zig` reaches them with
  `b.dependency("fabula", ...).module("host")` and links the vendored
  deps (janet, jolt, recast, raylib) through the module graph. The fbl
  editor stubs travel with the lib (`scripts/lib/`). The template pins
  a Git revision and uses its stub directory in native builds. The
  wasm bundle preloads the stubs at `/scripts/lib`.
  Feature switches (`phys`, `nav`, `netrepl`) bind inside the
  dependency's build. The netrepl release switch (`-Dnetrepl=false`)
  forwards through it.
- **Game boilerplate**: `template/` in the engine repo, the thin main
  (one `host.run` + the `__main_argc_argv` wasm shim) and
  `scripts/main.janet` with a starter scene. The repo tree carries
  game content only. The wasm build and the bundle contracts belong
  to the engine: the template's `build.zig` exposes a `zig build wasm`
  step that runs the engine's `scripts/wasm-build` through the
  dependency path (`dep.path("scripts/wasm-build")`, with `--name` from
  the game's exe, configurable `--features`, and `--stack-size` from the
  template's `-Dwasm-stack-size`). `scripts/wasm-build` runs
  from the game repo root. Zig is the system compiler on `PATH`;
  Emscripten comes from the pinned emsdk in `FABULA_DIR`, the
  bootstrapped shared cache (`zig build install-tools` into
  `~/.cache/fabula/tools`), or the system `emcc` (warned fallback,
  because the emsdk is not packaged: vendors travel, tools do not). It
  ends with the bundle contract checks. Game repos carry no wasm
  tooling and updates ride the dependency.
- **Downstream CI**: `zig build` (native) plus `zig build wasm`
  (bundle + contracts) from the boilerplate, nothing else.
- **Game releases**: the netrepl server and the native hot-reload
  watcher are one feature switch. The template forwards
  `-Dnetrepl=false` into the engine dependency (native builds compile
  zero server code) and the wasm release drops the script poller from
  the shell (the wasm netrepl was never in the bundle).
- Still deferred: a CI workflow file for downstream repos and asset
  packaging beyond the `assets/` auto-preload.

The template is verified by a real downstream checkout: a copy with the
path dependency turned into `../fabula` runs the native build green
and boots its starter scene, and `zig build wasm` produces the bundle
under the contracts.

## Publishing

GitHub Actions checks pull requests and attaches a site preview artifact.
A push of a `v*` tag builds the WASM examples, renders the guides with
Stabilis, and deploys the site.
In GitHub Settings → Pages, set the source to **GitHub Actions**.
If the `github-pages` environment restricts deployments, allow tags
matching `v*` there.

Add or edit examples in `scripts/web/bundles`; the compiler, bundle
checks, and the README example table read that catalog. Refresh the
README table with `scripts/site/example-index update`. Pull requests check
the table, and release CI commits a refresh alongside the Pages build.

To preview the release site, run `scripts/web/compile-examples --release`,
then run `scripts/site/build-pages` with Stabilis 0.1.19 on `PATH` or set
`STABILIS` to its executable. Serve the result from `zig-out/pages`.

## Binary budget (CI-enforced)

Wasm release build stays under an agreed ceiling (start at ~20 MB).
Regressions fail CI. Bloat risk is engine code plus vendored C (Janet,
JoltC, Recast); raylib contributes a known, trimmable core. Tracked here.

## Rendering performance

In Feles Tales, high draw counts and many lights reduced the frame rate.
Fabula uses the following defaults and tools to manage those costs.

- **Static geometry batching.** Level imports (Blender GLB and other
  glTF exporters) merge meshes into one per material/atlas before
  upload. Target: a level is
  a handful of draw calls for statics, not hundreds.
- **Light budget.** One shadow-casting directional light by default.
  Ambient/hemisphere cheap and free. Point/spot cast no shadows unless
  a script explicitly flags them. The default budget warns when a scene
  uses more than four point and spot lights.
- **Instancing** for repeated objects (enemies, pickups, props).
- **Live stats.** `fbl.render/stats` returns FPS, draw calls, triangles,
  and the GPU-visible mesh count. Inspect them in the netrepl while tuning.

These rules are **floors, not ceilings**. Batching is an import-time data
transform with zero runtime cost; the light budget is a default with
per-light escape flags; instancing is opt-in. Nothing here caps renderer
performance. The opposite danger is hot-path abstraction: no per-frame
allocations in ECS/update loops, no wrapper layers around draw submission,
no table indirection where a direct struct access works. New performance
features are added only with a `render/stats` before/after measurement
logged in `docs/journal.md`.

## Game loop (fixed timestep)

Adopted from prior art (feles-tales):

- Fixed timestep with accumulator; when delta exceeds the step, run
  multiple steps per frame; skip stepping while the window is hidden.
- Per-frame order: scene update callbacks -> physics step -> input
  post-update (clear just-pressed flags).
- **Global time scale**: `fbl.game/set-time-scale!` scales the frame
  delta once before the systems run. Scripts, the game hook, Jolt's
  fixed-step accumulator, camera damping, and raylib animation playback
  consume the same scaled delta, so slow motion and pause stay in sync.
  Input, drawing, and the frame counter use real frames. A value of `0`
  pauses simulation and animation.
- **Per-scene delta factor**: scenes can time-scale their own delta
  (slow-mo, pause) on top of the global scale without touching other
  scenes or physics.
- Frame counter is exposed to scripts (for every-N-frames logic).
- Physics determinism: single-threaded Jolt (`num_threads = 0`; jobs run
  on the calling thread), fixed 1/60 step, accumulator capped at 5
  catch-up steps (excess delta is dropped, never simulated as one large
  step), steps skipped while the window is hidden. With the same input
  sequence and step order the simulation reproduces across platforms.
  Queries (raycasts) run between steps against the current world state,
  outside the update loop.

## Engine systems and startup

Engine modules (renderer, physics, nav, input, audio, netrepl) are
systems with declared dependencies: each declares what must start before
it. Startup validates the graph (missing and cyclic depends rejected
before anything boots) and resolves it. Validation logic is pure and
tested. On web, some systems start async; the graph handles that.

## Entity lifecycle and teardown

Every entity is spawned with an **origin** such as `:level-1`, `:player`,
or `:editor`. Use `fbl.ent/remove-by-origin!` to remove the old level's
entities when loading a new one. Destroying renderable entities frees
their GPU resources through explicit teardown.

- Janet is compiled into the binary (amalgamated `janet.c`).
- The engine boots a Janet environment with the protocol cfuns registered.
- Native dev builds start a TCP netrepl server. It supports the spork
  netrepl protocol and a line protocol (`= result` / `E error`).
  Web dev bundles use [script hot reload](scripting.md#hot-reload).
  Game releases compile with
  `-Dnetrepl=false` and ship zero server code (the Phase 6 game template
  defaults to that). Live evaluation against a running game is a core
  feature of the dev loop.
- `os/` and `net/` modules are stubbed or disabled on the wasm target.
- For WASM, the system Zig compiler builds `wasm32-freestanding` objects,
  and Emscripten links them. The web entry point is `__main_argc_argv`.
  See the [example entry point](../examples/triangle/main.zig) and
  [shared web build](../scripts/web/build).

## Inputs

Action-based, never raw keys in game code: scripts configure
`key->action`, `button->action`, `axis-index->action` maps and query
actions only (`pressed?`, `just-pressed?`). Gamepad is optional; the
config validator rejects half-configured gamepad mappings. Raw key/state
access exists for the editor and debugging only.

## Repository layout

```
fabula/
├── build.zig / build.zig.zon
├── src/            engine (Zig)
├── vendor/         janet.c, recastnavigation, zjolt shim, etc.
├── examples/       example games and demos
├── scripts/        engine build tools, web JS, site tooling, and Janet libraries
│   ├── lib/fbl/    editor-facing Janet stubs
│   ├── web/        shared web build, example catalog, JS bridges
│   └── site/       Pages build, README example index, Stabilis install
├── template/       starter for new games
├── assets/         shared example and test assets
└── docs/           guides, API reference, and development notes
```
