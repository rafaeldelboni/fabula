---
title: Journal
slug: journal
---

# Fabula — Decision Journal

This log was written for AI agents working on Fabula. For guides to
using and building the engine, start with the [README](../README.md#docs).

Append-only. Each session that changes a decision adds one line here.
Agents read this first; the latest entry is the current truth.

- 2026-xx-xx — Project named `fabula` (Latin: "story"). Engine = the
  instrument; games = stories told in Janet scripts.
- Decided stack: Zig + Mach (WebGPU) + Jolt via zjolt + Recast/Detour via
  zrecast + Janet amalgamated. Rationale: each upstream is industry-proven;
  Zig wrappers are thin shims to be vendored and owned, not trusted as
  dependencies.
- Decided C++ shims (Jolt, Recast) are vendored at pinned versions; ABI
  drift guarded by tests; upgrades are standalone sessions.
- Fennel rejected (Lua-bound, limited); jank watched but not depended on
  (alpha; beta expected ~Jan 2027). Janet chosen for embedding quality,
  netrepl live-repl workflow, and C FFI.
- WASM is a first-class target from Phase 0; renderer pivot gate (native +
  browser triangle) must pass before Phase 1.
- Threading: single-threaded Jolt everywhere for now; SharedArrayBuffer
  deferred.
- Editor strategy: Crocotile-style tile/brush placement is built in-house
  (~10–15k LOC); Quake-style brush/CSG editing is NOT built — if needed,
  consume TrenchBroom `.map` files instead.
- Workflow: short agent sessions, one milestone each; repo docs are the
  memory; gates = tests + native + wasm builds green; journal updated every
  session.
- Ownership split: agent writes the engine; human writes the game and
  maintains docs/protocol.md.
- Decided level authoring happens in Crocotile 3D (commercial tool the
  human already uses); Fabula only imports — glTF/GLB exports (preferred,
  custom properties survive as node extras) and/or scene-data JSON
  (.ctrn / Export Scene Data, plain JSON). No in-house editor in the
  roadmap; possible later phase. Cut ~10–15 sessions from original plan
  and ~1 month from calibration.
- Studied feles-tales (human's prior ClojureScript game: amalgam engine
  layer + app game layer, Three/Rapier/Recast). Adopted its proven
  patterns: entity origin tags for safe teardown, FSM with transitions
  deferred to end of frame, action-based input with validated config,
  per-scene delta factor, fixed-timestep accumulator loop, systems with
  dependency-ordered startup validated before boot, `!` suffix convention
  and dependency-injection for script testability. Captured in
  architecture.md, protocol.md (scene/, input/, ent origin) and the new
  docs/scripting.md.
- Diagnosed feles-tales perf issue (low fps): likely draw call explosion
  from unbatched Crocotile glTF levels + shadow-casting point lights +
  PBR material under many lights; evidence in code: pixel ratio halved
  and 192px shadow maps. Adopted as engine policy: static geometry
  batching per material at import, one shadow-caster light budget,
  instancing for repeated objects, live render stats via netrepl
  (architecture.md; render/ namespace in protocol.md).
- Phase 0 session 1: repo skeleton. Vendored Janet 1.43.1 amalgamation
  (vendor/janet/janet.c + janet.h, pinned with SHA256SUMS). Zig 0.17.1
  build wired via build.zig/build.zig.zon (pinned min_zig_version).
  Note: Zig 0.17 removed @cImport; Janet bindings are generated with
  `zig translate-c vendor/janet/janet.h` and committed as
  src/janet_h.zig — regenerate only when Janet is upgraded. Engine boot
  (janet_init, core env, dostring) lives in src/engine.zig; `zig build
  test` covers it, `zig build` produces ./zig-out/bin/fabula which
  boots and prints the Janet version. `scripts/check` runs tests +
  ReleaseSafe native build. Remaining Phase 0 gates: vendor Mach +
  zjolt + zrecast, wire emsdk/zig-cc wasm build, wasm triangle gate.
- Phase 0 session 2 (2026-12-02) — renderer spike + pivot + wasm gate.
  - Toolchain: mach nominated Zig 2026.4.10-mach (== 0.16.0-dev.3142) is now
    the project compiler (tools/zig-mach, pinned tarball sha). Mach main
    hard-requires it via mach_zig_version; stock 0.17.1 cannot build mach.
    Glibc pinned to 2.38 in build.zig: host crt1.o (GCC 16, .sframe
    relocations) breaks this linker otherwise.
  - Mach spike: vendored mach@4be8e50 (== upstream main tip as of the
    session) + 5 deps; native gate passed (Vulkan triangle, NVIDIA RTX 4080,
    X11; intermittent Mach-core startup segfault observed ~1/8 runs upstream
    too, not investigated). Wasm gate IMPOSSIBLE: sysgpu `.webgpu` backend
    is a @compileError stub in current upstream, core has no wasm32 path.
  - Pivot (pre-authorized in architecture.md/roadmap): renderer = raylib 6.2
    + Emscripten 7.0.1. Gates passed: native triangle (GLFW/X11, GL 3.3) and
    browser tab triangle (WebGL2 via SwiftShader in headless Chromium).
    Mach vendor tree deleted. Game code must stay behind the renderer seam
    so a future Mach/wgpu swap stays contained.
  - Vendored raylib (src only), Xcursor 1.2.3 header (real one — GLFW's
    XcursorImage gained a `delay` field; a guessed stub misreads pixels for
    NULL), and hexops/x11-headers (XInput2.h etc. the host lacks).
  - zjolt vendored (zig-gamedev/zphysics@1414dba, Jolt 5.3.1, JoltPhysicsC
    v0.0.6; two small patches for this Zig: std.Thread.Mutex removed ->
    local spinlock, refAllDeclsRecursive removed) and zrecast v0.1.1
    (unpatched). Root `zig build test` runs both suites: 174/174.
  - Wasm wiring: `scripts/wasm` = emcc builds raylib PLATFORM_WEB objects +
    zig build-obj (wasm32-freestanding) for engine code, emcc links. Web
    entry point must be exported as `__main_argc_argv` (callMain convention)
    and raylib's synchronous web loop needs -sASYNCIFY (emscripten_sleep in
    WindowShouldClose). Verified in headless Chromium (screenshot: red
    triangle on sky-blue). scripts/check now = tests + ReleaseSafe native +
    wasm build.
  - Open for Phase 1+ (noted, not blockers): janet.c wasm build (engine boot
    on web), netrepl WebSocket bridge on web, raylib_h.zig regen procedure
    (translate-c, committed like janet_h.zig).
- Post-Phase 0 housekeeping (2026-12-02): gate apps moved to `examples/`
  (Mach-style layout; Phase 1 adds mesh/stats demos there). Canonical raylib
  bindings are `src/raylib_h.zig` (translate-c of the pinned raylib.h,
  regenerating like janet_h.zig when raylib is upgraded). Toolchain dir
  renamed tools/zig-mach -> tools/zig so the language name does not inherit
  the dropped engine; the version's "mach" comes from ziglang's nominated
  nightlies scheme, not from any dependency.
- Crocotile test fixture added (2026-12-02): the human installed Crocotile 3D
  2.7.5 and exported the waterfall-guide example scene.
  assets/test/gltf/waterfallGuide18.{crocotile,gltf}. glTF recon (glTF
  2.0 via THREE.GLTFExporter): 33 nodes / 33 meshes / 1 material / 1 atlas
  PNG embedded, ~0.2 MB total; custom properties survive as node extras (32
  of 33 nodes); objects export as separate named nodes (Tree
  Trunk/Branch/Top hierarchy, 16x "Tree Branch" for instancing), base
  tilemesh under "default". Phase 1 glTF loading validates against this
  file; Phase 5 extras->components maps against it.

- Phase 1 session 1 (2026-12-02) — glTF loading milestone.

- rmodels.c added to the raylib build (native + web bundles) — glTF loader
  via the vendored cgltf; the atlas PNG / buffers of the fixture are data
  URIs, so no external assets.
- New example `examples/gltf-view`: window + orbital camera (mouse drag /
  wheel via raylib CAMERA_ORBITAL) + `LoadModel` of the Crocotile fixture
  `assets/test/gltf/waterfallGuide18.gltf`, auto-framed from merged
  per-mesh bounding boxes. Verified visually: the full waterfall-guide
  scene renders (native GL 3.3 screenshot, then browser WebGL2 screenshot
  via headless Chromium + `--headless --timeout`, old headless mode; the
  new headless mode never wrote a frame alongside ASYNCIFY).
- Native screenshot mode for gates: `FABULA_SHOT=<frames>,<path>` env var
  writes a screenshot after N frames and exits (libc getenv, no
  std.process dependency — this Zig's args API needs std.log, whose
  default logger pulls posix APIs that do not exist on wasm32-freestanding;
  same reason main() must not return an error in wasm examples).
- Wasm: fixture preloaded with `--preload-file`; os tag is freestanding,
  so web paths are selected via `builtin.cpu.arch.isWasm()` (not
  `.emscripten`). Viewer wasm ~0.75 MB (fixture included) + emscripten
  runtime; budget fine.
- Open for later Phase 1 sessions: 33 meshes = 33 draw calls (batching is
  the next-but-one milestone), render/stats unimplemented, input
  configurator (input/configure) still to be designed at the Janet layer.
- Same session, follow-up fixes (user-flagged):
  - glTF transparency bug: tree canopy vanishes from the front. Not an
    export defect — the same fixture renders correctly in three.js.
    Root cause: rlglInit enables backface culling globally and rmodels
    ignores glTF doubleSided, so mirrored (CW-wound) leaf quads cull
    away from one side. Example now toggles culling off around model
    draws (rlDisable/EnableBackfaceCulling, declared extern; the fns are
    in rlgl, not raylib.h). Engine-side fix belongs to the Phase 1
    renderer milestone: track doubleSided per material at import.
  - Camera: raylib CAMERA_ORBITAL ignores the mouse entirely (it
    auto-orbits at 0.5 rad/s, wheel zoom only). Replaced with a small
    explicit orbit (drag + wheel) in the example; the engine camera
    should not lean on rcamera modes.
  - Debug knobs for headless inspection: FABULA_CAM=<yaw>,<pitch>,<distMul>,
    FABULA_WIRES=1 (geometry-only), FABULA_NOTEX=1 (white texture).
  - Verification method worth keeping: render the fixture in three.js
    via headless Chromium and diff against raylib — caught this in one
    step after the atlas alpha forensics (binary 0/255, no semi texels).
  - Follow-up fix #3 (user-flagged, tree look): raylib's default texture
    filter is linear, and LoadTextureFromImage does not generate mipmaps;
    on a binary-alpha pixel-art atlas, linear interpolation blends the
    RGB of transparent texels into leaf pixels — colors absent from the
    atlas (measured 0/12 of the top render colors matched), canopy read
    thin with sky bleeding through the dither. Fix: point filtering on
    loaded model textures (examples/gltf-view; now the default, opt out
    with FABULA_LINEAR=1). Result: 12/12 top colors are exact atlas
    texels; canopy density matches the three.js reference. Remaining
    visual gap vs the reference is lighting (three.js standard material
    with dir+ambient), not sampling — engine lighting is its own Phase 1
    item. Engine policy to carry into the importer: pixel-art atlases
    must default to point filtering (or premultiplied-alpha-aware
    filtering) decided per asset, not raylib's global default.
  - Follow-up: lighting added to the viewer (same session): raylib's
    default shader is unlit, which made the tree canopy's dark under-
    side texels read as holes against the bright sky (user flagged).
    Added a compact directional+ambient shader (GLSL 330 desktop / 100
    ES2 web; standard raylib uniform names, matNormal auto-set by
    DrawMesh), applied to glTF materials at load. Compiles and lights
    correctly on native and WebGL2. Tunables: dir/color/ambient consts
    in examples/gltf-view; FABULA_UNLIT=1 for the flat look. At matched
    camera angles ours now matches three.js structurally and tonally.
- ROOT CAUSE of the tree saga found (2026-12-02, after long bisect):
  atlas tile bleed. The old export had Tile Spacing 0 in Crocotile, so
  leaf quads' UVs sat exactly on tile boundaries and NEAREST sampling
  flipped to the neighboring (transparent) atlas tile -> moth-eaten
  canopy. Proven by: plain-C raylib reproducing the Zig app exactly,
  software rasterizer matching raylib, pixel-overlay showing three.js
  has ~0 holes raylib doesn't, and finally a re-export (Tile Spacing >=1,
  POT atlas, Merge Vertices -> 512x512, buffer 223KB->157KB) making the
  torn canopy dense in plain raylib with no engine change. Fix applied:
  assets/test/gltf/waterfallGuide18.gltf replaced with the new
  export (same 33 nodes, same material/sampler). Engine policy carried
  into Phase 5 importer notes: asset checklist = tile spacing in the
  Crocotile export (1-2px), POT textures, Merge Vertices on; engine docs
  should surface a clear error when sampling hits tile gutters.
  Process note: bisect order (culling -> filtering -> mipmaps -> UV
  loader fixes -> export settings) was slow because the tear pattern
  looked renderer-side; the A/B with a matching-angle three.js render
  plus pixel overlay was the decisive tool; plain C raylib bench
  (compile against the cached libraylib.a) removed the Zig layer from
  every experiment.
  - SECOND half of the root cause (also user-flagged): transparent-texel
    depth occlusion. raylib's default shader blends alpha and never
    discards, so front canopy quads WRITE DEPTH on their alpha-0 texels
    and occlude the leaf tier behind -> sky-through-canopy, tree reads
    torn. three.js honors glTF alphaMode MASK via discard (transparent
    texels never write depth) -> dense canopy, which is why the reference
    viewer looked correct. Fix: our material shader discards
    texelColor.a < alphaCutoff (0.01 as in the fixture; TODO: read it
    from maps[MATERIAL_MAP_ALPHA] per material at import). Combined with
    the new export (spacing+POT), canopy matches the reference.
  - Viewer defaults after the full bisect: NEAREST filtering (pixel art;
    trilinear/mips opt-in via FABULA_MIPS=1, they blur dither), MSAA 4x
    on, light dir (0.28,0.55,0.9) color 0.9/amb 0.58. Earlier
    'trilinear default' call was a mistake - reverted.
  - Final cleanup: debug env knobs removed; viewer keeps only the
    FABULA_SHOT headless gate mode. One regression found while cleaning:
    a dropped rl.ClearBackground meant raylib cleared neither color nor
    depth each frame -> moving the camera accumulated ghosted grid/scene
    geometry (white wireframe mess). Restored; verified with old + new
    fixtures: the alpha-discard fix alone resolves the torn canopy even
    with the OLD zero-spacing export; the new export (POT 512, spacing,
    merged verts) stays as the fixture for cleaner rendering.
  - Fixture settled: back to the INITIAL waterfallGuide18.gltf (default
    Crocotile export, zero tile spacing, 256x256) - with the alpha-discard
    fix it renders correctly, and the team wants default Crocotile output
    validated rather than optimized exports. Spacing/POT/Merge-Vertices
    stay documented as OPTIONAL future optimizations (they shrink the
    buffer 30% and enable mip filtering), not requirements. Also removed
    accidentally committed empty err.log from the Phase 0 wasm commit.
- Gates: scripts/check green after follow-up fixes (tests, native
  ReleaseSafe, wasm bundles incl. the culling fix).
- Gates: zig build test (jolt 174/174 suites included), native
  ReleaseSafe, wasm build — all green (scripts/check).
- Docs reconciliation (2026-12-02): three sessions (orbit-camera math,
  ECS store, static-mesh merge utility) had been committed without
  journal/roadmap updates. Verified by running their tests; ecs marked
  done, camera stays open because no app uses the engine module yet.
- Phase 1 (2026-12-02) — input as engine system.
  - `src/systems.zig`: startup dependency graph per architecture.md —
    duplicate/missing/cyclic deps rejected, stable dependency-first
    order; pure and tested.
  - `src/input_api.zig`: the protocol cfuns `input/configure`,
    `input/pressed?`, `input/just-pressed?` registered on `Engine.boot`.
    Configs accept tables OR structs (`{...}` literals are structs —
    first bug of the session), actions are keywords/symbols; invalid
    configs and unknown actions panic (script errors). Iteration uses
    `janet_next` since struct KV arrays contain empty slots.
  - `src/input.zig` fixes for the C-API path: interned action names are
    copied (Janet strings are GC-managed), plus `lookup` and
    `resetBindings` so re-configure keeps action ids stable.
  - `examples/input-demo`: bindings configured once via Janet, app
    queries actions only; the raylib raw-state read lives in one
    adapter feeding `poll()`; gamepad button+axis maps configured
    together per the half-configuration rule. Native-only: web
    examples do not boot the Janet engine yet (recorded earlier as an
    open Phase 1+ item).
  - Janet keyword bytes have no leading ':', actions normalize it
    anyway so Zig-side and Janet-side names agree.
  - Gates: zig build test (189 tests), ReleaseSafe native, wasm
    bundles — all green (scripts/check). Headless verification:
    FABULA_SHOT feeds a synthetic key, the screenshot path proves the
    configure → poll → pressed?/just-pressed? chain end to end.
  - Same-day follow-up (user-flagged): camera todo checked off with the
    module unused. Fixed the substance, not the label: gltf-view's
    duplicated Orbit math deleted; the example now drives
    src/camera.zig (frame/rotate/zoom/position) and only maps orbit
    position -> rl.Vector3. camera is a standalone module (no janet
    dep), so wasm build-obj takes -Mcamera=src/camera.zig. Verified
    native screenshot identical + wasm build. Note: no camera/ cfuns
    were added — protocol is human-maintained; the engine-side camera
    API is the pure module until the protocol grows one.
- CI added (2026-12-02): .github/workflows/pr.yaml (modeled on the
  stabilis repo) with four gates on PR/push to main: zig fmt --check
  (lint), zig build test (incl. zjolt/zrecast), ReleaseSafe native
  build (runner needs libgl/libx11 dev packages), and scripts/wasm
  plus the wasm binary budget check that architecture.md declared
  ci-enforced (ceiling 20 MiB per wasm binary vs ~0.2/0.75 MB today). Toolchain is the
  pinned mach-nominated tarball, checksum-verified per tools/UPSTREAM,
  cached emsdk 7.0.1. Local lint fix rode
  along: three files (render_batch, engine, input) were not fmt-clean
  since their commits; formatting only, gates re-run green.
- CI first-run repairs (2026-12-02, from the runner logs; note github
  was mid-outage for Actions at the time, but both failures were real):
  - native job: build.zig hardcoded /usr/lib as the only lib search
    path (implicit host paths suppressed by the pinned glibc target);
    Debian/Ubuntu runners keep GL/X11 in /usr/lib/x86_64-linux-gnu.
    Added addHostLibPath(module, target) adding /usr/lib plus the
    multiarch dirs (aarch64 variant included); unknown dirs harmless.
  - wasm job: scripts/wasm had #!/bin/sh, and emsdk_env.sh is
    documented bash/zsh/ksh — dash on ubuntu broke PATH setting
    silently. Shebang switched to #!/usr/bin/env bash.
- Phase 1 (2026-12-02) — static geometry batching milestone.
  - `src/render_batch.zig` rewritten around a real import API: `batch()`
    stable-sorts sources by material, bakes per-source translation offsets
    into vertices, splits a material into repeated u16-index chunks when
    the vertex total exceeds the index space (chunk = one extra draw
    call), and errors on oversized single meshes and out-of-range
    indices. The old `merge()` is gone. `freeBatchMesh` takes `*Batch`
    and nulls the pointers: GPU upload frees the CPU copies mid-flow, and
    examples free batches while an errdefer is still armed.
  - Found while adding the batch tests: the old `merge` tests passed on
    ALIASED data. `quadWith`'s `&[_]f32{...}` comptime const arrays dedup
    into one global per call site, so every source mesh held the last
    call's values (the old assertions were consistent with the aliasing,
    not with distinct quads). Test fixtures now allocate per call. Also:
    render_batch tests had never run — `engine.zig` now imports the
    module so `zig build test` covers it (189 -> 196 tests).
  - `examples/batch-view`: loads the Crocotile fixture, lays a 4x4 grid
    of instances (16 x 33 meshes = 528 objects, the ~500-object level),
    bakes via render_batch, assembles one raylib `Model` over the
    fixture materials, uploads once, draws with the shared lit/discard
    shader. Acceptance measured at startup (native log): 528 objects ->
    2 batches = 2 draw calls/frame (chunk split at the u16 cap; 85152
    verts), 28384 tris. Native screenshot verified visually.
  - build.zig: exactly ONE raylib_h module instance now (a source file
    may root only one module per compilation — input-demo's
    engine-imported raylib_h vs its own root import collided into "file
    exists in modules 'raylib_h' and 'raylib_h0'" the moment engine
    started importing render_batch).
  - scripts/wasm: fabula-batch-view.html bundle (deps raylib_h, camera,
    render_batch). The startup stats print is native-only
    (std.debug.print on wasm32-freestanding); the in-frame label carries
    the numbers on web.
  - Web verification note: this machine's headless chromium does init
    WebGL2, but `--screenshot` never captures an ASYNCIFY canvas frame —
    the previously validated gltf-view bundle shows the same black shot,
    so it is environmental, not a regression. Console logs prove the web
    loop: WebGL 2.0 context init + 34 VAO mesh uploads (fixture + 2
    baked batches). Worth fixing the browser gate tooling later.
  - Gates: zig build test (196 tests), ReleaseSafe native, wasm bundles,
    scripts/check — all green; input-demo and gltf-view screens
    re-verified unchanged.
- Same-day follow-up (user-flagged): FPS readout + unlock knob in all
  examples. Every example now shows an "FPS: n" label under its title and
  reads FABULA_MAXFPS (<n> replaces the 60 cap, 0 = uncapped; web stays
  browser-rAF-capped regardless). Uncapped batch-view measures ~187 fps
  with the 528-object baked level (NVIDIA-host Mesa RPL-S iGPU), the
  first live pre-render/stats perf data point for the batching decision.
  Re-confirm: main() must not return an error in wasm examples — triangle
  gained its first fallible op (FPS label bufPrintZ), which non-emptied
  run()'s error set and pulled std.log -> Io.Threaded -> posix into the
  wasm32-freestanding object (getrandom/IOV_MAX compile errors). Fixed by
  the established void-main + catch-@panic pattern; note Chromium's
  --screenshot finally captured the triangle canvas this time (3.3 KB),
  so web gate flakiness above is --timeout/canvas-timing dependent.
- Same-day addendum: user-measured uncapped batch-view at ~1200 fps
  (RTX 4080, iGPU run above was 187) — frame budget < 1 ms for the
  528-object / 2-draw-call level; strong headroom against the
  draw-call-explosion fingerprint that killed feles-tales perf.
- Same-day addendum 2: prime-run + uncapped measures ~3-5k fps on the RTX
  4080 Laptop (oscillating number is GetFPS's recent-frame-time average
  under near-zero load + DVFS; ms/frame ~0.2-0.33). Future render/stats
  should report ms/frame instead of an integer fps for this regime.
- Same-day addendum 3: mini bench run by the agent (ReleaseSafe binaries,
  FABULA_MAXFPS=0, wall-clock over two frame counts, linear fit separating
  startup from per-frame cost; 2 reps, second reported here):
  steady fps / ms-frame / one-time startup: batch-view 1239/0.807/165ms
  (iGPU Mesa RPL-S), gltf-view 1980/0.505/170ms, input-demo 3256/0.307/155ms;
  batch-view 4678/0.214/211ms (RTX 4080 Laptop), gltf-view 5530/0.181/206ms,
  input-demo 4554/0.220/172ms. Notes: startup includes window+context,
  glTF load, bake and shader compile; the dGPU deltas match the CPU-side
  submission story (2 draw calls) more than GPU workload; the batched
  528-object level costs ~0.3 ms/frame more than the 33-mesh viewer on
  iGPU (2x vertex data, still a single submission batch). Method: linear
  fit of wall time over frame counts, better than single-shot wall time
  (don't measure startup as frame cost) and steady enough for a fun bench;
  render/stats remains the proper instrument.
- Same-day addendum 4 (user asked for the wasm side; found one real bug):
  CORRECTION to addendum on the earlier "34 VAO lines prove the web loop":
  those raylib ES2 logs say "VBO:" not "VAO:", and the count was ~9
  uploads followed by an abort — the wasm batch-view was NEVER correct.
  - Bug: the example allocated Zig-side with std.heap.page_allocator,
    which drives memory.grow directly; emscripten's dlmalloc owns the
    same linear memory, so heap watermarks desync and WebGL bufferData
    asserts ("srcOffset + length too large") mid-upload of the big merged
    mesh. Fix: allocate through emscripten's malloc via a small
    hand-rolled Allocator vtable around extern malloc/realloc/free (the
    std c_allocator and -lc both flip freestanding's entry convention and
    collide with the required __main_argc_argv export). Same allocator is
    correct on native (malloc via libc).
  - Wasm batch-view now renders the full 528-object scene in headless
    Chromium (screenshot verified; the canvas capture ALSO worked this
    time). Headless shows ~8 fps: hidden-page timer throttling plus
    SwiftShader software rasterizer — environment artifact, not engine;
    in a real browser raylib's 60 fps target caps it.
  - Cosmetic: per-frame WebGL "vertexAttribPointer/enableVertexAttribArray:
    index out of range" — raylib's default shader never queries
    vertexNormal (defaultShaderLocs stays -1) and the non-VAO ES2 batch
    path binds it without a -1 guard (VAO is what keeps desktop quiet).
    Calls are ignored by GL; result is correct. Worth an engine-side
    shader-locations fix in the raylib upgrade session.
- Phase 1 (2026-12-02) — light budget defaults + (render/stats) cfuns;
  Phase 1 checklist complete.
  - `src/lighting.zig`: budget policy as a pure tested module — default
    budget = 1 shadow-caster + 4 non-shadow point/spot (ambient free).
    Floors not ceilings: over-budget lights are still admitted; the
    violation warning latches (once per kind per rig) instead of
    spamming per frame. Shadow-map rasterization for the directional is
    NOT in this session — the budget slot is tracked and validated; the
    shadow pass lands with the engine render system (Phase 2+).
  - `src/render_stats.zig` (+ `render_stats_api.zig`): the render/stats
    cfun. State is fed by the app's render adapter (input's pattern):
    beginFrame/recordMesh(tris)/setMeshes(n)/endFrame(fps); endFrame
    publishes the snapshot the Janet side reads. Examples now draw
    per-mesh (DrawModel's own expansion) so every scene draw is counted;
    the debug grid is excluded. Snapshot survives until the next
    endFrame so repl queries between frames are stale-but-valid.
  - Janet C-API gotcha worth keeping: intern the struct keys
    (janet_ckeywordv) BEFORE janet_struct_begin. Interning can allocate
    and a GC there sweeps the still-unrooted half-built struct
    (segfault inside janet_struct_put; bit me in the first test run).
  - Engine wiring: Engine.boot now owns input + render_stats states and
    registers both cfun sets; shutdown clears both.
  - `src/lit_shader.zig`: the directional+ambient+alpha-discard GLSL
    (gl33 + es2 pairs) and its uniform upload moved out of the two
    examples into the engine — same bytes, fewer copies to keep in sync.
  - Comparison knob: FABULA_UNLIT=1 runs the same shader with light
    zeroed and ambient white (unlit_config) — clean lit/unlit A/B
    because discard/MSAA/camera are unchanged. Native for now (web
    would need the var baked at build time).
  - Wasm: bundles rebuilt green (gltf-view 753909 B, batch-view
    794557 B of the 20 MiB wasm binary budget). Web GLTF viewer screenshot verified
    via headless Chromium; the batch-view headless capture stayed
    flaky, but the human opened the bundle in a real browser and it
    renders (528 objects -> 2 draw calls, rAF-capped 59 fps) — same
    environmental headless issue as recorded earlier.
  - Gates: zig build test 203/203 (zjolt+zaprecast suites included),
    ReleaseSafe native, wasm build, scripts/check — all green.
- Same-day addendum: FABULA_STATS=1 (native) prints the live render/stats
  snapshot every 60 frames in the viewers, plus ms/frame from
  GetFrameTime: measured at the 60-cap both report 2 draws (batch level)
  vs 33 draws (unbatched gltf-view) per frame with the expected 16.67 ms.
  The cfun shape stays the protocol's integer :fps; the ms/frame column
  answers the earlier note about reporting real frame time in the
  near-zero-load regime without touching the protocol.
- Same-day addendum 2: lit vs unlit bench (rep2 of the mini-bench
  method, uncapped, iGPU Mesa RPL-S): gltf-view 0.594 lit vs 0.589
  unlit ms/frame, batch-view 0.953 lit vs 0.942 unlit — the
  directional+ambient fragment shader costs nothing measurable next to
  vertex/draw overhead (<= ~1% frame time at 1-1.7k fps). Contrast
  with the feles-tales/three.js fingerprint where shader workload
  (PBR + many shadow-casting point lights) halved the fps: with the
  light policy budget (one directional, no shadow pass yet) lighting
  is effectively free here. dGPU comparison: human-run, rerun with
  FABULA_STATS=1 FABULA_MAXFPS=0 when curious.
- Same-day addendum 3: moving point lights A/B. lit_shader gained four
  fixed point-light uniform slots (pointPos/pointColor arrays + a shared
  pointRange): the slot count never changes, so programs never recompile
  for lighting; unused slots keep intensity 0. FABULA_LIGHTS=<0..4>
  (batch-view) animates that many orbiting lights per frame. Bench
  (uncapped, iGPU): 0 lights 0.781 vs 4 moving lights 0.785 ms/frame —
  four MOVING point lights cost nothing measurable. Contrast with the
  feles-tales/three.js fingerprint: dynamic lights there dragged shader
  recompiles and per-light passes; the fixed-slot design + no shadow pass
  for point/spot keeps it a few ALU ops per pixel.
- Same-day addendum 4: real shadow mapping via the spotlight demo
  (examples/shadow-boxes): dark ambient + faint moonlight room of 12
  boxes, one moving warm spotlight orbiting toward the center, 1024^2
  depth FBO, spot cone + slope-scaled bias comparison in the shared
  spot shader. Technique notes earned by painful debug:
  - Depth-only FBOs need a dummy color attachment on desktop GL
    (draw buffer defaults to the missing COLOR_ATTACHMENT0 ->
    incomplete FBO). Color cleared white is INVISIBLE as a debug
    signal (the default shader also renders white); read back DEPTH.
  - SetShaderValueTexture's batch sampler registration is wiped by
    every batch flush (activeTextureId reset) — for textures bound to
    shaders outside the material maps, bind manually:
    glActiveTexture(GL_TEXTURE1) + glBindTexture + rlEnableShader +
    glUniform1i. Unit 1 is never touched by raylib's batch.
  - Raw-GL FBO depth readback must run INSIDE the framebuffer binding;
    after DisableFramebuffer it reads the window's depth.
  - A point's depth == its own sc.z ALWAYS, regardless of matrix
    correctness (tautology) — self-consistency checks CANNOT validate
    the compare matrix. Validate with a known off-axis corner: project
    it, read the texel, expect the corner's own z (the ground reads the
    occluder's depth instead when the matrices disagree).
  - raymath is the matrix source of truth (src/raymath_h.zig, committed
    translate-c like janet_h/raylib_h): my hand-rolled lookAt had
    transposed rows (shadow displaced in light space). raymath acting
    convention: acting element (row i, col j) = stored m[j*4+i];
    MatrixMultiply(A,B) applies A first; raylib composes model-view-
    projection with these same functions, and the shader compare of
    lightVP * fragPos matches the depth pass by construction.
  - NDC bias scales hyperbolically: 0.0035 in z_ndc was ~2 world units
    of peter-panning at this range. Bias = small base (0.0009) x
    slope term (1 - nl) x 3.
  - Web: raylib's PLATFORM_WEB depth path falls back to a renderbuffer
    (texDepth ext not exposed on web), which cannot attach as a
    texture — the demo attaches depth as a renderbuffer instead and
    sets shadowEnabled=0 (shadowless light, no broken frame). Depth
    TEXTURE shadows on web are deferred to the raylib-web session.
  - Perf: 12 draws + the 1024^2 shadow depth pass + 12 draws =
    ~0.55-1.1 ms/frame uncapped (iGPU, oscillating with sweep phase);
    moving spotlight + shadows are effectively free, shadow-caster
    budget policy validated with data.
- Added: build.zig addHostLibPath now probes absolute dirs with
  std.Io.Dir.accessAbsolute before adding them; Debian/Ubuntu multiarch
  dirs are only added when they exist, so Arch hosts (/usr/lib only) no
  longer emit FileNotFound warnings from the pinned-glibc link line.
- Phase 1 (2026-12-02, user-driven) — official raylib shadowmap example: C
  verification, wasm repair, then port to examples/shadowmap.
  - User task: check the official "shadowmap rendering" example against the
    vendored raylib 6.2, natively and on web, before porting. Built the plain
    C example (source + shaders + robot.glb from the 6.2 tag snapshot) against
    the vendored sources with gcc: native renders perfectly (shadow under the
    cube, textured animated robot). The wasm build of the same C example was
    broken in three independent ways; all were diagnosed and fixed in the
    example C file (web branch) before the port.
  - Finding 1 (toolchain, affects any wasm app): emsdk 7.0.1 silently skips
    the Binaryen ASYNCIFY pass when the LINK step is compiled at -Os
    (-O0/-O1 links are fine). Symptom: "_asyncify_start_unwind is not a
    function" abort on the first emscripten_sleep (entering the main loop).
    Bisect proven: -Os -sASYNCIFY -> no asyncify exports; -O0 or
    -sASSERTIONS>=1 -> exports present, loop runs. scripts/wasm links at the
    default level and fabula bundles were unaffected; do not set a link
    optimization there.
  - Finding 2 (web depth shadows, resolves the deferred roadmap item): on
    web raylib's ES2 path makes LoadTextureDepth return a 16-bit depth
    RENDERBUFFER (texDepth ext not exposed), which cannot attach as a
    texture -> the example's depth-only FBO is incomplete ("missing
    attachment", checkFramebufferStatus 0x8cd7) -> cleared/draw calls die
    with GL_INVALID_FRAMEBUFFER_OPERATION and the shadow-compare shader
    shadows the whole scene (dark platform, robot invisible). Fix used in
    both the patched C example and the Zig port: create the shadow texture
    via raw GLES3 on the WebGL2 context — glGenTextures + glTexImage2D with
    the core DEPTH_COMPONENT24 (0x81A6), NEAREST + CLAMP_TO_EDGE, then
    rlFramebufferAttach as TEXTURE2D. No EXT needed on WebGL2. Shadows work
    on web identically to desktop now (verified in Firefox and Chromium by
    the user; cube/robot shadows render and react to the arrow keys).
  - Finding 3 (skinned glTF + ES2 no-VAO draw): the robot.glb meshes have no
    TEXCOORD_0 at all (JOINTS_0/NORMAL/POSITION/WEIGHTS_0 only). Desktop
    works because the VAO captures a default attribute value at upload;
    raylib's no-VAO DrawMesh enables the texcoord attribute UNCONDITIONALLY
    (no loc != -1 or vboId != 0 guard, unlike color), so WebGL drops every
    robot draw with "attrib array 1 is enabled but has no buffer bound" —
    robot invisible on all three engines (Firefox/Chrome/headless), and no
    robot shadow. Fix: fill zeroed texcoord VBOs for such meshes at load
    (rlLoadVertexBuffer, malloc/free — the memory path is fine on web).
    Engine note for the raylib-upgrade session: guard the texcoord enable
    upstream or track missing texcoords at import.
  - Port landed as examples/shadowmap (fabula-shadowmap native +
    fabula-shadowmap.html web): faithful directional-Light + ortho
    1024x1024 shadow map + 9-tap PCF, embedded glsl330/glsl100 shader pairs
    verbatim, engine camera drives the auto-orbit (raylib CAMERA_ORBITAL
    speed 0.5 rad/s kept), arrow-key light control, render/stats adapter,
    FABULA_SHOT/FABULA_MAXFPS/FABULA_STATS knobs. robot.glb vendored at
    assets/examples/robot.glb (1.6 MB; bundle ~2.4 MB total).
  - Debug lesson worth keeping: a hand-rolled MatrixMultiply from the old
    row-major mental model produced a transposed light VP under the current
    raymath acting convention (column-major, acting(i,j) = field m[j*4+i],
    MatrixMultiply(A,B) applied B first to a column vector) -> z_ndc ~ -15.2
    instead of ~-0.99, shadows never fire (scene silently fully lit). The
    decisive instrument was a consistency probe: project a known surface
    point through the shader's lightVP and read the depth-texel it samples
    in the dumped map — equal (within rasterization) means the pipeline is
    consistent, mismatching means the compare matrix disagrees with the map.
    The probe + PGM dump lived under FABULA_SHADOWDBG and were removed
    after diagnosis.
  - Wasm verification note: this page's headless Chromium --screenshot kept
    failing (same environmental flakiness as batch-view); console logs
    prove the loop (WebGL2 context, MSAA, model/animation loads, no error
    lines, TIMER entered). Visual web confirmation done by the user in real
    Firefox + Chrome.
  - Gates: zig build test 203/203 (fmt clean), ReleaseSafe native,
    scripts/wasm bundles green, wasm budget check fine.
- Same-day follow-up (user-reported: "cube shadow is wonky", raylib vs
  fabula side-by-side). Two causes found; both fixed and verified.
  - BUG A (real port bug, now the example's key lesson): the manual FBO
    shadow pass never flips raylib into texture mode, so raylib's
    BeginMode3D still picks the projection aspect from the WINDOW
    framebuffer (800x450 -> 1.78) instead of the 1024x1024 FBO viewport.
    The map raster then uses a +-17.8 x-extent while the compare VP built
    by hand (rm.MatrixOrtho +-10, aspect 1) assumed square -> every pass-2
    sample slid along the light ray -> displaced, stretched, smudged
    shadows. Proof was a shadow-map bbox diff: C's map spans 723 px for
    14.14 world units of platform diagonal (51.2 px/unit, square ortho)
    while the port's spanned 407 px (28.8 px/unit = the window aspect).
    Fix: capture the light VP exactly like the original C example —
    rlGetMatrixModelview()/rlGetMatrixProjection() AFTER BeginMode3D —
    never hand-rolled rm.MatrixOrtho here. Verified by a shader-level
    probe (platform fragments now sample their own depth exactly;
    shadowF 0 on lit faces, 0.75 where the robot self-occludes).
  - BUG B (not a bug, cost an hour): the platform's apparent white
    gradient is the ORIGINAL shader's specular term (pow16, white mix up
    to ~45% near the camera-aligned corner). The C example produces the
    identical ramp — captured its window at the ~3.15 s orbit phase where
    viewD aligns with the light's reflection vector and the same glow
    appears. Not a specular/viewPos bug: viewPos debug output encoded
    correctly once decoded properly (0.05-scalar + 0.5 offset, clamped).
    Lesson: when comparing captures, both binaries must be at the same
    orbit phase — the auto-orbit makes lighting a function of capture
    time.
- Phase 1 (2026-12-02) — shadow rendering closed: the de-risking spike
  (option A) and engine adoption in one milestone, in
  `src/render_shadow.zig` + a fixed-slot shadow term in
  `src/lit_shader.zig`; host example gltf-view.
  - `render_shadow.Pass`: depth-only FBO from the light, raw GLES3 depth
    texture on BOTH platforms (DEPTH_COMPONENT24 is core on WebGL2 and
    GL 3.3 — one path, no renderbuffer fallback dance), and a depth
    shader that keeps the lit shader's alpha-discard (cutoff 0.01).
    `Caster.fromBounds` frames an axis-aligned scene: light at
    target + dir * 2.5*size (dir = TO-light vector, see polarity lesson),
    square ortho with fovy = size * margin (2.0 covers the 0.87*size
    half-diagonal), near/far tightened to l +- half via
    rlSetMatrixProjection. The light VP is captured from the matrices
    BeginMode3D installed, with the projection override applied first —
    the shadowmap session's aspect lesson generalized to ortho.
  - POLARITY gotcha worth keeping: lit_shader's `lightDir` is a to-light
    vector (Phong-style, the tuned three.js comparison), so the light
    camera sits at target + dir*dist and looks back along -dir. The
    first iteration placed it at target - dir*dist; A/B diff showed the
    pass shadowed exactly the LIT faces (lit-side normals point at the
    map's camera, so the map's occluders were the backfaces of lit
    geometry). The diff shape (whole lit regions dark = polarity flip)
    is a fast diagnostic.
  - Spike proof (the roadmap's one wrinkle): with the depth-pass cutoff
    at 0.0 (no discard → transparent canopy texels write depth) the
    diff vs the correct build clusters exactly across the canopies;
    with cutoff 1.1 (everything discarded) the map empties and shadows
    vanish. Transparent texels must discard in the shadow pass, and a
    dappled canopy shadow on the grass is visible in the correct build.
  - Zero-cost off-path: FABULA_SHADOWS=0 skips the pass entirely and
    leaves shadowEnabled = 0 in the fixed-slot uniforms (set once at
    startup with an identity VP). Verified pixel-identical to the
    pre-shadow baseline screenshot apart from the FPS-label rows
    (python pixel diff: only rows 50-61 differ). ReleaseSafe uncapped
    A/B on the iGPU: ~0.40 ms/frame both ways — oscillation noise is
    bigger than the pass cost at this scene size.
  - An FBO failure degrades to shadowless (shadow-boxes' web fallback
    policy) instead of failing the app: Pass.init errors and the
    example clears shadows_enabled.
  - Wasm: same raw-GLES3 depth texture path on WebGL2; bundles rebuilt
    (gltf-view bundle 4553 B html + 771402 B wasm, budget fine).
    Headless verification notes: this chromium's window init FAILS
    under --disable-gpu/--use-gl=swiftshader combos ("GLFW: Failed to
    initialize Window") but works with --use-angle=swiftshader (WebGL
    2.0 context, SwiftShader). The runtime knob is read via
    getenv/Module.ENV, so the page bakes FABULA_SHADOWS=0 by injecting
    Module.ENV (verified: baked page matches the native off screenshot
    to AA noise) — that is the "baked at build time" web knob; minshell
    leaves it unset (shadows on).
  - Cosmetic/anomalous: one run (of ~10 identical) logged a single
    "WebGL: INVALID_ENUM: texParameter" console warning; a byte-equal
    rebuild did not reproduce it and the same four calls replayed in
    plain JS are silent, so it reads as headless-environment timing
    noise — no GL errors follow and rendering is correct. Worth
    rechecking in the raylib-upgrade session if it reappears.
  - Engine/protocol split kept: the per-light cast_shadows flag exists
    engine-side (lighting.Rig.Light, default off per roadmap); no
    render/light cfuns were added — script-visible light control waits
    for the human's protocol sign-off (same policy as camera).
  - Gates: zig build test 205/205 (2 new: caster framing, knob parse),
    fmt clean, ReleaseSafe native, wasm bundles, web screenshots
    verified (shadow-on matches native; baked off matches native off).
- Same-day follow-up (user's Firefox showed no shadows; console cracked it):
  the web shadow pass was broken by a WRONG GL ENUM CONSTANT in
  `src/render_shadow.zig`: `gl_min_filter = 0x2601` (that is GL_LINEAR;
  GL_TEXTURE_MIN_FILTER is 0x2801 — the verified shadowmap example had it
  right; I mistyped the block when copying). Consequences: the texParameter
  call was rejected ("pname: Invalid enum value <0x2601>"), so the depth
  texture stayed mipmap-incomplete; Firefox refuses to sample incomplete
  textures ("TEXTURE_2D at unit 1 is incomplete: bad mipmap dimension or
  format") = no shadows, while ANGLE/SwiftShader sampled it leniently and
  my headless gate kept passing. Fix: correct constant; web screenshots
  re-verified (shadow-on vs Module.ENV-baked off differ; texParameter
  warning gone).
  - Instrument added to gltf-view for exactly this class of bug:
    printf() state lines on stdout/web-console ("shadows on/off", depth
    map health) and FABULA_SHADOWDBG=1, which draws the depth map as a
    corner overlay. The overlay renders on desktop GL; on web it does
    not draw (raylib's ES2 quad path hits the known
    vertexAttribPointer/enableVertexAttribArray INVALID_VALUE noise and
    the quad is dropped) — on web, read the console lines instead.
    `Pass.readCenter` samples the map center raw (desktop: 0.4972 —
    geometry, healthy; empty map would read 1.0); web rejects the
    DEPTH_COMPONENT readback, so it returns -1 and the example prints
    "readback unsupported" (also needs glReadBuffer(GL_NONE) inside the
    FBO binding or Firefox refuses the whole call).
  - Lesson: Chrome/SwiftShader leniency can falsify a web visual gate;
    Firefox's strict GL warnings were the real oracle. Future web gates
    should include one Firefox console pass (or assert no WebGL
    warnings), not only Chrome/SwiftShader screenshots.
  - Gates: tests green, native off-path still pixel-identical to the
    pre-shadow baseline, wasm bundles rebuilt, web (ANGLE GL hardware
    and SwiftShader) shadow-on vs off verified.
- examples/shadowmap migrated to the engine shadow modules (2026-12-02):
  the hand-rolled depth FBO, raw GLES3 depth texture, PCF shader and
  BeginMode3D VP capture are gone — render_shadow.Pass owns the pass
  and lit_shader's fixed-slot shadow term owns the compare. What
  carried over: the platform+cube+robot.glb scene, arrow-key light
  control (travel direction inverted into the engine's to-light
  convention), the robot texcoord VBO fixup (the engine's own depth
  shader needs the same texcoords), engine camera, render/stats, and
  the FABULA_SHADOWS=0 / FABULA_SHOT knobs.
  Trade-off accepted by the migration: the raylib example's 9-tap PCF
  and specular gradient do not carry over — the engine lit shader
  compares single-tap with a slope-scaled 0.4 attenuation and no
  specular; that is now the engine default lighting identity.
  Verified: native screenshot (robot+cube shadows), FABULA_SHADOWS=0
  differs, wasm bundle in headless Chromium (ANGLE hardware) with
  console state lines and no new GL errors beyond the known ES2 noise.
- Fix (user-reported, shadowmap migration): arrow-key light movement was
  broken in both builds — shadowPass uploaded the shadow uniforms only
  once (a set-once latch valid for static lights like gltf-view), so
  the lit shader kept the first frame's lightVP while the depth map
  re-rasterized from the moved light; the compare matrix disagreed with
  the raster and shadows broke the moment the light moved. Rule for the
  engine render system: shadow uniform uploads are per-frame whenever
  the light is not static; the set-once pattern is for static rigs.
  Verified with a temporary auto-sweep build: two captures at different
  phases show the robot/cube shadows tracking the light direction
  (frame diff 16k px); sweep reverted after the experiment.
- Same example (user-reported): holding an arrow key barely moved the
  light. The old accumulate-then-clamp control saturated travel.x/z at
  +-0.6 inside ~0.2 s = a ~12° arc total. Arrow keys now drive a
  spherical control — azimuth spins unbounded (1.5 rad/s), elevation
  tilts (0.8 rad/s, clamped 0.25..1.35) — so holding rotates the light
  a full circle. Verified with a temporary continuous-spin capture:
  shadows sweep around the platform across frames.
- Shadowmap movement parity (user-reported): the spherical spin model
  rotated ~100x faster than the original (129° vs ~12° per 1.5 s hold)
  and UP/DOWN tilted elevation instead of sliding on z. Restored the
  original control exactly: accumulate travel x/z at 3/s with the +-0.6
  clamps, normalize, invert to the engine's to-light vector. Verified
  against the pre-migration build with injected XTEST key presses
  (python-xlib): same swing per second, same direction; baseline built
  from a git worktree at the pre-migration commit.
- Tone parity round on the shadowmap example (user feedback: warmer
  original, then too bright shadow tone wanted darker, then metal
  missing). Three fixed-slot additions to lit_shader, matching the
  shadow term's established pattern (always-present uniforms, no
  recompiles, off by default so other consumers stay byte-identical —
  verified vs prior screenshots):
  - gammaEnabled: output pow(1/2.2), the raylib-example look; shadowmap
    opts in.
  - shadowStrength: shadow attenuation, default 0.4; shadowmap sets
    0.25 ("a bit darker").
  - specEnabled + viewPos: the example's specular term (metal glints on
    the robot; kept unshadowed like the original, where glints survive
    in shadow). Camera position uploads per frame while enabled.
- examples/shadow-boxes migrated to the engine shadow primitives
  (user challenge: wonky shadows even pre-PR). The hand-rolled
  FBO + raw-GL spot shader is gone; render_shadow.Pass + lit_shader's
  shadow term own it now. The spot cone became a sweeping directional
  caster (the engine shader has no spot slot yet); light tuning per
  user asks: ambient 0.018-0.025 (near black), warm light intensity
  1.9/1.6/1.2, sweep speed restored to the old demo's 0.55 rad/s (the
  0.25 start read as a slow global "brighter and brighter" drift).
  Diagnostics earned (worth keeping):
  - The CPU consistency probe MUST use the column-major acting element
    (i,j) = stored m[j*4+i]; my transposed probe produced garbage that
    sent the session down a stale-map goose chase. Probe results with
    the correct math: raster projection = our ortho exactly
    (m10=-0.071, m14=-2.5), box top sc.z 0.357 vs stored 0.3568
    (self-consistent = lit), ground center sc.z 0.583 vs stored 0.376
    (occluder = box) — shadows render correctly; at 51° elevation they
    are short (0.8x box height) and often hidden behind the box stacks,
    which made phases look shadowless.
  - printf under output redirection is block-buffered; debug probes
    during headless runs need stdbuf -o0 or stderr.
  - scripts/wasm: -M module names are per-compilation global; declaring
    -Mraymath once per build-obj (root and render_shadow share it via
    --dep).
  FABULA_SHADOWDBG depth-map overlay ported here from gltf-view.
- Session revert point (user request, before starting a fresh context):
  HEAD rewound to 40edda7e (shadow-boxes on the engine pass, directional
  caster + sweeping light). The uncommitted spot-caster debugging spiral
  was discarded; its committed state survives on branch
  `spot-caster-wip` (d5fc5e6b: Caster.fromSpot perspective projection +
  lit_shader spot term + specEnabled declaration + shadow-boxes spot
  demo). Handoff for the next session on the spot work:
  - TWO REAL BUGS were found and validated, NOT yet in main: (1)
    `Pass.begin` must call rlEnableDepthTest() — the 2D path leaves
    depth testing off between frames, so the depth pass rasterized
    last-draw-wins garbage (probe: DEPTH_TEST=0 during pass 1) and the
    map disagreed with the compare; (2) `Caster.fromSpot` far must
    exceed the lit range generously (range*2) — at range*1.2 the map's
    ground portion clipped (white hole in the map dump beyond far).
  - The rest of the spiral was instrument noise: a CPU consistency
    probe MUST use the column-major acting element (i,j) = m[j*4+i]
    (the transposed variant produced garbage that faked a stale-map
    diagnosis); debugRow had a buffer-size bug (128 floats into [16]);
    printf under redirection is block-buffered (use stdbuf -o0).
  - Visual target for shadow-boxes per the user: baseline
    (pre-migration) look — near-black room, faint cool moonlight fill,
    ONE warm spot pool with distance falloff + real shadows. The old
    demo's shader wrote lit without material albedo; engine shader
    multiplies albedo, so match with bright ground material.
  - Open engine question from the spiral: whether ortho maps in
    gltf-view/shadowmap are also intermittently depth-test-off (the
    fix belongs in Pass.begin either way).
- Spot-caster resumed from handoff (2026-12-02, user-driven): the
  validated spot work merged (Caster.kind perspective + fromSpot,
  lit_shader spot term + setSpot) ALONG WITH the handoff's two fixes
  (Pass.begin rlEnableDepthTest; fromSpot far = range*2, test updated).
  shadow-boxes reworked: dark room + faint moonlight fill + ONE warm
  spot (baseline path/cone/intensity), spot caster + per-frame
  setShadow/setShadowStrength (setShadow resets the strength slot every
  call), bias 0.0009 for the perspective map.
  - User-flagged "shadow clips another object" (polygonal cutouts on
    box faces facing away from the bulb): the engine's shadow term
    multiplied the WHOLE lit sum with the spot's depth map, so the
    faint moonlight fill got shadowed by the spot's frustum garbage.
    BASELINE RULE now in the shader: with the spot as caster, the
    shadow multiplies only the spot contribution; the directional fill
    is unshadowed (the one caster slot can own only one light). Slope
    bias uses the caster's own angle (casterNdl) instead of the
    directional's. Directional-caster rigs (gltf-view/shadowmap) keep
    their exact compare.
  - User-flagged "spot smaller than in main" + "shadow area smaller
    than the visible area". ROOT CAUSE IN THE BASELINE ITSELF: its
    cone edges are @cos(DEGREES) — cos(18 rad)=0.6603, cos(21.8 rad) =
    -0.9862 (proven by glGetUniformfv readback: the running baseline's
    spotAngles are (0.6603, -0.9862)) — the cone never cuts, so the
    approved "wide soft pool" is a near-omni light with radial falloff.
    My degreesToRadians(18/21.8) narrow cone was mathematically
    CORRECT but the wrong look. The example now uploads the baseline's
    effective edges (kept deliberately, with a comment) + range 24:
    pixel-identical to the baseline at a fixed sweep phase (maxdiff 0,
    zero differing px). Shadow map frustum widened to 90 deg so most
    of the wide pool gets real shadows; beyond the frustum the compare
    is out of the map region (shadowless there, same as baseline's
    inside-bounds rule) — that is also the honest answer to "objects
    at the extreme opposite don't cast shadow": rays reaching the pool
    are all inside the frustum, so nothing outside can shade it.
  - Bulb marker added to the demo (wire ball at the bulb + aim line to
    the target, user request) — it became the key instrument: it pins
    the bulb position the CPU is actually driving.
  - Latent NaN hazard fixed in lit_shader: setConfig zeroed the point
    slots but never pointRange; a fragment exactly at pointPos
    evaluates 0/0 -> NaN into lit for every consumer. setConfig now
    uploads pointRange=1000 with the zeroed colors.
  - Debug lessons: GetShaderLocation returns the RAW GL uniform
    location (glGetUniformfv(program, loc, data) reads it directly);
    my earlier Shader.locs[slot] indexing was nonsense (printed -1s
    and cost an hour). Perl single-line subs with inline comments
    swallowed following code (`// ...);` ate a paren) — use whole-line
    patterns and always verify the binary timestamp before capturing;
    the 'tone parity maxdiff 5px' claim earlier in this session was
    bogus (relative ./zig-out after cd ran the baseline binary twice).
  - Gates: zig build test, fmt, ReleaseSafe native, scripts/wasm
    bundles, web console pass (WebGL2/ESSL 3.0 init, no GL error
    lines). Headless still can't screenshot the canvas (environment
    noise, recorded before); visual native verification via
    FABULA_SHOT captures.
- Follow-up (user-flagged, "shadows behind the bulb are cut off"):
  with the near-omni pool, a 120 deg frustum aimed at the origin left
  the ground strip behind the bulb outside the map (shadow compare
  out of bounds -> shadowless, visible as a straight cut). The demo
  now aims the raster camera STRAIGHT DOWN at the bulb's ground point
  with 150 deg (fromSpot(sp, {sp.x,0,sp.z}, 150, 24)): the whole 30x30
  plane stays inside the compare's bounds for any bulb position, and
  the light uniforms are untouched, so the pool tone is unchanged.
  Verified top-down (orbit.pitch=1.29 in the demo; the user asked for
  the top camera) at frames 300/540/780: no straight cuts, shadows
  taper to the plane edges, no acne at the fringes. Same single-map
  idea to keep when a game scene needs full coverage: aim down, not
  along the light axis, whenever the approved look is omni-ish.
- Bench rerun with light/shadow columns (user request, addendum-3
  method: two frame counts 1000/3000, linear fit, 2 reps, uncapped,
  iGPU Mesa RPL-S; runs exit via FABULA_SHOT=<n> so frame counts are
  exact; startup column = intercept):
  config                        ms/frame  rep2   startup
  input-demo (baseline)           0.299   0.309   0.5s
  gltf-view  shadows=off          0.550   0.554   0.7s
  gltf-view  shadows=on           0.707   0.686   0.8s
  shadowmap  shadows=off          0.378   0.378   0.5s
  shadowmap  shadows=on           0.437   0.453   0.6s
  shadow-boxes shadows=off        0.553   0.536   0.7s
  shadow-boxes shadows=on         0.664   0.677   0.8s
  batch-view lights=0             0.882   0.901   1.0s
  batch-view lights=2             0.931   0.940   1.0s
  batch-view lights=4             0.910   0.894   1.0s
  Columns: the shadow pass (same scene on - off) costs +0.06 ms/frame
  (robot demo, 1024^2 + 2 objects) to +0.16 ms (gltf-view full scene,
  33 meshes + tree canopies); the shadow-boxes spot rig +0.11-0.14 ms
  (12 boxes + the spot compare). Moving point lights remain within
  noise (+0.03-0.05 ms at 2-4 orbiting lights; rep2 crosses 0) — the
  fixed-slot design keeps dynamic lights effectively free. At the
  60-fps cap all configs still sit under 1 ms/frame of a 16.7 ms
  budget; the light budget policy (one caster + 4 non-shadow lights)
  holds with the spot caster included.
- Bench table in the user's 3-state form (no light+no shadow / light
  +no shadow / light+shadow, iGPU, 2 reps): lighting is indistinguishable
  from unlit in every scene (<=4% = noise), the shadow pass costs
  ~20-25% of frame time: shadow-boxes 1779-1835 fps -> 1481/1475,
  shadowmap 2646/2618 -> 2217/2232, gltf-view 1815/1795 -> 1439/1429.
  batch-view (no caster) flat at ~1110 fps across all three states.
  FABULA_UNLIT knob added to shadowmap and shadow-boxes (gltf-view and
  batch-view already had it) so every scene can render all three
  states.
- Follow-up fix (user-flagged: "you removed the shadow cast
  altogether"): the straight-down map camera is PARALLEL to world up,
  so raymath's look-at degenerates (cross(up, dir) ~ 0, zero basis
  vector) and the compare dissolved to one constant texel -> zero
  shadows everywhere. Pass.begin now falls back to up=(0,0,-1) when
  the view is within ~10 deg of vertical. Verified by the same phase
  capture: shadowed-vs-shadowless pixel diff went from 0 to 27k px,
  and the top-view sweep shows shadows tapering to every edge with no
  frustum cuts.
- Decision (user, 2026-12-02): the example-level render boilerplate
  (shadow pass orchestration, shader swaps, per-frame uniform uploads,
  sampler binding) stays as-is for the remaining Phase 2+ demos and
  gets tidied into a single engine renderer module (owning Pass +
  lit_shader + stats; scenes declare rigs, never touch materials or
  locations) right BEFORE the Janet integration — the Janet cfuns
  must wrap that renderer, not the raw pass dance, to keep the
  protocol's render/ surface small.
- Phase 2 session 1 (2026-12-03) — Jolt engine seam + Hello World port
  (native + wasm).
  - `src/physics.zig`: the engine physics seam (pure Zig, imports zjolt
    + ecs only). Jolt init pinned to `num_threads = 0` (no worker
    threads; jobs execute on the calling thread during barrier Wait —
    sequential and deterministic, and Jolt's JPH_CPU_WASM path ignores
    thread counts entirely when built without pthreads, so no pthread
    dependency on web). Two-layer rig (non-moving/moving object layers
    1:1 with broad-phase layers, filters mirroring Jolt's Hello World
    Layers.h). `World`: create/destroy, gravity, addBody over a Shape
    union (box half-extents/sphere/cylinder/capsule), removeBody,
    setLinearVelocity, step; `spawnLinked(store, origin, desc)` adds a
    rigid body plus an ECS entity and keeps the link — `sync()` writes
    body pos/quat back into store transforms (entity<->body sync).
    ecs.zig types are re-exported from physics.zig so consumers never
    root a second ecs module (same "one module per file" collision rule
    as raylib_h). Tests: layer filter matrix; drop-a-box-onto-floor
    through 120 fixed steps with store-sync assertions.
  - `examples/physics-shapes`: port of Jolt's official HelloWorld.cpp
    (CC0) — floor, velocity drop — extended with the pyramid layout
    from the performance test's PyramidScene.h (6-high, 1 m boxes) and
    a capsule + cylinder drop. Bodies render via raylib primitives:
    per body a column-major matrix from the synced ECS transform is
    pushed with rlPushMatrix/rlMultMatrixf and the shape primitive
    draws at the local origin. Right-click spawns a ball from the
    camera with velocity toward the pyramid (repeatable Hello World
    velocity demo). Fixed-timestep accumulator (1/60, max 5 catch-up
    steps, skipped while hidden) per architecture.md. render/stats
    adapter, FABULA_SHOT/FABULA_MAXFPS/FABULA_STATS knobs. Native
    ReleaseSafe gate screenshot verified; uncapped numbers available
    via FABULA_MAXFPS=0 for a later bench.
  - **em_alloc must guarantee 16-byte alignment on every allocation**.
    dlmalloc's malloc/realloc guarantee only 8, but zphysicsRealloc
    slices old memory as [*]align(16) (rvec_align) and safe-mode
    @alignCast panics ("incorrectAlignment", stack: BodyManager::Init
    realloc on wasm). Native glibc malloc is 16-aligned, which masked
    it — native tests would never catch this. Fix: emAlloc always
    posix_memalign(max(align, 16)), emRemap declines growth (realloc's
    result alignment is unguaranteed; the Allocator copy path is
    aligned via posix_memalign), shrink stays in place. posix_memalign
    for >16 was already needed by Jolt's cache-line free lists (first
    crash of the session: "zphysics: out of memory" = em_alloc
    returning null for a 64-byte-aligned request).
  - Wasm joltc build (scripts/wasm): source list mirrors
    vendor/zjolt/build.zig — keep the two in sync with the vendored
    dependency. Lessons earned on emsdk 7.0.1 + clang 24:
    - `-include type_traits`: emsdk 7's libc++ no longer pulls
      <type_traits> out of <utility> (<cmath> neither); Jolt's headers
      assume the transitive include. Non-invasive force-include fixes
      every TU.
    - `-sDEFAULT_TO_CXX` on the link: joltc.a needs libc++; plain emcc
      drivers only pull it for C++ inputs and an .o input is not one.
    - `-sSTACK_SIZE=8388608`: the 64 KB default overflows inside
      ProcessBodyPair during the first collision step ("Stack overflow
      detected" then memory-access OOB). 8 MB matches a native thread
      stack; heap grows to the 16 MB temp allocator on top, fine.
    - zphysics.zig patch (vendored, same pattern as the two existing
      ones): zphysicsFree sliced [0..info.size] with a u48 tracked size
      — u48 as a usize slice bound does not compile on wasm32;
      @intCast to usize. (u48 was chosen to fit x86-64 tracking; the
      cast preserves the exact semantics.)
  - **wasm32 tail-padding ABI drift (open for the character session)**:
    Itanium dsize layout REUSES CharacterBaseSettings' tail padding on
    wasm32 — mUp ends at dsize 60 against a 64-byte C mirror, so
    CharacterSettings fields sit 4 bytes earlier than JPC's header
    mirror (offsetof mGravityFactor 72 vs 76; sizeof mismatch x2).
    Every other JPC mirror passes. Vendored JoltPhysicsC_Extensions.cpp
    now skips those three static asserts under `__wasm32__` with a
    comment; the JPC_Character* API itself still compiles but its
    settings mirrors must be reworked per-ABI before the character
    controller milestone can run on web (native unaffected).
  - Phys-on-wasm probe technique (worth keeping): a physics-only build
    (no raylib) linked by emcc and run in emsdk's node —
    `emcc obj.o joltc.a -sDEFAULT_TO_CXX -sSTACK_SIZE=8388608`; export
    the entry with `@export(&fn, .{ .name = "__main_argc_argv" })`
    (bare `pub export fn` did NOT surface in Module for node); emsdk
    7's run() never auto-calls main, so node must invoke
    __main_argc_argv/_main itself. Probe proves init/world/bodies/
    120 steps/box settled (y=0 on the floor top) — the chain em_alloc
    -> zphysics -> Jolt all works on wasm.
  - Web bundle gate: console-verified (WebGL2 ES 3.0 context, TIMER
    entered, only the known cosmetic ES2 vertexAttribPointer noise);
    new headless-chromium note: this version refuses software WebGL
    fallback without `--enable-unsafe-swiftshader`, and --screenshot
    still never captures an ASYNCIFY canvas frame (black 2.9 KB PNG,
    same environmental flakiness recorded in Phase 1) — the console
    pass plus the node probe carries the gate; real-browser visual
    confirmation pending for the human as usual.
  - Phys bundle ~5.14 MB wasm (of the 20 MiB binary budget; emcc -Os objects +
    ASYNCIFY). Jolt compile is one-time cached under
    zig-out/web/tmp/jolt/joltc.a.
  - Gates: zig build test green (includes the physics suite), ReleaseSafe
    native (pre-existing LLD libGL/libX11 archive-member warnings on all
    examples, exit 0), scripts/wasm green, native screenshot verified.
- Follow-up (user request): the physics-shapes ball launcher now aims
  where the cursor points — rl.GetScreenToWorldRay (this raylib has no
  GetMouseRay) unprojects the mouse, the ray intersects the floor plane
  y=0 as the target (above the horizon aims 30 m along the ray), and
  the ball spawns from the camera with velocity toward that target.
  Gates re-run green (tests, ReleaseSafe, wasm bundle).
- Follow-up (user report, cylinder "strange when shot"): DrawCylinder
  anchors at its BASE and grows upward, while the physics cylinder is
  centered on the body origin — the visual sat half a height above the
  physics shape and detached completely once it tumbled. It now draws
  from local y = -half_height. Contours added for the round shapes
  (DrawSphereWires/DrawCapsuleWires/DrawCylinderWires; boxes already
  had wires) — same pushed matrix, darker shade of each fill color.
  Gates re-run green (tests, ReleaseSafe, wasm).
- Follow-up (user request): shooting moved to left-click with the shot
  raised from 30 to 45 m/s; right-drag now orbits the camera (the two
  mouse buttons swapped). Gates re-run green.
- Follow-up (user-measured wasm fps drop, same in real Chrome and
  Firefox): the physics bundle's cost profile — probes first:
  - Physics is NOT the bottleneck. node probe of the full demo scene:
    91-body pyramid settling ~0.1 ms/step on wasm (ReleaseSafe, no
    ASYNCIFY), ~0 once asleep (bodies go to sleep).
  - ASYNCIFY costs 6x: the same probe with -sASYNCIFY runs the 600
    settling steps in 353 ms vs 59 ms without. The instrument covers
    the whole bundle, and the raylib sync loop additionally pays a
    full stack unwind/rewind every frame: WindowShouldClose() calls
    emscripten_sleep(12) (the only sleep site in our raylib web
    objects, vendor/raylib/src/platforms/rcore_web.c:180).
  - Fix: scripts/wasm physics bundle drops -sASYNCIFY (BUNDLE_NO_ASYNC)
    and the example restructures to the raylib-recommended web pattern:
    native keeps the synchronous while(!WindowShouldClose()); web runs
    one frame per emscripten_set_main_loop(&frameStep, 0, 1) callback
    (rAF); one frameStep body shared by both paths (module-level Frame
    state), callconv(.c) frame can't try (catch @panic on infallible
    demo ops). callMain's implicit exit keeps the runtime alive with
    EXIT_RUNTIME unset, so the loop survives. run() never returns on
    web; teardown defers are native-only. Bundle 5.14 MB -> 1.52 MB
    with the instrument gone.
  - Other bundles keep the sync loop + ASYNCIFY: they were
    user-verified at the rAF cap in real browsers, so the change is
    scoped where it measurably hurt. If a future engine-wide loop
    policy lands, emscripten_set_main_loop is the direction (would
    also remove the asm.js-free ASYNCIFY link overhead everywhere).
  - Web verification note: chromium on this box stopped launching
    mid-session (SIGKILL at startup even for a trivial page — same
    console pipeline that worked earlier); native gates re-verified,
    wasm bundle rebuilt. The user re-verifies fps in real browsers.
- Fix (user report: only shot balls visible on the rAF web build): the
  main-loop rewrite left TWO state bugs — (1) run() assigned
  frame_state twice; the second reinitialization reset the scene list
  to empty, so everything appended at init vanished from the draw list
  while balls spawned later rendered; (2) the Frame was built by
  copying the local Store BY VALUE, whose copied map/list pointers and
  lengths went stale the moment spawnLinked appended (sync/render read
  a fossil store — transform .? panics on native). Fix: frame_state is
  a heap-allocated *Frame created once; the store is constructed in
  place on the heap so nothing ever copies live-owning state; native
  teardown frees world/store/scene/frame explicitly. Lesson repeated
  from batch-view: never copy structs with owning pointers; and CHECK
  the screenshot pixels, not its byte diff — the empty-scene gate
  passed byte-diff by luck.
- Bench addendum (user request): physics-shapes iGPU vs RTX 4080,
  uncapped, native ReleaseSafe, 2x linear fit over 1000/3000-frame
  FABULA_SHOT exits: iGPU 0.533/0.555 ms/frame (~1800 fps), RTX 4080
  0.403/0.447 (~2300 fps); startup 0.14-0.25 s. Both sit near the
  CPU-submission floor on par with the other demos (input-demo 0.31,
  shadowmap 0.45, shadow-boxes 0.55, gltf-view 0.59, batch-view 0.88
  on the same iGPU); the GPU delta is driver overhead, physics is
  amortized ~1 step per 130 uncapped frames. Caveat: uncapped makes
  the fixed 1/60 sim slow-motion (sim ~1.5 s at the 3000-frame exit),
  so this measures the render path, not worst-case contact load.
- Phase 2 session 2 (2026-12-03) — engine raycast (the phys/raycast
  seam) + determinism notes; cfuns stay deferred to the Janet layer
  (same policy as camera).
  - `src/physics.zig`: `World.raycast(from, to)` — narrow-phase
    `NarrowPhaseQuery.castRay` (the locked query variant; queries run
    outside the update loop, safe between steps) returning first hit as
    `RaycastHit { body, pos, normal, fraction }` with pos =
    from + dir*fraction. The normal needs the body: BodyLockRead over
    the hit body, then Body::GetWorldSpaceSurfaceNormal math replicated
    Zig-side (zjolt does not wrap that fn) — local point is
    center-of-mass-relative (Body.position IS the COM world position)
    rotated back by the body quaternion, shape normal rotated back to
    world and normalized; quat helpers (Jolt convention x,y,z,w) live in
    physics.zig. Tests: sphere-top first hit (fraction 0.3, pos, +Y
    normal), floor hit past the sphere, upward miss.
  - `examples/physics-shapes`: left-click now aims through the physics
    world — GetScreenToWorldRay's ray (200 m) goes to World.raycast;
    hit.pos becomes the launch target and a magenta wire marker is
    drawn at the aim point; no-hit fallback unchanged (floor-plane
    intersection, 30 m above horizon). Native printf per click proves
    the chain end to end: box-top hit (normal +Y) and floor hit (y=0)
    via python-xlib XTEST clicks. Screenshot shows the aim markers and
    both spawned balls (97 bodies).
  - i3/Xlib gotcha worth keeping: translate_coords(root) returned a
    NEGATED position for the GLFW window (-800,-500 vs i3's rect
    798,498); click-verification scripts should take window geometry
    from `i3-msg -t get_tree`.
  - Determinism notes documented in architecture.md (Game loop
    section): single-threaded Jolt, fixed 1/60 + max-5 catch-up, excess
    delta dropped, hidden-window skip, queries outside the step loop.
  - `zig build test` flaked once into a silent exit-1 run during
    development (no failure text); not reproducible in 20+ runs after.
    Note: the build runner always prints a `failed command:` stderr
    line in GREEN runs too (present on main) — it is noise; the real
    failure signal is exit code 1 with
    "error: the following build command failed".
  - Gates: zig build test 209/209 (raycast suite included), fmt clean,
    ReleaseSafe native + FABULA_SHOT verified, scripts/wasm green
    (physics bundle ~1.5 MB, raycast rides in-bundle), headless
    Chromium console pass over http:// (file:// CORS blocks the wasm
    fetch — serve the bundle): raylib init + WebGL2 device + loop
    frames with only the known cosmetic ES2 vertexAttribPointer noise;
    chromium launched again this session (last session's SIGKILL
    mystery gone). Web raycast mirror note: zphysics.zig's comptime
    size/offset asserts for the RayCast/RRayCast/RayCastResult mirrors
    run during the wasm bundle compile, so the wasm32 layout is proven
    by building, and the same bundle ships the raycast.
- Phase 2 session 3 (2026-12-03) — character controller; Phase 2
  checklist complete.
  - wasm32 CharacterSettings mirror rework (unblocks the character on
    web): ground truth probed by compiling the vendored Jolt headers
    with the emcc flags (C++) and printing offsetof/sizeof — on wasm32
    the Itanium ABI starts the derived fields INSIDE
    CharacterBaseSettings' tail padding (dsize 60, layer@60/mass@64/...
    vs the native 64/68/...): the C header mirror (align-16 base) cannot
    express that, so the zphysics.zig mirrors were reworked to INLINE the
    base fields — one field list lands at the correct offsets on BOTH
    ABIs automatically (pointer size picks them). Runtime offsets are
    now asserted per ABI against the probed constants (native
    CharacterSettings 64/68/72/76, sizeof 96; wasm32 60/64/68/72/76,
    sizeof 80; VirtualSettings sizeof 160 both). JoltPhysicsC_Extensions
    re-enabled the per-ABI runtime asserts the same way (probed
    constants under __wasm32__, mirror asserts otherwise).
  - LATENT NATIVE BUG found via the probe: the old VirtualSettings
    mirror was missing Jolt 5.x's CharacterID field, so mass/max_strength
    offsets were wrong even on native (mirror 64 vs runtime 68) — nobody
    had written mass before, so it stayed silent. The rework fixes all
    ABIs.
  - RefConst refcount pitfall (cost the session's first segfault):
    `settings.shape = shape` through the mirror BYPASSES Jolt's RefConst
    AddRef, so releasing the settings object after CharacterVirtual
    creation freed the shape under the character (crash signature: segv
    at inShape->GetCenterOfMass in CharacterVirtual.h:659, at exactly the
    shape address). Engine fix: shape.addRef() before the mirror
    assignment so the settings object owns its own reference; deleting
    it then balances. Diagnostic value: the segfault address EQUALING a
    just-freed object's address = page unmapped = refcount bug, not a
    layout bug.
  - `src/physics.zig`: CharacterDesc/Character (Jolt CharacterVirtual
    wrapped): spawnCharacter links an ECS entity; update(dt) integrates
    gravity (CharacterVirtual::Update does NOT — caller-owned in Jolt's
    sample convention) with the ground-cancel rule: when grounded and
    moving into the ground, the gravity-axis velocity is replaced by the
    ground velocity (elevators/moving floors ride), otherwise v += g·dt.
    pos/setPos/velocity/setVelocity/groundState/isOnGround/syncEntity;
    World owns the characters list (destroy/remove), syncCharacters
    mirrors positions into the store. No body in the world (inner body
    shape left unset).
  - Demo (examples/physics-shapes): playable capsule (WASD/arrows
    camera-relative, Space jump, camera orbits the player) + static
    arena, reshaped by the user: pyramid open west (shove freely, 4 kg
    crates), a LOW wall (6x2x0.6 m) fences the north, and INVERTED
    ramps close to the spawn east of it rising WESTWARD toward the
    pyramid — the walkable one is 20 deg (climbs from its east low
    end), the steep one 60 deg and gets refused. BodyDesc gained
    optional rot (quaternion, static-only usage in the demo) for the
    tilted ramps and optional mass.
  - PUSH INVESTIGATION (user report "char doesn't move anything"):
    CharacterVirtual's impulse path (HandleContact → AddImpulse clamped
    by max_strength·dt) works — the pyramid boxes were just 1000 kg
    each (Jolt default density 1000 kg/m³; friction of one box ≈ 5.9 kN
    vs the character's 100 N push). BodyDesc gained optional mass
    (override via calc_inertia); demo crates 4 kg, character
    max_strength 300 N: the character now pushes the pyramid around
    (verified: XTEST-drive into the pyramid deforms it; probe shows a
    crate pushed at ~0.9 wall-speed). Mass default 0 keeps Jolt density
    for future real-scale assets.
  - Arena probes (physics-only, native): a finite wall holds face-on,
    velocity projection slides along it and releases at a corner end
    (the reason walls that must HOLD need returns or a pen); inverted
    ramps re-probed after the reshuffle: -20 deg climbs (walks off the
    west top airborne at y≈2.4), -60 deg refused (max-y stays 0.8 at
    the base, max_slope 50); the low north wall holds walking north
    (stops at face minus capsule radius). CharacterVirtual semantics
    worth keeping: on_steep_ground is the standing-on-too-steep state;
    walking up steep slopes is refused while standing/sliding on them
    is allowed.
    CharacterVirtual semantics worth keeping: on_steep_ground is the
    standing-on-too-steep state; walking up steep slopes is refused
    while standing/sliding on them is allowed.
  - Follow-up (user: "capsule rotates too much when hit"): Jolt's
    default angular damping is 0.05, so struck props tumble for many
    seconds (~5-9 rad/s at t=4 s in the probe; friction keeps feeding
    them). BodyDesc gained optional angular_damping (engine default
    keeps Jolt's 0.05); the gallery capsule/cylinder get 1.0 and calm
    in ~2 s in the same probe. Balls keep the default so they roll.
  - Follow-up (user: pyramid vibrates under the player): intended
    physics — the standing weight is applied per step as a gravity
    impulse to the body underfoot, and 70 kg on a stack of 4 kg crates
    makes the pile breathe. Jitter probe (char standing on the settled
    pyramid, 3 s of y range): char 70 / crates 4 = 4.6 cm; char 20 /
    crates 4 = 2.1 mm; char 70 / crates 20 = 1.8 mm. Demo fix: the
    character spawns with mass 20 (pushing is max_strength-governed, so
    shovability is unchanged); heavier crates were rejected — they would
    out-friction the 300 N shove on the base rows.
  - Follow-up (user: "the ramps don't work at all"): they didn't — the
    INVERTED ramp layout put a 2.9 m cliff on the spawn side, and the
    initial camera yaw (0.7 rad) skewed camera-relative walking ~40
    degrees off the world axes, so straight-key paths missed the low
    ends by meters (the probes walked along the ramp axis, hiding it).
    Fix: initial camera yaw = pi/2 (facing the pyramid, so W=west to
    the pyramid, S=east onto the ramp low ends, A/D north/south) and
    ramps un-inverted (rise east, low ends 2.5 m from the spawn).
    End-to-end XTEST verification: FABULA_STATS now prints the char
    pos; driving S shows x 5.0 y 0.80 -> 8.12/1.02 -> 11.65/2.31 ->
    over the top. Lesson: layout probes must drive the same
    camera-relative input the demo uses, not axis-aligned velocities.
  - Follow-up (user: collision misaligned with the drawn ramp): ROOT
    CAUSE found and fixed — ecs.toMat emitted ROW-major storage while
    rlMultMatrixf consumes COLUMN-major, so every pushed body transform
    applied the TRANSPOSED rotation (tilt inverted, translation fine).
    Invisible forever: tumbling PRIMITIVE shapes are symmetric and have
    no chirality; a tilted ramp is the first shape that exposes the
    sign. Probe quantified both sides (raycast-down plane vs toMat-
    transformed top-face corners): physics rose east, draw rose west,
    6 cm apart. Fix: toMat emits true column-major; the toMat 90-degree
    test now asserts the transformed basis explicitly (X->+Y; a
    transposed slip maps X->-Y and fails) — the test previously passed
    under BOTH conventions. Note: raymath Matrix is row-major and
    rlMultMatrixf column-major; mixing them transposes. Third time this
    convention trap surfaced (row-major hand-roll -> transposed light
    VP; debugRow; now toMat).
  - Gates: zig build test 210/210 (character suite included), fmt clean,
    ReleaseSafe native (FABULA_SHOT + XTEST walk/jump/push verified),
    scripts/wasm green — the per-ABI mirror asserts compile into the
    wasm bundle (physics bundle ~1.59 MB), headless Chromium console
    pass (WebGL2 init, rAF loop, no GL errors). Real-browser visual
    confirmation pending for the human as usual.

- Phase 3 session 1 (2026-12-03) — navmesh bake + Detour path query
  milestone (deliverable 1 of the user-shaped Phase 3: sample with
  agents moving and avoiding obstacles; deliverable 2 — static physics
  geometry as baked obstacles with dynamic pushables excluded from the
  bake — is the next session).
  - `src/nav.zig`: engine nav seam over vendored zrecast. `Nav.bake`
    takes an indexed triangle soup (Y up) + agent dims (radius 0.4,
    height 1.8, climb 0.4, slope 50 defaults; cell size = radius/2),
    installs zrecast's allocator seam for the bake window and RE-INSTALLS
    it around destroy — Detour frees its create-time allocations through
    the installed allocator, so reset-before-destroy crashed glibc
    (double free) in all four tests until the window covered both ends.
    `findPath(from, to, out)` is buffer-based (no per-frame allocation:
    caller-owned waypoint slice over a fixed corridor+corners stack),
    returns null when either endpoint is off-mesh, `.partial` when the
    goal is unreachable (agent walks to the closest reachable point and
    re-plans — zrecast's partial-is-a-result ruling). `randomPoint` via
    Detour's findRandomPoint with an owned xorshift source
    (`random_source.Source` must live at a stable address; init() binds
    the state pointer).
  - Tests (4): path detours a wall (no waypoint inside the eroded
    footprint, swing past the wall ends, non-partial), a 4 m pit yields
    a partial path confined to the start island, off-mesh goal ->
    null, random point on the mesh (y quantizes one cell_height above
    the floor, so <= 0.15, not == 0).
  - Host example: `examples/nav-agents` (native + wasm). The level is
    ONE triangle soup (floor + two doorway walls + pillars via
    `nav.geometry.appendPlane/appendBox`) feeding both the bake and the
    draw pass — the sample's point is that agents plan through exactly
    the geometry they see. Six colored agents wander (findRandomPoint
    goal -> findPath corners -> arrive -> re-goal); left-click sends all
    agents to the picked floor point; path polylines + goal spheres
    drawn; orbit camera right-drag. Verified FABULA_SHOT (agents around
    the doorway walls). No physics: dynamic bodies never enter the
    bake by design; pushing interactions land next session.
  - Wasm bake findings: zrecast FFI units minus tilecache/crowd/
    steering/corridor/abi (abi's static_asserts assume 64-bit pointers;
    unused externs emit no undefined symbols) -> nav bundle 245 KB wasm.
    `scripts/wasm` grew the zrecast compile (flags mirror
    vendor/zrecast/build.zig ReleaseSafe: NDEBUG, -fno-exceptions)
    plus `$TMP/zrecast_options.zig` (version must match
    vendor/zrecast/build.zig.zon) and the build-obj dep order
    (--dep lines attach to the NEXT -M, root first). The example needs
    rmodels.o in the emcc link (DrawCube/Cylinder/Grid live there).
    Engine modules must not call std.log on the wasm32-freestanding
    target: the default logger pulls std.debug -> Io.Threaded -> posix
    (IOV_MAX/getrandom) and fails to compile even when only warn() is
    referenced. lighting.zig's pattern holds — warnings travel as data:
    `Nav.bake` grew a `log_out` out-param carrying Recast's failure
    log; the host example prints it via printf and panics.
  - Environment note: `zig build test` now prints "failed command: test
    ... --listen=-" lines while exiting 0 with all 214 tests passing —
    reproduced at HEAD without my changes (stash-verified) — Janet's
    eval-error prints to the IPC stream are the suspect. Exit code
    remains the gate.
  - Gates: zig build test 214/214 (4 nav tests included), fmt clean,
    ReleaseSafe native + FABULA_SHOT verified, scripts/wasm green,
    headless Chromium pass over http (WebGL2 init, "PLATFORM: WEB
    Initialized successfully", no uncaught aborts, no GL errors; file://
    CORS blocks wasm fetch — serve the bundle). Real-browser visual
    confirmation pending for the human as usual.

- Follow-up (user: "render the navmesh as debug, toggle it"): the seam
  grew `Nav.debugSurface(allocator)` — the walkable surface read back
  out of the RUNTIME navmesh (tiles -> coarse verts -> convex polys
  fan-triangulated, off-mesh connections skipped, both slices caller-
  freed), not from the bake input, so what it draws is what Detour
  walks. Note the mesh includes wall/table TOPS: they are walkable
  polys even when isolated (recast walks them only via connections) —
  expected. Test added (index bounds, floor-or-top y range, eroded
  margin off the wall sides). The demo uploads it once as a raylib
  Mesh (vertex colors, +Y normals, lifted 2 cm off the floor, 16-bit
  index cap with a printf fallback), draws it behind the level with
  the N key toggle (label shows navmesh: on/off), alpha-120 vertex
  colors blend over the floor. Ownership finding: raylib-owned mesh
  arrays freed with its internal free() on UnloadModel, so they come
  from the em_alloc seam (malloc-family), NOT std.heap.c_allocator —
  which also does not compile on wasm32-freestanding (libc-unsigned
  target; the em_alloc comment's rule generalizes: any raylib-owned
  buffer an example passes to raylib goes through em_alloc). Also
  learned: stdout redirected to a file is fully buffered — printf
  diagnostics vanish from a log read before process exit; wrap runs
  in stdbuf -oL when probing live output. XTEST keyboard injection
  reaches raylib with erratic latency (immediate press+release pairs
  were sometimes dropped; press-and-hold 2.5 s landed) — mouse
  injected reliably; the N toggle verified by prints + screenshots
  (navmesh: on/off, overlay visible/hidden). Gates: green check
  (test + ReleaseSafe native + wasm, nav bundle rebuilt).

- Follow-up (user: "not transparent mesh"): the overlay WAS alpha-blending
  but raylib 6's default MODEL shader re-lights the mesh — measured opaque
  run rendered vertex (170,110,255) as (146,113,215) — so vertex alpha
  never reached the framebuffer as authored and 120-alpha read as a solid
  slab. Fix: the overlay material gets its own unlit vertex-color shader
  (LoadShaderFromMemory; "#version 330" native, "#version 300 es" web,
  mvp + vertexColor only), draw order per the transparency rule: mesh
  drawn LAST inside BeginMode3D, depth-TEST on (walls occlude it) and
  explicit BeginBlendMode(BLEND_ALPHA)/End; vertex color now light cyan
  (120,200,255,120). Floor green reads through; agents/walls crisp.
  Verified native (FABULA_SHOT); gates green (check: test + ReleaseSafe
  + wasm).

- Follow-up (user: "purple transparent, floor visible below it"): the
  cyan iteration exposed the REAL bug behind "not transparent": raylib's
  DrawPlane/Grid/lines/cylinders accumulate into ONE deferred rlgl vertex
  batch while DrawMesh renders IMMEDIATELY — so the plane (and grid) in
  the batch flushed AFTER the overlay and their fragments got depth-
  rejected against the overlay's written depth (mesh y~0.12 vs floor
  y=0): the overlay blended over the cleared sky, never over the floor,
  whatever the shader. Pixel forensics nailed it: mesh-over-sky matched
  (170,110,255)*a + (102,191,255)*(1-a) EXACTLY at every alpha. Fix:
  the overlay draws LAST inside BeginMode3D, preceded by an explicit
  rlDrawRenderBatchActive() — committed buffered geometry, then the
  mesh blends against it; earlier flush probes were invalid because a
  bisect move had accidentally placed the mesh BEFORE the plane.
  Lesson for engine policy: any DrawMesh mixed with immediate-mode
  geometry needs a batch flush at the seam — worth remembering for the
  level mesh import work (Phase 5). Vertex color now (190,110,255,
  alpha 165): purple reads clearly, grid lines show through. Gates:
  green check.

- Phase 3 session 2 (2026-12-03) — nav + physics deliverable (user asked
  to open the PR for deliverable 1 and continue with the next example in
  the same session; PR feat/phase3-navmesh-path-query, second session
  content committed on top).
  - physics.World gained applyImpulse (activate + addImpulse — protocol
    phys/apply-impulse shape) and linearVelocityOf; tested (4 kg crate
    at rest + 4 N*s impulse -> 1 m/s).
  - examples/nav-physics: the level soup is the navmesh source AND the
    static Jolt bodies (floor slab + per-obstacle boxes); dynamic crates
    (0.8 m, 4 kg) are pushable bodies NEVER in the bake; agents are
    CharacterVirtual characters driven along navmesh corners at fixed
    60 Hz steps (accumulator pattern per architecture.md). Path planning
    goes THROUGH crate positions by design: dynamic props are not
    obstacles, walking into one shoves it.
  - Push mechanism: per character per fixed step, a chest-height
    world.raycast (0.75 m reach) probes ahead along the walk direction;
    a crate hit gets setLinearVelocity(along dir, 1.6) with +0.4 y —
    velocity-set chosen over per-step impulses which accumulate
    explosively (60 Hz * delta-v), and it is idempotent per contact.
    Verified with FABULA_PROBE=1 (scripted lane): agent 0 walks
    (-3,0) -> (-9,0) through a crate at (-6,0) pushing it to x=-10.03;
    FABULA_STATS prints agent + crate positions.
  - Session bug (mine): the fixed-step loop was dead in the first run —
    f.accumulator += dt was missing from frameStep, so nothing stepped
    and the probe showed a frozen agent; diagnosed via
    ground/goal/path_len fields in the stats print.
  - Wasm: nav-physics bundle links joltc.a + zrecast.a (1.72 MB wasm,
    budget fine); the zig build-obj needs the JoltC + emsdk sysroot
    -I flags when it imports zjolt for wasm32-freestanding (same as the
    physics-shapes bundle) — without them zphysics.zig's @cImport fails
    with "libc headers not available".
  - Gates: green check (test 43/43 + ReleaseSafe native + wasm),
    headless Chromium console pass (WebGL2 init, PLATFORM: WEB
    Initialized successfully, no uncaught aborts / GL errors),
    FABULA_SHOT verified. Real-browser visual check pending as usual.

- Pre-Phase-4 prep session (2026-12-03, no engine code): the user
  flagged the example scenes' Zig host boilerplate as a game-dev pain
  point. Decision: fold the API cleanup INTO Phase 4 rather than a
  detour before it — window/loop/camera/physics setup is exactly what
  the Janet layer absorbs; Zig-side helpers would be thrown away.
  Deliverables: Phase 4 session plan added to docs/roadmap.md (10
  flex-boundary sessions, session 1 = the human protocol day), and
  docs/protocol-gaps.md — a disposable evidence-backed gap list pulled
  from the examples for that protocol tuning day (camera/ missing
  entirely, no light cfuns, no asset/spawn surface in render/, phys/
  body signature gaps + missing character controller, nav/bake format
  unspecified, game/ loop ownership). Biggest open decision flagged for
  the human: `ent/spawn` archetype semantics, since it gates both the
  spawn surface and Phase 5's level/.

- Phase 4 session 1 — human protocol tuning day (2026-12-03, no engine
  code). The human answered every gap in docs/protocol-gaps.md
  (### decision blocks), citing the feles-tales wrappers as the model.
  Studied them before writing: rapier.builder (props-table -> engine
  objects), scenes.entities/new! (origin-tagged entity maps) and
  app.entities.player create! (glb data + inputs -> composed entity).
  protocol.md rewritten with the signed-off surfaces: camera/ becomes
  a namespace with modes (orbit/first-person/follow), ent/ becomes
  data-first `(ent/new! origin props)` with a per-entity mutable data
  table, phys/ moves to builder-style props tables + a character
  sub-surface, nav/bake! takes mesh handles (high level, per decision)
  and nav/random-point stays engine-side (must lie on the navmesh —
  resolves the human's "pure math fn?" question), render/ grows
  load-gltf + gltf-nodes + light add/remove/set cfuns, game/set-update!
  is the single per-frame hook (raw delta; scene factors untouched),
  `!` suffixes normalized per docs/scripting.md. Mesh physics shape
  dropped (never exercised). Agent fills flagged for veto: mutable
  data table as the entity state answer, bake from mesh handles.
  docs/protocol-gaps.md is consumed; delete when Phase 4 port work
  starts if nothing refers back to it. Gates not run this session —
  docs only.
- Post protocol-day follow-up (2026-12-03): entity state immutability
  clarified — `(ent/data id)` returns one engine-owned mutable bag, but
  values inside stay immutable (Janet structs/tuples, swap-whole like
  an atom; the feles-tales `:data` atom behaved the same). Whole-table
  copies rejected: deep-copy per read would GC-churn the update loop
  against the no-per-frame-allocation policy. Noted in protocol.md
  ent/data.
- Protocol amendment (2026-12-03, user): :mesh body shape re-added to
  phys/body-add! after being dropped earlier the same day. Rationale:
  mesh-based terrain cannot be box-approximated, and Phase 5 Crocotile
  import makes it likely; matches feles-tales static-trimesh!. Scope:
  static-only (Jolt MeshShape); dynamic mesh props get a convex hull
  shape instead; implemented only when the first mesh-terrain level
  needs it, protocol entry carries that caveat.
- Entity state direction (2026-12-03, user): focus on performance and
  event reaction, not immutability. (ent/data id) stays a plain
  mutable bag on the hot path (no copies, no per-frame allocation);
  change-notifying hooks are intentionally open until gameplay proves
  the need — the FSM end-of-frame transition pattern covers it for
  now. protocol.md ent/data updated accordingly.
- Post protocol-day (2026-12-03, user): two extra Phase 4 proof
  examples planned beyond the ports — a combat example (entity
  interaction: sensors/triggers or raycast hit tests, health in
  ent/data, impulse knockback) and a score example (HUD). Known gaps
  they will force: text/HUD rendering surface and sensor/trigger
  overlap queries (feles-tales: sensor colliders +
  intersect-sensor); both get a tuning round when the ports reach
  them. Expecting more gaps to surface during translation is by
  design — ports are the API review.
- Phase 4 kick-off housekeeping (2026-12-03, user): tuning-day work
  moved to branch phase4/janet-layer; docs/protocol-gaps.md deleted —
  its decisions live in protocol.md, roadmap.md and journal.md. Extra
  proof targets (combat, score/HUD) noted in roadmap.md; their gaps
  (text/HUD surface, sensor/trigger overlap) get a mini tuning round
  when the ports reach them. Session 2 (Janet boot + cfun bridge) is
  next on this branch.
- Phase 4 reset (2026-12-03, human call): the sessions 2–8
  implementation was deleted; branch reset to the protocol docs
  (e527fbd3). Reasons: examples accumulated host boilerplate the reset
  removes, CI regressed (the engine test suite started compiling and
  linking the full raylib lib; wasm bundles started carrying
  jolt/zrecast/janet archives — timeouts on CI hardware), and the API
  shape changed after the work had landed. Protocol.md now binds the
  restart on three binding decisions, all verified against Janet
  1.43 by probes:
  - namespacing: cfuns live in real Janet modules fbl.<ns>; scripts
    read fbl.scene/register! (Janet module refs are ONE member deep —
    fbl.scene/register! works via import fbl.scene :as fbl.scene;
    two-level paths and plain table bindings do NOT resolve — probed
    with the engine boot).
  - fbl.scene/register! map-only.
  - thin main: scripts/main.janet is the boot entry; hosts shrink to
    boot/runFrame/device/draw/present.
  Restart plan is in docs/roadmap.md. Nothing implemented until the
  human reviews the protocol.
- Protocol follow-up (2026-12-04, human direction for the restart):
  examples get MOST of their code in Janet and the bare-minimum Zig, and
  everything repeated between examples is abstracted. Bound into
  protocol.md: ONE shared host harness (window/present/device feeds/
  dt/runFrame/entity-mesh draw/FABULA_* harness/wasm shim) whose call is
  the whole Zig side of a game — and a new fbl.draw/ namespace
  (immediate-mode primitives queued from Janet, flushed at present) so
  scene visuals are script-owned too (physics-shapes/nav-agents drew
  identical primitive loops in Zig before the reset). Roadmap restart
  plan updated: session 1 builds the harness + fbl bridge.
- Session hand-off (2026-12-04): restart plan sharpened for a fresh
  session start (docs/roadmap.md NEXT SESSION marker). Session 1 =
  harness + boot + fbl bridge + editor stubs; CI-regression guard
  attached (engine module stays raylib-free so the test suite does not
  link the full raylib lib again). scripting.md now records module
  organization for game scripts (main.janet imports everything, module
  singletons, hot-reload module-cache caveat).

- Phase 4 session 1 — harness + Janet boot + fbl bridge (2026-12-03).
  - src/fbl.zig: engine boot appends a `["scripts/lib/:all:.janet" :source nil]` entry
    to module/paths (entries are [template kind checker] tuples — a bare
    string breaks module/find's 3-slot destructure) and imports every
    protocol namespace from the editor stubs in scripts/lib/fbl/. Two
    Janet 1.43 mechanics learned en route: `import`'s return value is the
    merge TARGET env, not the module — the module table comes from
    `(require "fbl/<ns>")`; and import merges prefix bindings
    (fbl.input/configure et al) as copies whose PROTOTYPE is the module's
    binding at merge time, so an api module must merge() again after
    janet-def'ing the real cfuns or scripts read stale stub values.
  - input/render cfuns move under fbl.input/fbl.render per protocol:
    janet_def goes into the module table with bare member keys
    ("configure", "stats", ...), visible to scripts as
    fbl.input/configure. input-demo updated to query through the bridge.
  - Error propagation: Engine.eval/evalFile log the error value to
    stderr via fputs (std.debug.print is not linkable on
    wasm32-freestanding — it pulls std.Io.Threaded). evalFile slurps the
    file through Janet so the same call works on web — and converts once
    via janet_to_string because slurp returns a BUFFER (unwrapping it as
    a string parsed garbage). Tests: top-level/compile/stub-call errors
    eval-fail without crashing the engine; evalFile missing file and
    hello-main both covered. Engine allocations go through a host-libc
    allocator seam (fbl.allocator: std.heap.c_allocator native,
    em_alloc malloc wasm32).
  - Shared host harness (src/host.zig): `host.run(.{ .title, .main, ... })`
    = engine boot + thin-main evalFile + window/present + device feed
    (keys/buttons/gamepad axes -> input.poll) + stats publication +
    FABULA_MAXFPS/FABULA_SHOT. The wasm entry shim (emscriptenMain ->
    __main_argc_argv export) stays in the example root like triangle —
    the shim needs the example's host.run opts.
  - Gate: examples/hello-main is one host.run call (+ the shim);
    scripts/hello/main.janet exercises fbl.input/configure +
    fbl.render/stats. Native: boots, prints, screenshot pass; scripted
    `(fbl.scene/register!)` stub error prints engine-side (file/line) and
    fails the boot as a normal Zig error — engine never crashes.
  - Wasm: janet.c compiled by emcc into the bundle (first web Janet boot —
    closes the Phase 0 leftover). build.zig now builds janet as a static
    lib out of engine_mod so the wasm path links the emcc object instead.
    CI guard held: the hello bundle links no raylib lib/jolt/zrecast
    archives (engine obj + windowing core + janet) — 2.2 MB wasm
    (nav-physics is 1.72 MB; janet ~0.5 MB, budget fine). In-browser
    (user): sky-blue canvas at rAF cap, PLATFORM: WEB initialized, no
    uncaught aborts.
  - Gates: zb test (all pass), ReleaseSafe native build, scripts/wasm all
    bundles incl. fabula-hello-main.html.

- Post session-1 follow-up (2026-12-03, user): no magic paths for game
  scripts. host.run opts gained `.scripts` (game script root: installs
  the `<scripts>/:all:.janet` module path template; main defaults to
  `<scripts>/main.janet`) and `.fbl_lib` (engine-owned fbl.<ns> stubs,
  default scripts/lib). Engine.boot takes BootOpts(.fbl_lib) instead of
  the hardcoded boot-time template. hello-main passes only
  .scripts = "scripts/hello". scripting.md module section and protocol
  thin-main sample updated; the reset decisions in roadmap keep their
  original wording as history.

- fbl editor stubs go generated (2026-12-03, user request): a dev tool
  regenerates scripts/lib/fbl/*.janet from the running engine — bound
  cfuns emit with their janet_def docstrings (real multi-line literals
  for editor rendering); unbound protocol members stay bare nil defs,
  listed per namespace in tools/gen-fbl-stubs.janet 'planned' (dropped
  automatically as cfuns land). zig build gen-stubs runs it
  (tools/gen-fbl-stubs/main.zig, native only); output is idempotent — re-run
  after api sessions and commit the diff. Janet gotchas hit: each only
  supports :in (kv loops are eachp, or loop with :pairs + :when
  modifiers); destructuring a keyword yields its bytes.

- Layout fix (2026-12-03, user): example scripts live under the
  example (examples/hello-main/scripts/main.janet), not the top-level
  scripts/ tree — scripts/ holds only engine-owned files (fbl stubs in
  scripts/lib/fbl/, build shell scripts). WASM preloads updated.
- Editor-resolution note (2026-12-03, user question): in-engine scripts
  resolve fbl.<ns> via the boot-time merged bindings, so no import is
  strictly required at runtime — but game mains import the stubs
  ((import fbl/input :as fbl.input)) so editors statically resolve the
  names against scripts/lib/fbl/ with the generated docstrings. The
  import is free at runtime (module cache). hello-main demonstrates it;
  scripting.md records the convention.
- Stub generator simplified (2026-12-03, user review): dropped the
  'planned' fn lists — the tool lists only namespaces, and emits only
  what the engine actually binds (non-nil binding values, so old
  placeholder members do not feed back in). Unbound namespaces generate
  header-only files; protocol.md stays the planned surface, and stubs
  never advertise non-working fns to the editor.
- Game cfuns surface (2026-12-03, user request): hosts extend the engine
  with their own cfuns — host.run opts gained .setup (called after boot,
  before the main script evals) and Engine.define(env member binding,
  cfun, doc). Names of game cfuns are host-side data, one symbol per
  dotted name (hello/log), deliberately outside the fbl.* tree.
  hello-main demonstrates the full loop: Zig defines hello/log in
  setup, the script calls it (fputs to host stdout, console.log on web).
  Engine test covers define; the evalFile test now mirrors the host
  contract by defining hello/log before running the script.
- cfun sugar (2026-12-03, user review of the raw Janet C ABI): src/jz.zig
  comptime-marshals plain Zig fns into cfuns — parameters extracted
  ([]const u8 via janet_to_string, f64/i32/bool checked, j.Janet raw),
  arity fixed to the param count, returns wrapped (void/bool/i32/f64/
  j.Janet). Engine.define takes any plain fn; hello-main's hello/log is
  now `fn helloLog(v: []const u8) void { eng.jz.printZ(...); }` with no
  ABI noise. Zig gotchas: callconv(.c) is not comparable via == in this
  Zig (union CallingConvention; compare activeTag) — moot after define
  was reduced to the plain-fn path; bufPrintZ failure must be handled at
  runtime, a catch @compileError fires whenever the compiler attempts
  comptime evaluation.

- Phase 4 session 2 — engine loop + fbl.scene + fbl.draw (+ minimal
  fbl.game) (2026-12-03). Restart plan item 2.
  - `src/scene_graph.zig`: pure dep validation for register! batches
    (batch entries may depend on each other and on registered scenes;
    missing and cyclic :depends rejected). `src/scene_api.zig`: cfuns
    register!/switch!/push!/pop!/set-delta-factor! plus the per-frame
    `State.step` — updates run bottom-of-stack-first with each scene's
    delta factor, then the deferred transition applies (:destroy for
    deactivating scenes in stack order, :preload then :create for new
    ones; later transition calls in the same frame replace the pending
    one). Defs are kept alive by janet_gcroot; callbacks run OUTSIDE any
    Janet frame, so invocation goes through janet_pcall (errors surface
    as engine eval errors, never a crash — verified by a test where a
    :update errors and the engine stays alive).
  - `src/game_api.zig`: fbl.game/set-update! (rooted fn; raw delta, no
    scene factors), frame, quit. `src/engine.zig` runFrame: game hook ->
    scene step; frame counter exposed via fbl.game/frame. `src/draw.zig`
    + `src/draw_api.zig`: fbl.draw/ queue (cube/cube-wires/sphere/
    sphere-wires/capsule/cylinder/plane/grid/text cfuns via jz; [r g b]
    or [r g b a] 0-255 colors REJECTED outside 0-255, not clamped).
    Text copies out of the janet GC heap with a trailing NUL (the queue
    owns text bytes; raylib's DrawText wants a C string).
  - `src/host.zig` grew the engine loop: poll -> runFrame -> input
    endFrame -> draw flush + present, plus the pointer-delta feed to a
    harness orbit camera (left-drag rotate, wheel zoom; fbl.camera
    cfuns land in session 5) and BeginMode3D/EndMode3D around the
    queued primitives with text in a 2D overlay pass. fbl.game/quit
    stops the loop.
  - input-demo is now a PURE Janet script: examples/input-demo/main.zig
    = one host.run call + the emscripten shim; scripts/main.janet owns
    configure, scene register/switch, movement, grid toggle, firing
    (wasd / right mouse / right trigger / G), and draws everything via
    fbl.draw. Verified end-to-end: XTEST-injected W (window focused
    first) moves the sphere through the full chain key -> poll ->
    pressed? -> :update -> draw queue -> present (pixel bbox diff
    native); a G tap disables exactly the grid (just-pressed one-shot);
    wasm bundle renders the same scene in headless Chromium (canvas
    screenshot matches native, "janet 1.43.1" + PLATFORM: WEB in console,
    no errors; 2.5 MB, budget fine). Janet on web with script-drawn
    primitives is the first of those.
  - Lessons earned:
    - janet_pcall(fun, argc, argv, out, null) is the safe way to call
      Janet functions from Zig when no fiber is current; janet_call
      longjmps on error and must not be used from the host loop.
      janet_fiber-based pcall catches errors as JANET_SIGNAL_ERROR with
      the value in `out` (log via fbl.logError, return EvalFailed).
    - Root fresh per-frame Janet structs until the pcall has them on the
      fiber stack (janet_gcroot/defer gcunroot — same class as the
      render_stats intern-order lesson).
    - [] in Janet is a tuple literal: `[/ x l]` puts the / FUNCTION in
      the tuple (calls do not evaluate inside []); a wrong-arity tuple
      then destructures a function into a variable — found because a
      later (* f n) threw "could not find method :* for <function />".
      Also array/set does not exist in Janet 1.43; mutate array slots
      with put.
    - Batch registries that borrow Janet-GC-owned name bytes must dupe
      into the host allocator before the batch defer frees them —
      freeing janet string bytes with the host allocator aborts
      ("free(): invalid pointer"); caught by the lifecycle test.
    - Host toolchain trap repeated: a bare system `zig fmt` (0.17.1)
      rewrote @enumFromInt/@intFromEnum into @backingInt/@fromBackingInt
      (invalid in the pinned 0.16.0 toolchain) across three engine
      files. Only the pinned `tools/zig/zig fmt` may touch the repo.
    - Headless console gates need: serve over http (file:// CORS),
      --use-angle=swiftshader --enable-unsafe-swiftshader, and
      --enable-logging=stderr --v=0 with --headless — page console
      lines then appear as INFO:CONSOLE entries (this mode ALSO
      captured a canvas screenshot, resolving the long-running
      headless-noise saga for these bundles).
    - hello-main wasm bundle needed rmodels.o once host.zig references
      the draw primitives (DrawCube family live in rmodels.c, not
      rshapes.c); the harness bundles still link no physics/nav
      archives (CI-regression guard holds).
  - Gates: zig build test 229/229 (10 new: scene graph + lifecycle +
    error paths, draw queue + cfuns, game hook), fmt clean (pinned zig),
    ReleaseSafe native, scripts/check green (tests + native + all 10
    wasm bundles). Real-browser visual confirmation pending for the
    human as usual.
- Same-session follow-ups (from the session-2 bench request): uncapped
  input-demo (pure Janet) measures 0.325 ms/frame (~3075 fps), startup
  ~0.13 s (journal linear-fit method, rep of 2; old Zig baseline:
  0.309 ms/frame) — the scene :update pcall + draw-queue marshaling
  costs ~0.02 ms/frame over the hand-rolled Zig loop. The bench also
  surfaced a missing piece: the old example drew the FPS label itself,
  the pure-Janet port dropped it and host.run never had one — the
  harness now draws an "FPS: n" readout top-right (top-right so script
  HUD text in the top-left corner convention never collides), restoring
  the journal's every-example-readout convention for all harness games.
- Same-session follow-up 2 (user review): the harness FPS label was
  wrong as an always-on fixture — "this is a game engine ... needs to
  be malleable." Fixed to the protocol split: the harness imposes NO
  HUD; the readout is an opt-in dev knob (FABULA_FPS=1) and games draw
  their own HUD via fbl.draw/text! from fbl.render/stats (input-demo
  now shows a script-owned "FPS n" under its hint text, demonstrating
  that path). Note: a script cannot stack a second scene in the same
  frame as a switch! (one pending op — later calls replace), so the
  demo's HUD lives in the world scene's :update.

- Phase 4 session 3 — fbl.ent + fbl.render spawn + gltf-view port
  (2026-12-03). Restart plan item 3.
  - `src/ent_api.zig`: the fbl.ent cfuns over the ecs.Store (engine
    struct now owns `ent` + `assets` states). Props are copied into an
    ENGINE-OWNED mutable Janet table (the data bag returned by
    `fbl.ent/data`; rooted per entity). Engine-managed keys
    (`:mesh/:pos/:rot/:scale`) are read at spawn (transform seeds +
    mesh handle) and STRIPPED from the bag — transforms live in the
    store, so the bag never holds stale transforms. destroy! and
    remove-by-origin! release the entity's mesh refs. Meshes are a
    sidecar map entity id -> handle; the GPU half frees through the
    asset store's refcount.
  - `src/gltf_nodes.zig` (pure): glTF scene-graph reader for
    gltf-nodes — raylib's LoadModel flattens the hierarchy, so the
    level adapter needs its own parse. Hand-rolled recursive JSON
    parser (std.json deliberately avoided for the wasm32-freestanding
    target; allocation via the caller arena, depth-capped 64, escapes +
    surrogate pairs decoded, GLB JSON-chunk decode). Scope: top-level
    nodes in file order, name/translation/rotation/scale/extras only.
    Tests: escape/surrogate decoding, the Crocotile fixture (33 nodes /
    32 with extras), robot.glb (GLB path), malformed inputs.
  - `src/render_assets.zig` + `src/render_assets_api.zig`: pure asset
    store behind `fbl.render/load-gltf` + `gltf-nodes`. Handles are
    engine integers; each entry holds the parsed node doc + refcount.
    GPU loading is a host loader hook (load/unload), so the whole
    cfuns chain is testable WITHOUT raylib — the engine suite runs
    load-gltf against the real fixture. Refcount rule: entity spawns
    retain; teardowns release; the unload hook fires when the last
    reference goes (the implementable reading of "GPU resources freed
    by origin teardown" for shared assets — protocol.md updated).
    fbl.zig grew a libc stdio readFile seam (fopen/fread exist native
    and in emcc's virtual FS; std.fs is not linkable on wasm32).
  - Harness (`src/host.zig`): :mesh auto-draw (PushMatrix +
    rlMultMatrixf with ecs.toMat + DrawMesh per mesh, meshes BEFORE
    script primitives so the buffered primitive batch flushes after —
    no flush seam needed), lit shader applied to loaded models
    (FABULA_UNLIT honored), default shadow rig (caster frames the mesh
    bounds once they exist, static thereafter; FABULA_SHADOWS=0 keeps
    the zero-cost off path; FBO failure degrades to shadowless),
    camera auto-framing to mesh bounds once (the fbl.camera session
    takes ownership later), meshes counted into render/stats. The
    GltfStore lives in the harness and backs the loader hook. Native
    A/B pixels: lit vs unlit 68.5k px differ; shadows-on vs off 4.8k
    px differ — both engine paths live in the harness.
  - Gate: examples/gltf-view is now a pure Janet script — Zig side =
    one host.run call + the emscripten shim. The script resolves the
    fixture (native repo path vs wasm preload root) with a fiber probe
    (load fails -> fiber status not :dead), spawns the level entity
    `:level {:mesh handle}`, and the HUD proves the gltf-nodes surface
    (nodes 33 / named 33 / extras 32 on the Crocotile fixture) plus a
    script-owned render/stats readout. Native FABULA_SHOT verified
    (full waterfall scene, lit, auto-framed); hello-main and
    input-demo re-verified unchanged.
  - Janet gotchas earned this session:
    - `register!` does NOT activate a scene; the script must call
      `(fbl.scene/switch!)` too (first run drew an empty sky).
    - `protect` returns a 2-TUPLE in Janet 1.43 (:ok/:error struct
      indexing fails with "expected integer key"); the script uses an
      explicit fiber/status probe instead.
    - `janet_panicf` has no `%.*s` — build messages with bufPrintZ.
    - janet_h (translate-c) has no janet_tuple_put; fill tuples by
      direct index on the janet_tuple_begin pointer.
    - janet_put/janet_next/janet_gcroot take Janet values, not table
      pointers (unwrap_table slips are compile errors, not runtime).
    - Root a container the moment its constructor returns; puts can
      allocate and sweep (repeated render_stats lesson). Bottom-up
      conversion: child rooted at creation, unrooted after attaching
      to an already-rooted parent.
    - std hash map `deinit` sets self.* = undefined: the harness's
      trailing `defer models.deinit` re-poisoned the map AFTER the
      explicit reset, and engine-shutdown's release path read the
      0xAA metadata ("incorrect alignment"). Rule: engine shutdown
      runs hooks into host state after host defers — reset or null
      the loader state explicitly, never leave a defer that undefines
      it.
  - Wasm: the engine module now compiles lit_shader + render_shadow
    sources (host reaches them through eng re-exports), so harness
    bundles declare `--dep raylib_h --dep raymath` on -Mengine (dep
    lines attach to the NEXT -M; attaching to -Mhost broke all three
    harness bundles). gltf-view bundle (fixture + scripts + janet +
    rmodels): 3.38 MB wasm — ASYNCIFY instrument still on for this
    bundle; -sSTACK_SIZE=8388608 REQUIRED (the gltf_nodes JSON walk +
    janet recursion overflow the 64 KB default; same class as the
    physics bundles). Headless console pass over http: WebGL2 init,
    fixture loads (Model basic data + 33 meshes), 33 mesh uploads, no
    uncaught RuntimeError; canvas screenshot capture stayed
    environmentally flaky for ASYNCIFY bundles (long-running note) —
    console pass + native screenshot carry the gate; real-browser
    visual check pending for the human as usual.
  - Gates: zig build test green (engine suite now includes the ent +
    asset + gltf_nodes suites; stays raylib-free — CI-regression
    guard holds), zig fmt clean (pinned zig), scripts/check green
    (tests + ReleaseSafe native + all 10 wasm bundles), native
    screenshots verified for the port + both harness demos.

- Session 3 bench addendum (user request): same-day worktree A/B vs the
  old Zig gltf-view (worktree at 4984dcb2, ReleaseSafe, uncapped,
  linear fit over 1000/3000-frame exits, 2 reps, iGPU Mesa RPL-S).
    config                    OLD Zig            NEW Janet port
    shadows on                0.820/0.767 ms     0.604/0.594 ms (~1670 fps)
    shadows off               0.653/0.640 ms     0.461/0.463 ms (~2160 fps)
    startup (short-run)       ~0.15 s            ~0.14 s
  The port is genuinely faster on the same day — not the cross-day
  driver drift suspected earlier (today's OLD binary itself measures
  ~15% slower than the Dec 02 journal row). Split of the gap: ~0.13
  ms/frame is the old viewer's per-frame DrawGrid(20) debug grid
  (measured by adding the same grid to the Janet script locally:
  0.604 -> 0.73 ms, matching OLD); the remaining ~0.08 ms is the old
  example's per-frame label work and matrix path, unexplained beyond
  noise. Conclusion: the Janet scene :update + draw-queue marshaling
  costs nothing measurable; the script layer is not the bottleneck.
  Old worktree removed after the run.

- Session 3 warnings follow-up (user report, Firefox console on the wasm
  gltf-view): pairs of "WebGL warning: vertexAttribIPointer: 'index'
  (4294967295) must be < MAX_VERTEX_ATTRIBS" + "enableVertexAttribArray:
  -1 is not a valid index". Confirmed the known Phase 1 ES2 cosmetic
  class and pinned the exact mechanism in the vendored raylib:
  - `rlgl.h` rlDrawRenderBatchActive, non-VAO web path (~3070): binds
    position/texcoord/normal/color from currentShaderLocs with NO -1
    guard (guards exist in rmodels.c DrawMesh for normal/color; the
    batch path checks none). Runs only when vertexCounter > 0, so
    empty flushes are silent.
  - raylib's default shader (~4997) declares position/texcoord/color
    but NOT vertexNormal -> defaultShaderLocs[NORMAL] = -1. Every
    non-empty batch flush under the default shader (HUD text quads,
    script fbl.draw primitives) passes -1 into both
    glVertexAttribPointer and glEnableVertexAttribArray -> the paired
    warnings. That is the whole engine-side surface: our lit and
    shadow-depth shaders declare position+texcoord (+normal/color on
    lit), so entity draws are clean; DrawMesh is guarded.
  - Mechanism proven independent of the engine: a minimal page calling
    gl.vertexAttribPointer(0xFFFFFFFF,...) + gl.enableVertexAttribArray(-1)
    reproduces the byte-identical warning pair (Firefox validates
    pointer calls through its vertexAttrib[I]Pointer helper, hence the
    "IPointer" name despite raylib calling glVertexAttribPointer).
  - Why the headless-Chromium gate never showed it: Chrome does not
    emit these console warnings. Firefox also logs "VAO extension not
    found" on init -> the non-VAO path is web-only by construction;
    desktop stays quiet via the VAO path.
  - Harmless (invalid-value calls ignored, rendering correct); fix
    belongs to the scheduled raylib-upgrade session: add loc != -1
    guards to the batch no-VAO binding block, same shape as the
    recorded robot.glb texcoord-enable fix.

- Phase 4 session 4 — fbl.phys + fbl.nav (2026-12-03).
  - Engine surfaces (src/phys_api.zig, src/nav_api.zig): builder-style
    props tables per protocol. Phys ids ARE entity ids: body-add!/
    character-new! spawn a linked/character entity (origin required),
    so fbl.ent teardown, origin bulk cleanup, body-remove! and
    character-remove! all free the simulation side through a new
    ent_api on_destroy hook. raycast returns {:body :pos :normal :dist}
    (dist = fraction * |to-from|; :body nil for unlinked bodies).
    Nav: bake! takes soup tables today ({:verts :tris}, flat arrays,
    winding up, rebake replaces only after a successful bake); mesh
    handles throw a clear "Phase 5 level colliders" panic (gltf_nodes
    parses the scene graph, not geometry — the buffers path lands with
    Phase 5). find-path/random-point behave per protocol.
  - Engine stepping: runFrame gained the fixed-timestep physics step
    (1/60, 5-step catch-up cap, excess delta dropped; characters run
    their movement pass per step, transforms sync into the entity store
    every frame). Skip-while-hidden is fed by the harness (dt 0 when
    hidden — engine stays window-agnostic).
  - Comptime feature switches (build.zig options module `features`,
    per-bundle in scripts/wasm): script-only wasm bundles compile with
    phys/nav OFF so the engine object emits no zjolt/zrecast symbols —
    hello-main/input-demo/gltf-view verified Jolt-free (no JPH_ strings,
    hello still ~3.4 MB, no archives). The CI-regression guard from the
    reset needed this: boot now creates the phys state, which would
    otherwise pull jolt symbols into every bundle.
  - Janet gotchas earned: Janet's `last` is the LAST element (z, not y)
    — a velocity read used it for the y component and ate the jump one
    frame after Space (fixed in the port; chain-covered by a test).
    `math/radians` and `math/min` do not exist in Janet 1.43 (use
    (* d (/ math/pi 180)) and builtin min). Tuples are immutable: the
    agent pos from random-point must be copied into an array before
    per-frame `put`.
  - Gates: zig build test green (engine suite grew phys/nav cfuns tests
    + two evalFile port-gate tests running both scripts through
    runFrame); ReleaseSafe native; scripts/wasm all 10 bundles; native
    screenshots verified for both ports; headless Chromium console pass
    for both port bundles (PLATFORM: WEB init + "scripts ok: janet
    1.43.1", no uncaught aborts). Bundle sizes: physics-shapes 8.7 MB,
    nav-agents 3.8 MB (both wasm binaries under 20 MiB). Physics wasm pays ASYNCIFY
    instrument overhead on Jolt hot loops (the pre-Phase-4 bundle used a
    rAF main loop + BUNDLE_NO_ASYNC; the harness sync loop needs
    ASYNCIFY) — a no-asyncify rAF mode can land with the camera session.
  - Port gaps surfaced for later sessions: fbl.draw has no rotation knob
    (ramps draw as wire-cube stairs along the tilted box's surface); no
    line primitive (path polylines from the Zig demo stay host-debug);
    camera follow + click-picking (screen unprojection) land with
    fbl.camera (session 5). nav-physics keeps its pre-Phase-4 Zig host
    until session 5.
  - User-feedback follow-up (same day): the port's walk velocity was the
    normalized direction only (1 m/s cap, "friction too high, barely
    moves") — now scaled by walk-speed; jump fixed via the y-component
    read above; harness gained `.orbit_button` (physics port orbits on
    right-hold since left-click fires; input-demo keeps left default).

- Session 4 user-feedback round 2 (2026-12-04): three follow-ups.
  - Display-rate independence verified by test: at a 120 fps display
    (FABULA_MAXFPS=120 or an uncapped fast machine) runFrame feeds dt
    1/120, so the accumulator steps the 1/60 simulation exactly every
    OTHER frame; scene updates and draws still run per display frame
    with raw dt, so dt-scaled script logic stays rate-independent and
    poses stay smooth (sync runs even on non-stepping frames). Slow
    frames step catch-up (1/20 -> 3 steps, cap 5). Test asserts the
    accumulator's no-step/every-other-frame/slow-frame behavior.
  - WASD is camera-relative now: fbl.camera/pos + fbl.camera/target
    (both already in the signed-off protocol camera/ surface) are
    surfaced early — camera_api.State is engine-published state the
    harness feeds each frame from its orbit camera. The physics port
    derives the xz camera basis from the pose (forward/right) and moves
    relative to it; balls fire along the camera forward. The full mode
    surface (set-mode!/follow/first-person/framing) stays in session 5.
  - Ramps draw as a solid staircase whose silhouette matches the tilted
    box (12 boxes rising from the ground to the incline surface per
    ramp) instead of wire-stair or AABB approximations; physics stays
    the exact rotated box and the steps meet it closely enough that
    walking them matches the visual.

- Session 4 fps follow-up (2026-12-04, user report: wasm physics port
  ~50 fps): root cause was the harness's synchronous web loop — raylib's
  web WindowShouldClose does emscripten_sleep(12) per frame AND the
  ASYNCIFY instrument pays a full stack unwind/rewind per frame (the
  measured 6x on Jolt hot loops from the Phase 2 notes). Fix, in
  src/host.zig: on wasm the harness registers one emscripten rAF
  callback per frame (emscripten_set_main_loop, the pre-Phase-4
  examples' shape), so neither the sleep nor the rewind is paid; the
  web path never returns from run(), so run-time teardown does not
  exist there (heap-held harness + GltfStore for the page's lifetime).
  Native path is the same body called in the WindowShouldClose loop.
  The two port bundles (physics-shapes, nav-agents) also dropped ASYNCIFY
  ($BUNDLE_NO_ASYNC): nothing on the frame path crosses a JS boundary,
  and boot recursion fits the 8 MB stack. hello/input-demo/gltf-view
  keep ASYNCIFY until a browser pass verifies them without it — their
  frame path gets the same rAF benefit regardless. Regression gate:
  scripts/web-guard (wired into scripts/check) fails CI when a
  no-asyncify bundle carries asyncify exports, a script-only bundle
  carries JPH_/dtNavMesh symbols, or any wasm binary exceeds the 20 MiB
  budget — so new examples can only get this problem by leaving the
  harness contract, which the reset already made a failure mode.
  Gates: zig build test green (host refactor is test-covered via the
  boot/evalFile suites), ReleaseSafe native green, native screenshots
  re-verified for hello-main/input-demo/gltf-view/physics-shapes
  (gltf-view lit+shadowed, 60 fps), scripts/wasm green, web-guard ok,
  physics-shapes web bundle boots in headless Chromium without aborts.

- Session 4 follow-up (user question: "how do we know game devs running
  THEIR CI won't reintroduce this?"): the guard moved from "our CI
  step" to riding with the artifacts — scripts/wasm now ends with
  ./scripts/web-guard, so any repo that builds web bundles with the
  engine's script (what a game vendor actually copies) gets the
  asyncify/jolt/recast/budget gate on every build without wiring
  anything in their CI. Bypassing it means editing scripts/web-guard's
  contract lists (deliberate, greppable). The common case is protected
  structurally anyway: a game's Zig is one host.run call, and the rAF
  web frame path lives in the harness source they vendor.architecture.md
  Platforms records the policy: new bundles are no-asyncify by default;
  ASYNCIFY opt-in is a contract-list edit, not a build-flag flip.

- Session 4 distribution sketch (user direction: Fabula ships as a lib
  + boilerplate template): architecture.md gained a "Distribution"
  section pinning the shape — the engine lib is the repo as a
  build.zig.zon package (engine module + host harness + fbl stubs +
  pinned vendor/), the game boilerplate is the thin-main template
  (host.run main.zig + scripts/ + scripts/wasm + scripts/web-guard), so
  downstream repos get the bundle contracts (fps/web-guard) by copying
  the boilerplate, not by reading our CI. Downstream CI = zig build
  test + native + scripts/wasm (self-guarding). Full packaging (version
  policy, asset preload manifests, CI template) stays with the Phase 6
  "Packaging" item, which now points at this sketch.

- Phase 4 session 5 — fbl.camera modes + fbl.render lights + nav-physics
  port (2026-12-04). Restart plan item 5.
  - `src/camera_api.zig` full surface: set-mode!/update! over
    :orbit/:follow/:first-person (follow = target entity + :offset + a
    per-second damp rate; first-person yaw 0 faces +z), orbit-rotate!/
    orbit-zoom! (orbit-state wiring; the harness keeps feeding drag
    deltas + wheel), and the published pose (pos/target) that now feeds
    the harness rl.Camera — mode switches move the real view. `tick(dt)`
    runs harness-side per frame before runFrame so scene updates read
    the current pose. `script_driven` flag: a set-mode!/update! call
    hands camera ownership to the script and the harness's one-shot
    mesh-bounds auto-framing defers (gltf-view, which never calls
    set-mode!, keeps its framing — verified by screenshot).
  - Picking: `(fbl.camera/screen-ray)` / `(screen-ray x y)` -> {:pos
    :dir}, pure math matching raylib's GetScreenToWorldRayEx NDC
    convention (x = 2px/w - 1, y = 1 - 2py/h) at the harness fovy —
    verified in the port by the y=0 plane click routing. Math gotcha
    worth keeping: the view-right for a camera looking along +z is -x
    (raylib MatrixLookAt: xx = cross(UP, zz), zz = -forward); a naive
    cross(forward, up) gives +x and flips the horizontal unprojection —
    caught by the engine test's center-pixel assertion.
  - `src/light_api.zig`: light-add!/light-remove!/light-set! over
    lighting.Rig. Over MAX_LIGHTS (16) throws; over-budget lights take
    their slot with the rig's one-latch warning (architecture.md
    floors-not-ceilings — the protocol's "rejected (throw)" wording
    covers only the hard cap). pos/color/intensity are stored per entry
    and reach the lit shader with Phase 5's hookup; the harness default
    directional config is unchanged until then. Engine wiring:
    `Engine.lights` + boot/shutdown like the other states.
  - `src/draw.zig`/`draw_api.zig`: the session-4 port gaps land —
    `fbl.draw/line!` (3D segments) and the rotation knob (optional 4th
    rot-quaternion arg on cube!/cube-wires!, 3-or-4 arity via raw
    cfuns since jz fixes arity). Harness draws rotated cubes through
    the ECS matrix path (toMat, column-major; known transposed-slip
    class) and honors non-identity quats only otherwise. protocol.md
    draw/camera sections updated with the two additions.
  - Camera harness wiring: pointer deltas + wheel feed the camera
    state; pointer pixel position + viewport back screen-ray; the
    per-frame pose publish moved from the harness orbit into camera_api
    tick. Host Opts.camera_dist seeds the orbit distance still.
  - examples/nav-physics port (pure Janet; Zig side = host.run +
    navphysics/probe game cfun reading FABULA_PROBE): one triangle soup
    in Janet (plane + box builders mirroring nav.zig winding) feeds
    bake!; statics + pushable crates are bodies; agents are
    CharacterVirtuals driven along find-path corners in :update (the
    engine steps physics); chest-ray push probes set crate velocity
    (idempotent, not impulses); crates draw via the new rotation knob
    from the synced quats; path polylines via line!; click routing via
    screen-ray -> y=0 plane; camera = :orbit with the center damped
    toward the agents' centroid per frame (the follow story until a
    centroid-entity exists). FABULA_PROBE gate lane reproduces the Zig
    demo's numbers exactly (agent 0 walked (-3,0)->(-9,0) along z=0.00,
    crate0 pushed to x=-10.03); the lane re-pins agent 0 to the goal
    on arrival (the old demo's behavior) via an :probe agent flag.
  - User-flagged port bug: on arrival, agents flickered their goal
    ball all over the floor. set-path kept the goal marker even when
    find-path failed (unreachable/island goal), and wander tried ONE
    random point per frame -> a new unreachable marker every frame.
    Fix mirrors the Zig demo: find-path failure clears the goal (no
    marker), wander retries up to 8 random points per frame until one
    routes.
  - Port gap left recorded: no mesh-overlay draw path in fbl.draw —
    the Zig demo's navmesh debug surface (N toggle) stays host-debug,
    not ported.
  - build.zig/scripts/wasm: nav-physics is now a harness bundle
    (features phys+nav, joltc+zrecast archives, janet.o, 8 MB stack,
    BUNDLE_NO_ASYNC, script preload; 3.08 MB wasm). web-guard
    contracts hold. The native engine module already links jolt/zrecast,
    so the port exe needs only host+engine imports.
  - Engine-test gotcha: fbl.input/rejected half-configured gamepad maps
    — a button-only config fails validation, so the port binds axis 6
    (:send) alongside button 0 to satisfy the together-rule.
  - Janet gotcha: a 2-slot array `put` at index 2 throws "expected
    integer key ... [0, 2), got 2" — the cam-center bag started as
    @[0 0] and crashed the :update on its z index; fixed to @[0 0 0].
  - Gates: zig build test (all pass, exit 0; new suites: light cfuns,
    camera modes/screen-ray, draw line/rot, nav-physics port gate with
    probe-on scripted lane asserting 17 entities, script-driven camera,
    line draws, agent0 < -8.0 and crate0 < -7.0 after 250 frames),
    pinned zig fmt clean, ReleaseSafe native + FABULA_SHOT verified for
    nav-physics (probe + wander) and re-verified unchanged for
    gltf-view/physics-shapes/nav-agents/input-demo (auto-framing and
    camera-relative walking intact), scripts/wasm green + web-guard ok,
    headless Chromium console pass for the new bundle (janet 1.43.1
    boot, "nav-physics scripts ok", only the known ES2
    vertexAttribPointer noise; headless canvas capture still flaky —
    console + native screenshots carry the gate; real-browser check
    pending for the human as usual).

- Phase 4 item 6 (2026-12-07) — light-cfun shader hookup + shadowmap &
  shadow-boxes ports (the item's "one session each" rule: the two
  shadow demos share the hookup work; the batch-view port stays for its
  own session, see the gap list).
  - `src/light_api.zig` grew the hookup (PURE, raylib-free — engine
    suite tests it): `hookupOf(state)` maps the rig onto the lit
    shader's fixed slots -> first enabled directional owns the
    directional slot (:dir -> lightDir, :color * :intensity folded into
    rgb), up to 4 enabled points fill the point slots (first entry's
    :range wins; the shader's shared pointRange is per-frame), first
    enabled spot owns the single spot slot (cone from :inner-deg/
    :outer-deg via cos, intensity into spotColor.a). Null when the rig
    is empty: scripts that never touch light cfuns keep the boot
    default viewer directional — the pre-hookup demos (gltf-view et
    al.) are untouched by construction. Light entries gained the props
    the shader terms need, ALL AGENT FILLS FLAGGED FOR VETO in
    docs/protocol.md: `:dir` (directional to-light vector; spot aim
    direction), `:range` (point/spot falloff, default 10),
    `:inner-deg`/`:outer-deg` (spot cone, defaults 30/35),
    `:shadow-bias` (per-kind default 0.002 directional / 0.0009
    spot), `:shadow-strength` (default 0.4); plus scene-global
    `(fbl.render/set-ambient! [r g b])` and `(fbl.render/set-gamma!
    on)` (the demo tones needed both). Harness hookup: per-frame
    uploads (setDirLight/setPoints/setSpot or disableSpot/setGamma)
    after runFrame; `hookupOf` re-derives every frame so light-set! IS
    the moving-light protocol (the shadowmap arrow keys and the
    shadow-boxes sweep both flow through light-set!).
  - The shadow pass now owns the rig's caster slot: hookup casters
    build the renderer caster per frame — directional fromBounds along
    the light dir, spot fromSpot rastering STRAIGHT DOWN at the bulb's
    ground point with a 150 deg frustum (the shadow-boxes coverage
    pattern, recorded in the session-5 notes: aim down, not along the
    axis, whenever the lit region is omni-ish). Per-frame setShadow +
    setShadowStrength after the pass (the session's set-once-trap
    rule); a removed caster degrades the compare to shadowless. The
    default static rig path (no script lights) keeps its set-once
    latch and is pixel-verified unchanged (gltf-view).
  - `src/lit_shader.zig`: setDirLight (directional slots + ambient,
    leaving point/spot/shadow untouched) and disableSpot (fixed-slot
    off path, no recompiles). `src/camera_api.zig`: orbit props accept
    :yaw/:pitch (agent fill flagged for veto; the ports' initial
    framing needed it).
  - ANIMATION surfaced by the shadowmap port (agent fill flagged for
    veto): `fbl.render/anim-count` + `fbl.render/anim-frame!` over new
    optional asset-store AnimHooks — the host (GltfStore) loads
    ModelAnimations at load time and applies poses; frame is a
    script-owned counting value the host wraps at keyframeCount (the
    demo's per-frame advance). Engine suite covers the cfuns with
    stub hooks (count 0 without hooks; panics; invalid handles/
    indices). The harness also gained the robot.glb texcoord fixup
    (zeroed texcoord VBOs for meshes without TEXCOORD_0 — the
    shadowmap session's ES2 no-VAO fix, now harness-side so any
    asset gets it on web).
  - Ports: examples/shadowmap and examples/shadow-boxes are pure
    Janet scripts (Zig side = one host.run call; shadow-boxes passes
    its dark clear_color as host Opts data). Platform/cube/ground/box
    meshes are four generated unit-cube GLBs
    (assets/examples/cube-*.glb, tools/gen-cube-glbs.py committed for
    provenance; sizes/tints via entity :scale + baseColorFactor).
    GLB gotcha earned: the chunk header is (length, type) — the first
    generator wrote (type, length) and cgltf rejected every file.
    FABULA_SHOT verified: shadowmap = platform + cube + animated
    robot + shadow tracking the light (240 vs 241-frame diff 4.5k px
    in the robot region = the dance runs); shadow-boxes = dark room +
    sweeping spot pool + shadows + bulb marker, dark clear restored.
    FABULA_SHADOWS=0 differs in both (9.7k / 27k px). Web: bundles
    rebuilt no-asyncify with the ports' assets preloaded; headless
    Chromium screenshot VERIFIED for both (shadow-boxes pool +
    shadows; shadowmap robot lit over the platform) — the web-model
    console lines show all five Robot_* animations loading. Bench
    numbers for the hookups not taken yet — the ports run the same
    fixed-slot uploads the earlier demos did; no per-frame
    allocations added.
  - Engine gates: zig build test (2 hookup suites + 1 anim suite),
    pinned zig fmt clean, ReleaseSafe native, scripts/wasm + web-guard
    green; native screenshots re-verified for gltf-view/input-demo/
    physics-shapes (unchanged).
  - Gaps the ports surfaced (journal-recorded, not worked around):
    - Batch-view port DEFFERED to its own session: static geometry
      batching has no protocol surface. A script can load glTF meshes
      but cannot read their vertex/index data nor upload a baked
      mesh — needs the human's sign-off on a mesh/batching cfun set
      (the pre-Phase-4 Zig demo keeps proving the rig meanwhile).
    - DrawModelEx tints (the raylib example colored platform/cube/
      robot per draw) have no protocol knob: colors live in the GLB
      materials. The robot renders its own glTF colors, not the RED
      tint.
    - FABULA_SHADOWDBG depth-map overlay stays host-debug (the
      shadow-boxes port has no mesh-overlay draw path; same gap
      class as the navmesh debug surface).
    - Engine hookup picks ONE directional/ONE spot (the shader has
      single slots; the budget default rig holds). Scripts adding
      several directionals get first-enabled-wins, documented.

- Post-item-6 decision (user call, 2026-12-07): the cube GLB assets
  shipped with the ports are a rejected workaround. Because Janet has
  no mesh-generation surface, the port demos needed committed baked
  files to draw boxes — exactly the boilerplate the reset kills. The
  roadmap item 6 now carries a NEXT block: a primitive-mesh protocol
  surface (fbl.render/gen-mesh! spec + optional color over a harness
  hook) that makes the ports look/behave like the Zig originals, then
  deletes assets/examples/cube-*.glb and its generator tool.

- Phase 4 item 6 close-out (2026-12-08) — the primitive-mesh surface +
  the batch-view port, all in one pass (roadmap items batched per the
  "one session each, or batched" rule; next session is 7).
  - `fbl.render/gen-mesh! spec color?` -> mesh handle (agent fill
    flagged for veto in protocol.md): spec tuples `[:cube w h d]`,
    `[:plane w len resX resZ]`, `[:sphere r rings slices]`,
    `[:cylinder r h slices]`; optional color is the material albedo
    tint, rgb floats 0-1 (default white). Engine side is PURE
    (render_assets: GenSpec validated, handle allocated, hook called);
    the harness GltfStore builds the GPU side via rl.GenMesh* +
    LoadModelFromMesh, tints through maps[MATERIAL_MAP_ALBEDO].color
    (DrawMesh feeds colDiffuse — the DrawModelEx tint path) and puts
    the model in the same store as load-gltf, so :mesh entities, lit
    shader, bounds, stats and unload all reuse the loader paths. No
    hooks in a build: the cfun raises cleanly.
  - `fbl.render/bake! instances` -> mesh handle (agent fill flagged
    for veto): the batch-view protocol question answered high-level —
    instances are `{:mesh handle :pos [x y z]}`; an instance expands to
    every mesh of its handle (batch-view lays 16 instances of the
    fixture = 528 sources). render_batch.batch stays the merge engine
    (per-source-handle batch runs, material-grouped, u16 chunk split);
    each uploaded chunk draws with a material POINTER borrowed from
    its source model. The engine asset store pins: entries gained
    `deps` retained at bake, released with the baked handle, so the
    borrowed GPU data outlives the batch; release order is verified by
    the store test (baked first, then sources). Baked handles are not
    bake sources (the merge needs per-mesh material layouts).
  - `(fbl.render/mesh-bounds handle)` (agent fill flagged for veto,
    read-only): scene-space `{:min :max}` through an optional third
    loader hook; the batch-view sizes its instance grid and camera
    from it (the Zig demo computed this raylib-side).
  - THE REAL BUG of the session (found by pixel-diffing the port
    against a fresh worktree build of the pre-port Zig demo; worth
    keeping): the bake hook's `defer free(owned)` freed the slice the
    bakes map kept — every draw then read dangling BakeMesh entries:
    one chunk drew, the other vanished (4 tiles of 16), material
    pointers drifted to 0 by frame 3 and DrawMesh segfaulted. The
    first native screenshot had the whole grid corrupt with only
    chunk2 visible; the fix is "the bakes map owns the slice; the
    unload hook frees it after UnloadMesh" plus a store test for the
    same aliasing class (never keep an alias into scratch the same
    fn frees — the render-batch aliasing lesson, now repeated one
    layer up).
  - Port fix in the script: Janet division is exact — the grid row
    needs `(math/floor (/ ig grid-side))`; the Zig `usize /` integer
    division silently produced a diagonal staircase layout (verified
    entry-by-entry with a temporary bake-entry dump; not a Janet
    ratio gotcha — checked with a one-off probe, plain numbers).
  - Harness fix the ports exposed: a script light rig with NO caster
    (points only, e.g. FABULA_LIGHTS>0 in batch-view) skipped
    pass.begin but still rasterized the depth pass into whatever was
    bound — the main framebuffer. The pass now skips entirely when
    the hookup has no caster (with a shadowless-compare degrade when
    a caster was previously set). Point-only light rigs are safe.
  - Ports: batch-view is a pure Janet script (Zig = host.run +
    batchview/lights setup cfun reading FABULA_LIGHTS, the env datum
    a script cannot read); loads the fixture, sizes the 4x4 grid from
    mesh-bounds, bakes 528 objects -> 2 draw calls (chunk split at
    the u16 index space), HUD with live draw-call stats, script
    orbit camera + grid + point-light A/B via light-add!/light-set!.
    shadowmap/shadow-boxes spawn their boxes via gen-mesh! (the
    committed cube GLBs and tools/gen-cube-glbs.py are deleted);
    verified by FABULA_SHOT pixels: batch-view matches the Zig
    original's 4x4 layout at the same camera math (entry dump +
    occupancy histogram of the merged mesh during diagnosis),
    shadowmap robot/cube/shadow intact, shadow-boxes pool sweep
    intact.
  - Web: batch-view bundle is a harness bundle (features_off, rAF no-
    asyncify, janet + rmodels, fixture + scripts preloaded, 1.56 MB);
    the dangling-slice bug crashed it first ("memory access out of
    bounds") and passes after the fix; headless Chromium screenshots
    verified for batch-view (full grid, HUD 528->2) and both shadow
    ports (robot shadows; dark room + pool) with zero Uncaught/
    RuntimeError lines. web-guard contracts updated: shadowmap/
    shadow-boxes/batch-view joined NO_ASYNC + SCRIPT_ONLY.
  - Gates: zig build test (gen/bake/bounds store suite + api cfun
    suite + three evalFile port gates incl. the bake-entry path),
    pinned zig fmt clean, scripts/check green (tests + ReleaseSafe
    native + all 10 wasm bundles + web-guard). Engine module stays
    raylib-free (the CI guard holds; render_batch rides the engine
    module as before).
  - Leftover notes for later sessions: cross-handle material dedup in
    bake! (one batch run per source handle today; a level glued from
    several assets merges per handle), baked-handle-as-source stays
    unsupported by design, robot.glb per-draw tint still impossible
    (tints live in materials), FABULA_SHADOWDBG/navmesh-overlay debug
    surfaces remain host-debug (no mesh-overlay draw path), and the
    port's camera fovy is the harness 50 vs the old demo's 45 (framing
    knobs stay harness data, not protocol).

- Post-item-6 flag (user, 2026-12-08): the gen-mesh! spec shape
  (tagged tuple [:cube w h d]) reads non-idiomatic to the human; a
  map-first reshape is THEIR refactor, tracked as roadmap item 6.x ->
  step 11 (next session may not touch it). Scope when reached: the
  spec parser (one place, src/render_assets_api.zig genSpecOf), the
  protocol render/ entry + veto flags, regenerated editor stubs, and
  the shadowmap/shadow-boxes scripts' cube-spec call sites; the
  engine-side GenSpec (host-hook data) survives any spec-shape change.

- Post-item-6 flag, widened (user, 2026-12-08): not just gen-mesh!'s
  spec — ALL tagged-tuple data shapes in the cfun surface go map-first
  (roadmap step 11; the AGENT refactors, human reviews). The audit so far finds
  two: gen-mesh! spec (agent fill) and fbl.phys/body-add!'s :shape
  prop ([:box hx hy hz] — the user's later call: amend protocol.md's
  phys entry right along with the code, no approval ceremony).
  Number tuples for transforms/colors stay tuples per the protocol
  design rule; only variant encodings change. Scope: the shape/spec
  parsers (render_assets_api genSpecOf, phys_api shape parse), the
  protocol render/ + phys/ entries with veto flags, regenerated
  editor stubs, and the port call sites (physics-shapes, nav-physics,
  shadowmap, shadow-boxes).
- Phase 4 step 7 (2026-12-08) — NetREPL native.
  - src/netrepl.zig: non-blocking TCP listener threaded into
    Engine.runFrame (accept + drain per frame, polled BEFORE the frame's
    script work so erroring frames still feed it and eval'd lines affect
    the same frame). Never blocks. Line protocol (netcat/telnet
    friendly): form + \n -> "= <printed result>" or "E <message>".
    Implemented over raw Linux syscalls: std networking moved behind the
    std.Io surface, which the engine does not carry; Linux-primary per
    architecture.md, web gets the WebSocket bridge in step 9 (wasm side
    is a stub; all wasm bundles compile netrepl=off).
  - Reply printing: janet_pretty (the REPL's own printer, one-line,
    NOTRUNC) with an "= " prefix; janet_to_string/janet_description both
    print structs as "<struct 0x...>" heap pointers, useless over a
    line protocol — verified empirically against a live eval of
    (fbl.render/stats). E replies come from a new engine.lastError()
    capture (module-level buf, set by Engine.eval alongside the
    existing fbl.logError).
  - TOGGLE DESIGN (user drove): "a gamer pays for nothing they don't
    use" -> the server is a build-time feature, not runtime cruft.
    features.netrepl (build.zig -Dnetrepl, default true in this repo —
    dev+tests+demos all use it; scripts/wasm feature stubs all false).
    false compiles ZERO server code (comptime gate in boot/runFrame/
    shutdown; the Engine.repl field remains as an 8-byte null pointer —
    no analyzed code behind it). Proof of absence: the netrepl protocol
    string literal is present in the on-binary and absent from a
    -Dnetrepl=false build. Phase 6 game template defaults the shipped
    artifact to off (packaging session). Runtime knobs live at the
    harness level like the other FABULA_*: FABULA_REPL=0 disables the
    listener this run, FABULA_REPL_PORT rebinds (default 9360).
  - Gotchas recovered from the prior (reset) attempt's journal record
    (found in an unreachable commit's journal.md — the live repo journal
    had lost it with the reset; kept the lessons verbatim): network
    byte order for sin_addr (0x0100007f not 0x7f000001), SO_REUSEADDR
    for TIME_WAIT rebinds, janet_dostring scans for NUL (line buffer
    terminated by hand), and range-free buffer clears leave the inbound
    buffer un-drained (drain by hand via dupe-tail).
  - Zig-side notes for this session: Engine.eval takes [:0]const u8, so
    the trimmed line is re-based to buffer start with copyForwards
    (trim may overlap its source) and re-terminated before eval.
  - Gates: zig build test (engine suite all pass, incl. the socket
    round-trip: connect / eval result / error path / connection stays
    usable; fmt clean), scripts/check green (ReleaseSafe native + all
    10 wasm bundles + web-guard), and a LIVE probe against
    fabula-input-demo: (+ 40 2) -> "= 42", (fbl.render/stats) ->
    "= {:draw-calls 0 :fps 60 :meshes 0 :triangles 0}",
    (error "probe-boom") -> "E probe-boom"; FABULA_REPL=0 and
    -Dnetrepl=false both refuse connections with the listener absent.
- Same-day amendment (user: "the README example should focus on this;
  I use conjure and nvim"): Conjure compatibility.
  - Conjure's janet client (conjure.client.janet.netrepl) speaks the
    spork netrepl WIRE protocol — 4-byte LE length prefixes + payloads,
    0xFF/0xFE control prefixes (spork msg.janet) — NOT the plain line
    protocol of the first netrepl commit. Read the sources (conjure
    fnl/conjure/remote/netrepl.fnl + transport/netrepl.fnl +
    client/janet/netrepl.fnl, spork netrepl.janet + msg.janet; the
    protocol text in those files is the spec).
  - Protocol derivation worth keeping: Conjure's decoded chunks pop its
    request queue FIFO, so each inbound message must produce exactly
    the spork chunk pattern: per eval cycle the client sends
    [0xFF (parser/where ...), 0xFE "source path", code] and reads
    [0xFF reply, "" flush, prompt, RESULT, prompt] — the RESULT must be
    the 4th chunk of the cycle or it never reaches the buffer. Empty
    flushes and prompts are LOAD-BEARING for alignment, not cosmetic.
    RESULT = captured print output + pretty value (spork merges dyn
    :out; the merge is what makes (doc ...) / (print ...) reach the
    client).
  - src/netrepl.zig: per-connection dialect auto-detection (bytes 1..3
    of a frame length word are zero; ASCII text never is; a newline
    before four bytes = line mode). Line mode unchanged for netcat.
    Framed mode: bare first payload = client name (reply prompt),
    0xFF = out-of-band eval (reply chunk keeps alignment), 0xFE =
    alignment chunks only, bare code = eval ([RESULT, prompt] out).
  - Default port 9360 -> 9365 (spork/Conjure default): :ConjureConnect
    binds with zero config. FABULA_REPL_PORT still rebinds.
  - Eval wrapper: `(do (def _out @"") (def _v (with-dyns [:out _out
    :err _out] (do CODE))) [_v _out])` returns [value captured-out];
    the reply chunk concatenates captured-out + janet_pretty(value).
    Gotcha: one parens error ("unexpected form - did you intend to use
    defn?") and one missing closing paren both cost a cycle — the
    parse error text of the wrapper is the diagnostic, read it.
  - Debug-forensics story (worth keeping the method):
    fbl.readFile's fseek/ftell read returns EMPTY on /proc/net/tcp
    (procfs st_size=0) — in-test TCP-state probes need fopen+fread.
    That probe showed the real failure: the client's TCP send queue
    held the eval-2 batch unacked with a retransmit timer — Nagle +
    delayed-ACK. Conjure sends 3 back-to-back frames per eval; a
    client without TCP_NODELAY stalls behind the delayed ACK (the
    first 4-byte header goes out, the rest is held in the send queue).
    Real clients are fine (libuv sets TCP_NODELAY). Test clients must
    set TCP_NODELAY too (now in connectPort) and poll readers need a
    breather (1 ms nanosleep on EAGAIN), not just a fast loop.
  - Zig gotchas hit en route: allocSentinel puts the NUL at allocation
    end, not at your slice's end — set it explicitly before
    `buf[0..len :0]`; [*c]JanetBuffer needs .* field access; a stale
    crashed test process HOLDING a listen socket silently skips the
    round-trip tests (bind fails -> engine.repl null -> SkipZigTest):
    the round-trip tests now bind a dedicated test port 9366 so a
    stray listener FAILS them loudly instead.
  - Gates: engine suite 86/86 (line round-trip + framed "Conjure
    emulation" round-trip: two consecutive cycles drift-free, error
    path, print-capture path, callback-slot binding asserted), fmt
    clean, scripts/check green (tests + ReleaseSafe native + 10 wasm
    bundles + web-guard), LIVE probes: python Conjure-emulation against
    fabula-input-demo (default port 9365: stats struct, 42, print
    capture, error text — each the 4th chunk of its cycle) and REAL
    headless nvim + conjure (127.0.0.1:9365 connected; (fbl.render/
    stats) and (+ 40 2) in the conjure log). README netrepl section
    rewritten around the Conjure/nvim workflow.
- Same-day follow-up (user: live-tuning vars weren't taking effect with
  Conjure, plus stderr spam on every eval): REPL semantics rework.
  - The first eval wrapper wrapped the code in an extra (do ...) with
    with-dyns: (def speed 20) inside it created a LOCAL binding that
    shadowed the game's (re-defs/defs did not reach the env the game
    loop reads). Janet semantics check: (eval form) also lands defs in
    a throwaway CHILD env (sets propagate through the proto chain,
    defs do not), and (protect (thunk)) runs the form in yet another
    child — the exact pattern janet_dobytes avoids by setting
    fiber->env on the fiber it continues.
  - evalWrapped now parses the code chunk and compiles each top-level
    form with (compile form (curenv) "netrepl"), running it in an
    explicit (fiber/new thunk :e) with (fiber/setenv fiber _env) —
    spork REPL semantics: top-level var/set/def from the REPL mutate
    the engine env the game shares (user's tune-the-var workflow).
  - Spork-style out capture without with-dyns: :out/:err go DIRECTLY
    into the env table (put _env :out buf, restoring after), because
    with-dyns bindings are not visible to the eval'd forms' child
    fibers. Errors: compile failures come back as @{:error ...}
    structs and runtime errors end the :e fiber with status :error —
    both reply as text and NEVER reach Engine.eval's stderr path, so
    the per-eval "bad slot #0" parser/where noise (Conjure's 0xFF
    out-of-band form evaluated against our non-parser env) is gone
    from the console while Conjure still gets its (discarded) reply.
  - Zig gotcha that ate a cycle: std.fmt.bufPrint with a composite
    format string over ++ pieces threw and silently substituted the
    static fallback (a parse-truncated 48-char wrapper was what the
    engine received); the pieces are now concatenated by explicit
    memcpy, and the chunk code is embedded via a janetStringLiteral
    escaper (\xHH for control bytes) consumed by a janet-side parser.
  - Gates: engine suite 86/86 (framed round-trip now asserts the user
    workflow: var 10 -> set 20 -> read 20 -> def 30 -> read 30 across
    separate evals, plus error text and print capture), fmt clean,
    scripts/check green, live probes: var/set/read/def/read all reply
    correctly over the real wire with ZERO stderr lines, and real
    headless nvim + conjure: (set rp-speed 55) -> 55, rp-speed -> 55
    in the conjure log.
- Same-day follow-up (user: "(def speed 8) redefs the var but the game
  never fetches it"): Janet cell semantics, documented, not fixed by
  design. Probe: (set speed 9) on a var reaches the game's
  already-compiled fn (same cell) — (def speed 8) allocates a NEW
  binding (repl sees 8, compiled code keeps 9) — (setdyn 'speed 7) no-
  ops on module bindings. Standard Janet REPL behavior, same in spork;
  no honest way to re-route compiled refs. Live-tuning convention
  documented in README (netrepl section) and scripting.md ("Live
  tuning"): tunables are (var ...) retuned with (set ...), or grouped
  @{...} tables retuned with (put ...). Docs-only change; gates rerun
  not needed (no code), fmt not applicable.
- Docs amendment (user call): user-facing docs (README, scripting,
  roadmap) no longer name any particular editor client — they describe
  the underlying layers: the engine netrepl server speaking the spork
  netrepl protocol, connectable by any spork-netrepl client (spork's
  own client is the usage example); journal history above keeps the
  original session wording.
- Phase 4 step 8 (2026-12-08) — hot-reload.
  - Ground truth won by probes before design (the scripting.md note
    said "module cache" without saying WHERE it is): Janet 1.43's
    cache is the `module/cache` env binding (boot.janet; the
    `(dyn *module-cache* module/cache)` default falls back to it, and
    the plain `dyn` is nil in this engine), keyed by canonical script
    paths. Engine probes proved the stale-copy behavior directly:
    rewrite `mod.janet`, `(import mod :as k2)` still binds the OLD
    values. Also verified there: `os/mtime`/`os/stat` DO NOT exist in
    Janet 1.43 (no stat at all), so the watcher stats through a libc
    seam; dyns persist across engine evals (the `(setdyn ...)` guard
    pattern is real); defs from a separate eval survive a main
    re-evaluation (env survival is real).
  - `src/reload.zig`: `fbl.game/reload!` (sets a pending flag, applied
    at the NEXT runFrame start — same boundary as the netrepl poll, so
    a script update's reload! call never re-enters mid-frame) + the
    reload op + the mtime watcher.
  - Reload op: (1) drop `module/cache` entries whose key starts with
    the scripts root (game modules only; the `fbl/<ns>` stubs and
    system modules stay cached), (2) `scene_api.reset()` — active
    scenes run :destroy in stack order, pending transition dropped,
    factors/registrations cleared so (3) the re-evaluated main's
    `register!`/`switch!` commit the FRESH closures. Without the scene
    teardown the re-registration would throw "already registered" and
    the running scene would keep the old functions forever — the
    reset is what makes "re-definitions replace" true in a running
    game (agent decision flagged for veto in protocol.md game/).
    Entities return through the re-created scenes' :create. Engine
    failure semantics: a broken edit fails that one reload with the
    error logged (harness red-hint frame) and the window keeps
    running; fixing the file reloads cleanly (live-verified both
    halves with an `(error ...)` append).
  - Watcher: main + module-cache entries under the scripts root
    (rebuilt after every reload, so newly imported modules join the
    watched set), stat every 30 frames (~0.5 s), mtime change ->
    pending -> the same reload path. Native only, and it RIDES
    features.netrepl: `-Dnetrepl=false` (game releases) strips the
    server AND the watcher together; the reload! cfun itself binds
    always (it panics without a scripts root) so the regenerated
    editor stubs advertise the surface uniformly. wasm: the comptime
    gate removes the stat seam and the watcher entirely (the glibc
    struct stat is only analyzed under the gate).
  - Harness wiring: Engine.boot gained `.scripts`/`.main`; host.run
    passes both. Engine tests: reload! path (cache drop proven by the
    dep/value flip 1->2, scene rebind proven by the re-created :world,
    env survival proven by a def from a separate eval), watcher path
    (poll_every=1, file change with NO reload! call reloads, a second
    quiet frame does not), no-root panic. Fixture scripts committed
    under assets/test/reload/scripts (main that imports dep and
    registers one scene; dep flips its value per edit; tests restore
    the committed content).
  - Docs: protocol.md game/ entry amended (reload semantics + watch,
    flagged for veto), scripting.md gained a Hot reload section
    (module-cache drop, what survives, state-reset rule, broken-edit
    rule, netrepl workflow), stubs regenerated (fbl.game/reload!).
  - Probes worth keeping: module bindings in a module env are
    SYMBOLS, not keywords — a `(get (require "fbl/game") :reload!)`
    lookup silently returns nil and wasted a debug cycle; use
    `(get ... 'reload!)`. Janet top-level forms compile one at a
    time, so `(do (import mod :as k) (k/v))` fails compile-time
    (k/v isn't in the env yet) while the same two forms on separate
    lines work — mirrors how scripts import at file scope.
  - Live gates: fabula-input-demo over the real wire — (fbl.game/
    frame) counting, (fbl.game/reload!) -> nil -> next frame applies,
    frames + input bindings + stats all healthy after reload, console
    shows ZERO script errors; broken-edit round (append (error ...)
    to main): the watcher's reload fails with the console error line,
    frames keep advancing, restored file reloads cleanly.
  - Gates: zig build test 90/90, fmt clean, scripts/check green
    (tests + ReleaseSafe native + all 10 wasm bundles + web-guard;
    the link-time "unexpected LLD stderr" warnings predate this
    session, verified by a stash A/B).
- Same-day follow-up (user ask: "should we add an error message on
  screen when script goes banana?") — sticky reload-failure hint.
  - The one-frame red hint had a hole: while broken, no LATER frame
    fails (no active scene runs callbacks), so the window went blank
    with no on-screen explanation after the failing frame. The
    message now persists: reload.State carries the last failure
    (engine.lastError through the new evalFile capture; a
    scene-callback failure falls back to a plain line), cleared by
    the next applied reload that succeeds.
  - Harness draws `hot-reload failed: <message>` in red below the
    transient script-error hint. Engine.evalFile now captures via
    captureEvalError (log + lastError) so the hint is the same text
    the console gets.
  - Verified: engine gate test (break main -> failing frame + sticky
    message naming the probe error -> healthy frames keep it ->
    healed reload clears it), live demo round: broken save logs the
    parse error, window shows the sticky line, fixed save recovers
    with no further console errors. scripts/check green (91 tests).
- Same-day policy note (user question: shared game code across
  projects): one scripts root per game. Imports resolving outside the
  root (engine-owned scripts/lib, jpm-installed libs) run fine and
  stay outside the reload boundary by design; `../` cross-project
  imports are NOT a supported practice (docs/scripting.md Modules
  section now says so).
- Phase 4 step 9 (2026-12-08) — Web script hot reload; the bridge netrepl
  attempt REVERTED on the human's call.
  - The first step-9 attempt (netrepl over one WebSocket to a
    byte-transparent Python bridge piping Conjure's TCP) worked
    end-to-end (gate + real nvim+conjure eval inside the browser
    engine) but was rejected as the workflow: the human does not want
    a proxy tool on the web dev path — editors stay on native games'
    TCP netrepl, web gets the hot-reload loop instead. The three
    bridge commits (feat 078385fd + two fixes) are reverted in
    git history; this entry is the current truth for "web".
  - Web shape: the bundle's shell (scripts/wasm → $TMP/hotreload.js
    via emcc --post-js in BUNDLE/BUNDLE_NO_ASYNC) polls every game
    scripts file over the plain repo-root server (1 s, If-Modified-
    Since against python http.server's 304s), compares content with
    the bundle's virtual-FS copy, and FS.writeFile's any save in.
    The ENGINE side is the untouched native machinery: reload.zig's
    mtime watcher now also runs on wasm (stat() over Emscripten's
    libc/MEMFS, musl struct stat layout PROBED with offsetof — sizeof
    96, dev 0/mode 4/nlink 8/uid 12/gid 16/rdev 20/size 24/blksize
    32/blocks 36/atim 40/mtim 56/ctim 72/ino 88; watch the tv_nsec
    u32-at-8-inside-timespec trap for hand-rollers) — MEMFS bumps
    mtime on FS.writeFile, the watcher reloads, scenes rebind. No new
    protocol surface, no JS→engine plumbing beyond the FS write.
  - Semantics kept identical to native: applied at the next frame
    start, module-cache drop + scene teardown + fresh register!,
    sticky `hot-reload failed:` hint on broken edits, applied reloads
    log `fabula: hot reload applied` (new, both platforms).
    watcherOn(): native = features.netrepl (unchanged); web = always
    on (dev bundles). -Dnetrepl=false native releases strip the
    watcher as before; web watcher shipping policy lands with the
    Phase 6 packaging session.
  - Serving shape (README): `python3 -m http.server 8000` from the
    REPO ROOT and open /zig-out/web/<bundle>.html — the poller
    fetches the SOURCE files next to the bundle, so saves are picked
    up without any build step; no copy staging, no proxy.
  - Gate: scripts/web-hotreload (appends a probe print to
    physics-shapes' main over the running page, asserts poller's
    `hot reload source changed` + the re-evaluated main's print + two
    `hot reload applied` (save and restore), restores the file, no
    committed-content edits left). Physics-shapes chosen: NO_ASYNC
    rAF loop (this chromium's headless never runs ASYNCIFY bundles).
  - Gates: zig build test 91/91 (native watcher behavior unchanged),
    fmt clean, scripts/wasm + web-guard green on all 10 bundles,
    scripts/web-hotreload green save→reload→re-eval→fix→reload.
    Native netrepl untouched: the revert restored it exactly; README
    NetREPL section is native-only again and the Web section
    documents the hot-reload loop.
- Same-day follow-up (user's serve tooling): the user serves
  `npx http-server zig-out/web -g` and does not want python anything
  on the web path. The first hot-reload build polled /examples/...
  which does not exist under a zig-out/web-rooted server (the user's
  console screenshot: all polls 404) — fixes:
  - scripts/wasm creates zig-out/web/examples -> ../../examples
    (relative link): a zig-out/web-rooted server reaches the REAL
    source files through it, so saves propagate without any build
    step AND without copy staleness. Verified byte-level: node's
    http-server serves through the link (200), python http.server
    too, and serving the repo root also still works (link bypassed).
  - In-browser verified with the USER's exact command
    (npx http-server zig-out/web): save -> poller line -> probe print
    from the re-evaluated main -> 2 applied reloads.
  - README web section now documents the npx workflow; the gate
    (scripts/web-hotreload) serves zig-out/web via npx http-server
    (python dropped) and refuses to run without the link.
- Same-day follow-up 2 (user screenshot: working reloads show
  "fabula: hot reload applied" as a red ERROR entry in Firefox):
  fbl.logLine went to stderr and emscripten maps stderr to the
  browser console's error class — status lines read as failures.
  logLine now takes stdout on web (info class: reload applied /
  source changed / no bridge / sessions); logError stays stderr
  (real failures stay red). Native unchanged (stderr diagnostic
  channel, journal's redirection/stdbuf lessons). Verified in
  chromium: INFO-class for both reload lines, zero error-classed
  fabula lines, probe print intact. Also noted for the raylib-upgrade
  session from the same screenshot: raylib's PLATFORM_WEB calls the
  deprecated Element.setCapture() — another upstream cosmetic, with
  the known ES2 vertexAttrib warnings.
- Phase 4 step 11 (2026-12-08) — agent refactor: all tagged-tuple data
  shapes in the cfun surface go map-first, plus the user's process
  policy: code and scripts carry no project-phase or working-session
  references (minimal human-focused comments; docs/** untouched).
  - gen-mesh! spec -> a map: {:kind :cube :size [w h d]} with the
    same params per kind (:plane [w len res-x res-z], :sphere
    [radius rings slices], :cylinder [radius height slices]); parser
    render_assets_api genSpecOf reads :kind + :size, the tuple form
    throws.
  - fbl.phys/body-add! :shape -> {:kind :box :size [hx hy hz]}
    (sphere [r], capsule [half-height r], cylinder [half-height r]);
    shapeOf reads :kind + :size through the validated readVecN path,
    and the :mesh guard message drops the phase reference (mesh
    shapes are just "not supported yet").
  - Call sites: physics-shapes (pyramid, floor/wall/ramps, drops,
    balls), nav-physics (floor/obstacles/crates), shadowmap +
    shadow-boxes (cube-spec is now (fn [v] {:kind :cube :size v})).
  - protocol.md render/ + phys/ entries amended in place (shape list
    map-first; the :mesh note now says "not in the parse surface
    yet"); editor stubs regenerated. The regen also re-synced a
    pre-existing docstring drift in scripts/lib/fbl/game.janet
    (reload!'s docstring had changed without a stub regen).
  - Number tuples stay tuples ([x y z], [x y z w], [r g b]) per the
    protocol's transform-data rule; only variant encodings changed.
  - Comment cleanup pass: phase/session/roadmap/journal/agent-fill
    mentions removed from src (module headers, host, netrepl/reload/
    lit_shader/render_shadow/nav_api/light_api/render_assets),
    build.zig, engine test names, every example (Zig + Janet
    headers), scripts/wasm, scripts/web-hotreload, scripts/web-guard.
    The FABULA_PROBE "gate lane" and triangle "gate" wording stays
    (project vocabulary, not session history).
  - Gates: fmt clean, zig build test 91/91, ReleaseSafe native builds,
    scripts/wasm (10 bundles) + web-guard green, scripts/check ok.
    All nine script examples smoke-ran natively with FABULA_SHOT
    screenshots eyeballed (shape demos render as before). Noted for
    CI-noise readers: zig build test sometimes prints a "failed
    command ... --listen=-" line while exiting 0 — pre-existing on
    the unchanged baseline too (verified via stash run).
- 2026-12-09 — Phase 4 review of the Janet runtime and resource lifetime.
  - Invalid input maps leave active bindings and action IDs intact.
    Scene registration rejects duplicate names across keyword, symbol,
    and string keys. Invalid registrations release temporary memory.
  - Queued scene transitions still run after an update error. Scene
    teardown calls every active destroy callback and clears the stack.
  - Boot and reload use the same script configuration. File paths are
    passed directly to Janet, and reload honors a custom main path.
  - Failed mesh bakes preserve the source assets. Shutdown releases
    baked meshes and their sources while the graphics context is open.
  - Gates passed: 267 tests, ReleaseSafe native build, all 10 WASM
    bundles, web guard, native batch-view render and shutdown, and
    Chromium save and restore through `scripts/web-hotreload`.
- 2026-12-09 — Engine review follow-up.
  - `fbl.input/configure!` now matches the protocol. Existing callers
    can still use `fbl.input/configure`. Examples and editor stubs use
    the new spelling.
  - Reviewed the renderer, assets, ECS, physics, navigation, input,
    scripting, host, and build tooling. Findings and proposed fixes
    are on PR #27.
  - `scripts/check` passed. Native probes confirmed the texture lifetime,
    entity validation, and multi-soup navigation findings.
- 2026-12-09 — Resolved the engine review findings in PR #27.
  - Validate draw, mesh, physics and camera inputs before changing live
    state. Failed entity and physics spawns leave their stores intact.
  - Rebase local navigation indices per soup and keep the current mesh
    on bake failure. Release textures with their models and clean up
    partial render and navigation allocations.
  - Keep scene and physics stages running after an update hook error.
    Reload replaces the hook. Cache mesh bounds and match shadow
    casters to active shader slots.
  - Feed gamepad buttons, buffer unfinished NetREPL replies, and retry
    web reload after missing files. Document local glTF transforms and
    the native Linux support boundary.
  - All 270 tests and all ten WASM builds passed. Chromium passed a
    save and restore and resumed after a temporary HTTP 404. Native
    probes confirmed the recorded navigation, entity and texture fixes.
  - All ten native examples matched the pre-PR screenshots on frame
    120 with the same fixed 60 Hz step. The old 51 GiB local Zig
    cache was removed before rebuilding.
- 2026-12-09 — Phase 4 step 10, Robot Arena.
  - The Janet game uses mouse aim, a follow camera, and the robot GLB
    for walk, jump, punch, and death. The first frames of Robot_No
    serve as a damage reaction. Six capsule enemies follow navmesh
    routes, steer away from each other, and collide with walls and
    other capsules. Health, hit timing, score, and restart live in
    the scripts.
  - The example exposed three engine bugs. Mouse bindings required an
    axis map, physics entities could not store script data, and
    batched rendering discarded the index pointer needed by raylib
    to draw indexed triangles. The fixes keep the current API.
  - Punches check a script-owned range and cone, then raycast for
    line of sight. A future overlap query could replace the target
    scan and support triggers. Animation names and frame counts would
    remove the need for clip indices and frame limits copied from
    the asset. A rotation constraint for driven bodies could keep
    capsule agents upright without relying on angular damping.
  - `scripts/check` passed, including all eleven WASM bundles.
    Native input probes verified movement, jump, damage, death,
    capsule contact, blocked punches, knockback, a 6/6 win, restart,
    and NetREPL reload. Chromium rendered the arena, ran keyboard
    and mouse input, and reloaded an imported module on edit and
    restore.
  - Native follow-up. The mouse ray kept updating during swings while
    the player script held its facing. Aim now follows the mouse
    during punches, damage, and after victory. Native probes confirmed
    that a punch uses the facing at impact and that the reticle tracks
    while the X11 cursor is hidden. `scripts/check` passed.
  - The separate freeze while walking occurred on a touchpad with
    libinput Disable While Typing enabled. This filter can suppress
    pointer motion while physical clicks still work. The player
    reported a round without the freeze after the X11 setting was
    turned off for the session.
  - Enemy removal and mesh creation could drop the whole shadow pass
    for one frame. The host now tracks changes to mesh entities and
    refreshes bounds before rendering shadows. In native frame captures,
    both events left the static blocker's shadow pixels unchanged.
  - Robot Arena now follows the feles-tales split between scene
    lifecycle, entities, and HUD. Combat, enemy steering, and player
    animation live in small modules. Native probes passed for combat
    and hot reload of the nested animation module.
  - Enemy robots use shared body and head meshes with invisible
    capsule colliders. A status light shows windup, damage, and stun.
    Native frame captures confirmed that the meshes cast shadows.
    Native probes also confirmed collider tracking and mesh cleanup
    when all six enemies were defeated. The tests, native build, and
    all eleven WASM bundles passed.
  - Robot Arena registers the arena, round, HUD, and debug overlay
    as separate scenes. The default stack starts the arena, round,
    and HUD. B starts or stops the debug scene. R resets gameplay
    inside the round scene and keeps the arena and overlays active.
    Native input and frame probes verified both controls and that
    hot reload restores the default stack. `scripts/check` passed.
  - `fbl.scene/register!` accepts `:start-only` in an options map.
    The engine starts the listed scenes in order at the frame
    boundary. Robot Arena lists the arena, round, and HUD. Debug
    stays registered for B to start. The debug overlay shows punch
    reach and the rays recorded at impact, with green hits and red
    blocked rays. Native frame probes verified both colors.
  - The HUD script draws the reticle with `fbl.input/pointer-pos`
    and `fbl.draw/circle-wires!`. The host polls the pointer and
    renders the queued circles. A native probe verified tracking
    and that leaving the viewport or stopping the HUD hides the
    reticle.
  - Script style now follows the feles-tales binding rule: function
    bodies hoist pure locals into `let` bindings (top-level defs stay
    module surface; mutable locals stay var/set; engine singletons
    keep var). Applied across all example scripts and the stub
    generator; no API or data changes. Validated with a standalone
    Janet 1.43.1 flycheck that compiles every top-level form with
    stub ns/name bindings for engine cfuns. The vendored zjolt and
    zrecast build.zig files do not compile with system Zig 0.17.1
    (removed `.Debug` field), so `zig build test`, gen-stubs, and the
    wasm bundles could not run this session; the failure predates the
    refactor (verified on a clean tree).
  - Follow-up fix on this session's binding refactor: the flycheck
    compiled parsed forms but missed parser end state, so six files
    kept a single unclosed paren and one kept a stale `robot` symbol;
    one load-fixture variant also closed the `each` early so the
    `(or found ...)` ran inside the loop and returned nil. The
    fixture-probe files (batch-view, gltf-view, shadowmap) now keep
    the exact shape verified by a plain-janet simulation of the
    engine's stub load-gltf (returns the handle, not nil). Engine
    suite green: 273/273, native ReleaseSafe, all 11 wasm bundles and
    web-guard pass; gen-stubs output is byte-identical to the
    committed stubs.

- 2026-12-09 (pitch pivot, human call) — Crocotile integration dropped:
  levels are glTF/GLB scenes with custom properties (feles-tales
  precedent), moved to the LAST phase. Investigation found the Janet
  side needs nothing new — `fbl.render/gltf-nodes` already crosses
  node extras as tables and Phase 2/3/4 prove colliders, navmesh bake,
  and pure-Janet level composition — the gaps are engine-side Zig:
  scene-graph hierarchy in the reader, mesh handles as
  nav/phys statics input, lights mapped from extras onto the existing
  rig. Rewrote docs/roadmap.md Phase 5/6 (+ Later, calibration),
  architecture.md principle 5 and the batching bullet, scripting.md's
  levels section, protocol.md's deferred fbl.level/ section (soup
  forms unchanged; `fbl.level/load path mapping` is a script adapter;
  KHR_lights_punctual deferred in favor of lights-as-extras), and the
  Crocotile docstring wording (cfun + regenerated stub kept identical
  by hand; gen-stubs cannot run under system Zig, pre-existing).
  The croctile test fixture keeps its name/paths, out of scope.

- 2026-12-10 — Phase 5, glTF level pipeline.
  - The level example uses the unchanged Feles Tales
    `resources/public/assets/level1.glb` from asset revision
    `ddb62ad5648fd67fa5e79a3c033a8fdfff519628`. The fixture is CC0
    and lives with the example so native and web use the same bytes.
  - glTF node data now includes hierarchy, world transforms, local
    bounds, mesh references, and punctual light definitions. The
    renderer batches selected nodes by material. Jolt and Recast use
    the loaded geometry, with winding corrected on mirrored nodes.
    The light rig renders four spots with one shared shadow caster.
  - Janet maps the game's markers. Level 1 loads 49 colliders and
    nav sources, four spotlights, one player, three enemies, three
    scores, and one exit. It uses capsule visuals for the actors.
    The exit prints the next level after the player collects a score.
  - Native checks confirmed floor and wall collision, an 11-point
    path from spawn to exit, moving patrols, score pickup, one
    exit message on entry, and teardown and reentry. The level
    rendered in three mesh draw calls.
  - `scripts/check` passed with 274 tests, the ReleaseSafe native
    build, all 12 WASM bundles, and web guard. Chromium rendered
    Level 1 and picked up a score through keyboard input.
  - Level 1 assigns the shadow slot to the closest authored spotlight.
    Player, enemies, and pickups use lit meshes so they cast shadows.
    B toggles box collider outlines, a floor ray, trigger volumes,
    the route to the exit, and enemy patrol paths. Native and Chromium
    captures confirmed the shadows and overlay. `scripts/check` passed.
  - Each enemy now has the moving vision spotlight from the original
    game code. It has a 45-degree half-angle, a range of 20, and shadow
    casting disabled. The shader fits all seven spotlights. L toggles
    the enemy lights and FPS is visible in the top-right corner. The
    single room shadow fades out and back in around the caster handoff.
  - An uncapped ReleaseSafe run at a fixed maze camera kept ten mesh
    draw calls in every mode. Median frame times across three samples
    were 2.42 ms with all lights, 1.88 ms with room lights and shadows,
    1.50 ms with room lights alone, and 0.76 ms with ambient only.
    Chromium verified the light toggle and FPS display. All 275 tests
    and 12 WASM bundles passed.
  - WASM pages fit the canvas to the browser window with CSS. The
    canvas keeps its aspect ratio and render resolution. Chromium
    confirmed the 960×600 framebuffer and pointer coordinates in
    landscape and portrait windows, including at 2× device scale.
  - `?uncapped` disables raylib's frame delay and uses immediate
    Emscripten callbacks for the benchmark. Regular play uses the
    display-paced loop. An empty-scene Chromium probe exceeded the
    display-paced rate. `scripts/check` passed.
  - Firefox exposed a problem with immediate callbacks. Level 1 ran
    over 1,200 game callbacks per second, but Firefox delivered about
    6–8 animation callbacks per second. `?uncapped` now clears only
    raylib's frame delay and keeps `requestAnimationFrame`.
  - At the same 960×600 render size with all lights on, Firefox and
    Chromium both reached about 240 FPS with the default browser
    settings. The fastest samples were 342 FPS in Firefox with
    `layout.frame_rate=0` and 1,226 FPS in Chromium with
    `--disable-frame-rate-limit`. These were short samples of Level 1
    at spawn. All 12 WASM bundles and `scripts/check` passed.
  - The Level 1 camera now looks along positive Z, as in the original
    Feles Tales game. Up moves toward positive Z and right toward
    negative X, so the route toward the exit runs up the screen.

## Session: physics-shapes ball cap bug + ball TTL (example fix)

- Fixed `launch-ball` in `examples/physics-shapes/scripts/main.janet`:
  Janet's `array/remove` returns the array, not the removed element, so
  `fbl.phys/body-remove!` got the array and panicked with "expects an
  entity id" once the ball cap engaged; each failed shot also leaked a
  body because the array pop still happened. The cap now grabs the
  oldest ball id via `(in balls 0)` before removing it, so the
  `:balls` origin stays bounded at the cap (FIFO recycle).
- `scripts/check` passed: zig fmt, zig build test, ReleaseSafe native
  build, 12 WASM bundles, web guard.

## Session: Phase 6 items 1-2, packaging shape + graphics settings

- Item 1 (packaging): the wasm binary budget was already CI-enforced
  (scripts/web-guard, 20 MiB per wasm binary) closed as documented. The
  packaging shape landed:
  - build.zig publishes the engine and host modules under fixed names
    (b.addModule "engine" / "host"); a downstream build.zig reaches them
    via b.dependency("fabula", ...).module("host") and links the
    vendored deps through the module graph (raylib linking + the system
    lib paths on host_mod propagate to the importer).
  - template/ is the boilerplate: build.zig (carries the pinned-glibc
    target fix), build.zig.zon (fabula dependency; in-repo default is a
    path dep on "."), thin main (one host.run + the wasm shim),
    scripts/main.janet starter scene (gen-mesh! cube + switch!), and
    the wasm pair (scripts/wasm + web-guard). Downstream tools come
    from FABULA_DIR (the engine checkout): pinned zig, emsdk, raylib
    and janet vendors, shared web js. The game repo vendors none of
    them. The fingerprint was generated by zig (use the reported value;
    the template ships it).
  - The shared hot-reload poller moved out of scripts/wasm's heredoc
    into scripts/web-hotreload.js; both the engine bundles and the
    template append it after a FABULA_HOTRELOAD_FILES line.
  - Verified by a real downstream checkout (sibling copy, path dep on
    ../fabula): scripts/check is green there (native build + wasm
    bundle + web-guard) and the starter scene boots, draws the spinning
    cube (FABULA_SHOT capture) and the HUD text. Native dev needs
    FABULA_DIR for the fbl editor stubs (template main.zig resolves
    Opt.fbl_lib from it; the wasm bundle preloads them itself).
  - Deferred: downstream CI workflow file, asset packaging (wasm
    preload manifests), netrepl release strip from dependency builds
    (the engine's -Dnetrepl switch binds inside its own build).
- Item 2 (graphics settings, Robot Arena):
  - New engine module src/render_settings.zig + api (both bound into
    fbl.render): (fbl.render/settings) reads back
    {:viewport [w h] :resolution [w h] :fps-cap n}, set-resolution!
    takes a [w h] tuple, set-fps-cap! takes 0..1000 (0 uncaps). Host
    hook pattern like the asset store; engine stays raylib-free (tests
    cover the state machine + cfuns with a stub hook).
  - Harness: the 3D scene renders into a resolution-sized render
    texture and the frame aspect-fits back onto the viewport (source
    rect flips row order); fbl.input/fbl.draw/fbl.camera stay viewport
    pixels; the resolution tracks the viewport until a script locks it
    and keeps the viewport aspect (the host adjusts the height, e.g.
    [400 400] request -> 400x250 texture in the 960x600 window). The
    shadow pass runs before the texture-mode block (its rlDisableFramebuffer
    would otherwise bind the framebuffer out from under the render
    texture). Web caps re-register the rAF main loop with an emulated
    rate. No asyncify: the frame path stays one callback per frame.
  - Robot Arena: the settings scene opens with G (panel with live
    numbers, keys 1-4 = 25/50/75/100% resolution, -/= FPS cap steps,
    0 uncaps); input actions ride the same just-pressed? chain as the
    debug toggle.
  - Native probes (live netrepl eval + window captures): the menu
    panel, 480x300 render upscaled inside the 960x600 viewport with the
    overlay crisp, the 400x400 -> 400x250 aspect-keep adjust with a
    full-window blit (no letterbox), fps-cap 30/0 applied, readback
    matching. scripts/check green (fmt, tests, ReleaseSafe, 12 wasm
    bundles, web-guard for engine and template). Web: the rebuilt
    robot-arena bundle boots and frames in headless Chromium (no
    regression); a browser-side settings walkthrough (G + presets over
    the wasm bundle) stays for human review.
- Protocol render/ entries (set-resolution!, set-fps-cap!, settings)
  are agent fills flagged for veto in docs/protocol.md; the editor
  stubs gained the three docstrings by hand (gen-stubs cannot run
  under system zig, pre-existing).
- Human review pivot on the first packaging pass: no engine tooling in
  the game tree, ever, neither as copies nor next to the game scripts.
  scripts/wasm-game now lands in the ENGINE repo (runs from the game
  repo root, --name/--features args, engine-owned web-guard checks at
  the end, assets/ auto-preload, FABULA_DIR-or-self tools resolution);
  template/scripts/{wasm,web-guard,check} are gone, the template tree
  is game content only (main.janet + thin main), and its build.zig
  exposes `zig build wasm` via dep.path("scripts/wasm-game"). Contract
  updates ride the engine dependency. Downstream CI = `zig build` +
  `zig build wasm`.
- Follow-up on the same call: the pinned tools are not packaged
  (tools/ stays out of build.zig.zon .paths), so a fetched git
  dependency's wasm step falls back to a system zig/emcc on PATH with
  a drift warning (vendors travel in the package cache; tools do not).
  FABULA_DIR keeps pinning them. Probed the fallback error path and
  re-ran the downstream wasm gate green.
- Human challenge on the deferred release story: landed, not deferred.
  The earlier journal note ("the -Dnetrepl switch binds inside the
  engine's build") was wrong. b.dependency forwards user options, so
  the template now does: -Dnetrepl=false compiles zero server code in
  native release builds (the engine's reload watcher rides the same
  switch, reload.zig) and the wasm release (--release, driven by the
  same flag) drops the script hot-reload poller from the shell (the
  wasm netrepl was already compiled off). Verified in the downstream
  checkout: dev boots with a live 9365 listener and the poller in the
  bundle; -Dnetrepl=false builds boot and draw with no listener and a
  poller-free shell. Remaining template deferrals: CI workflow file,
  asset packaging beyond the assets/ auto-preload.
- Human call: orient machines that only carry the engine as a
  dependency through the dependency too. scripts/install-tools
  (packaged, pinned bytes mirrored from tools/install.sh) bootstraps
  the shared ~/.cache/fabula/tools (FABULA_TOOLS_DIR override) and
  mirrors the fbl editor stubs into the cache, so `zig build
  install-tools` + a zig 0.16 on PATH is the whole install. wasm-game
  toolchain resolution is now FABULA_DIR -> shared cache -> system
  PATH (warned). Template exposes it as `zig build install-tools` and
  the thin main resolves fbl_lib FABULA_DIR -> cache fallback ->
  scripts/lib. Verified: install-tools skip path + stubs mirror; the
  game boots natively with no FABULA_DIR via the cache stubs; the wasm
  cache branch builds under the contracts (dev bundle carries the
  poller, release does not). The emsdk/zig download path itself could
  not run here (disk quota), but it is inherited verbatim from
  tools/install.sh.
- Same call, engine side: the pins are single-sourced now.
  tools/install.sh (the engine checkout bootstrap into repo tools/) is
  a thin wrapper that delegates to the packaged scripts/install-tools
  with FABULA_TOOLS_DIR=$PWD/tools; install-tools skips the stubs
  mirror when it runs inside the engine checkout. Toolchain bumps now
  touch one file. Wrapper's skip path probed against the present
  tools/.
- Human call: one base builder, two thin consumers. scripts/web-build
  now carries every shared web recipe (raylib/janet objects, feature
  switches, the engine module wiring with jolt/zrecast archives, emcc
  link shapes, hot-reload JS, and the single bundle contract check):
  scripts/wasm-compile-examples is the example matrix over it and
  scripts/wasm-build the downstream game entry (renamed from
  wasm-game for clarity alongside the examples compiler). Wasm-game
  gained real --features phys,nav (archives live in the base now), so
  a git-dependency game can build archive-backed web bundles.
  Verified: the 12 example bundles rebuild byte-close to the baseline
  (three phys+nav bundles differ 4 bytes from embedded path lengths;
  contracts hold), template native + dev/release/phys+nav wasm green
  (phys+nav bundle 3.1 MB under contracts). Bugs found on the fresh
  cache: a bash array closed as ")    local" parses as a scalar
  (silently empty list), the -M module key must match the --dep import
  name (zphysics_options), and the options files must exist before
  webb_zig_obj (archives write them first now).

- 2026-12-10 — Fixed the WASM speedup at high FPS caps. The pacing
  accumulator decides when to run a frame. Scripts and physics advance
  by the time since the last frame that ran, capped at 250 ms after a
  stall. The web FPS readout counts each frame once over elapsed time.
  In Chromium with simulated 60, 144, and 240 Hz callbacks, a 240 FPS
  cap produced one second of game time per second at each rate.
  Robot Arena accepted live cap changes and movement in Chromium.
  The native 240 FPS smoke test and `scripts/check` passed.

- 2026-12-10 — Fixed uneven WASM frame spacing after an FPS cap change.
  The host paces frames from the browser's rAF timestamp. A delayed
  callback no longer shifts the pacing schedule. Chromium tests with
  simulated 60, 120, and 240 Hz refreshes kept the same cadence after
  switching from 60 to 30, 120, or 240 FPS and back. Game time still
  matched elapsed time. Robot Arena's settings round trip, the native
  smoke test, and `scripts/check` passed.

- 2026-12-10 — Robot Arena now starts at 1280×800. The native screenshot
  and Chromium drawing buffer both matched that size. The web settings
  round trip and `scripts/check` passed.

- 2026-12-10 — Addressed the graphics and packaging review. Skipped
  browser callbacks leave camera deltas for the next frame. Invalid
  FPS values and incomplete framebuffers preserve the active settings.
  The starter pins a Git dependency. Its native build uses Janet stubs
  from that dependency, and WASM uses the preloaded stubs. The copied
  starter booted natively and in Chromium in dev and release WASM
  builds. The optional physics and navigation bundle stepped a body
  and found a path. `scripts/check` and the browser regression probes
  passed.

- 2026-12-10 — The template enables physics and navigation in WASM by
  default. Dev and release builds booted in Chromium and the release
  probe stepped a body and found a path. With both features enabled,
  compiling Zig with ReleaseSmall instead of ReleaseSafe reduced the
  raw WASM from 3,100,242 to 2,884,009 bytes. The builder continues to
  use ReleaseSafe. The native smoke test and `scripts/check` passed.

- 2026-12-10 — The starter forwards Zig's optimization mode to the
  WASM builder. Web builds still default to ReleaseSafe. With the
  pinned engine dependency, the default and explicit ReleaseSmall
  builds produced 3,100,242 and 2,884,009 bytes of WASM respectively.
  Both ran in Chromium. The native smoke test and `scripts/check`
  passed.

- 2026-12-11 — Added the AI disclosure and credits to the README and
  updated the public guides. Released Fabula's code under The Unlicense
  and included the license in the Zig package. Added the upstream Jolt
  license notice and made generated raymath source paths relative.
  `scripts/check` passed with 278 tests and all 12 WASM examples.
  Robot Arena ran natively.

- 2026-12-11 — Moved automatic checks to pull requests and configured
  release tags to publish the example site with Stabilis. Pull requests
  attach a preview artifact. One catalog feeds the WASM builder, bundle
  checks, example README, and site index.
  `scripts/check` and the release WASM build passed. Chromium loaded
  the generated site and Robot Arena under the `/fabula/` path.

- 2026-12-11 — Put Janet signatures above their descriptions and
  rewrote the hot reload guide around the development workflow.

- 2026-12-14 — Smoothed GLB animation and character motion on uneven
  render frames. Fractional animation frames reach raylib. Character
  views and the follow camera use the same interpolated position after
  physics, and gameplay reads the current simulation position.
  A regression test covers two callbacks with zero and two physics
  steps. All 279 tests and 12 WASM bundles passed. Robot Arena and
  Feles Tales ran natively. On the 240 Hz Intel display, Chromium ran
  Robot Arena with 1280×800 and 2560×1600 render targets. The 95th
  percentile between WebGL frame submissions was 16.9 ms at both sizes.

- 2026-12-14 — Added time-based glTF clip playback with the authored
  end pose. Physics now interpolates moving rigid-body positions for
  attached meshes and spheres. Camera aiming projects from an entity's
  displayed position. Robot Arena uses these APIs for player animation,
  aiming, and enemy visuals. The native clip probe confirmed that the
  walk end pose matches its start pose. Chromium ran walking, jumping,
  and punching at 1280×800 and 2560×1600 internal render sizes, then
  restarted the round.

- 2026-12-14 — Fixed timed playback to show the first pose when a clip
  starts, even after a long frame. All glTF channels contribute to clip
  duration. The skeleton holds its last pose through any remaining time.

- 2026-12-14 — Simplified the site build and refreshed the theme.
  docs/*.md now carry their own title/slug frontmatter, and all five
  document pages (roadmap and journal included) publish as standalone
  pages. The home page is the README itself, so site and repo share
  the same intro. The README example table is generated from the
  scripts/web-bundles catalog between start/end markers:
  example-index check guards it in pull requests and site builds, and
  example-index update refreshes it in release CI, which commits the
  change to main when the catalog moved. Rewrote scripts/build-pages: one awk
  pass rewrites relative links (site pages for docs/*.md, repo
  blob/tree for everything else), drops the source title heading, and
  ids ##+ headings. The footer version badge links to the current tag
  on release (GITHUB_REF_NAME) or the short commit otherwise, injected
  through templates/partials/version.html. New itch.io/Godot-inspired
  dark theme: sticky header with a real nav menu (brand links home,
  no Home item), gradient brand mark and title underline, panel-style
  code blocks, and a footer with GitHub and the version badge.
  Removed the `?uncapped` FPS knob (scripts/web-options.js and its
  web-build pre-js); FABULA_MAXFPS stays for native development. Gates: zig build test
  (one flaky fail under local load, three consecutive green runs),
  ReleaseSafe native, and all 12 wasm release bundles; build-pages
  rendered the site locally and Chromium booted a bundle without the
  removed pre-js.

- 2026-12-14 — Ported Raylib's First-Person Maze to Janet. One bitmap
  supplies the textured mesh, wall cells, and the minimap. Added cubicmap
  loading, filled and outline rectangles, relative pointer capture,
  signed gamepad axes, and camera field of view and roll to the protocol.
  Native input reached a wall and held there through continued movement.
  Scene reload rebuilt the maze and released the old mesh and texture.
  Chromium verified pointer capture and recapture, the minimap, mouse look,
  and movement from simulated gamepad input. All 285 tests and 13 WASM
  bundles passed.

- 2026-12-18 — Documented external assets and added a textured cube to the
  template. `fbl.render/gen-mesh!` accepts an optional `:texture` image
  path for generated primitives; the host loads it as the albedo texture
  and frees it with the mesh. The template ships `assets/cube.png`, a
  small CC0 checkerboard texture, and loads it through `gen-mesh!`.
  Scripting, protocol, and template guides cover the shared `assets/`
  path on native and web and the web preload behavior. Verified with
  engine tests, ReleaseSafe native build, template native build with
  screenshot, and template wasm build loaded in headless Chromium.

- 2026-12-18 — Moved the engine to Zig 0.17.1 and dropped the vendored
  compiler. Zig comes from `PATH`; `build.zig.zon` and the template
  require 0.17.1, CI installs it with `mlugg/setup-zig`, and
  `scripts/install-tools` only bootstraps the pinned emsdk (the
  obsolete stub mirror is gone). Migration changes: `@splat` replaces
  `**`; `std.mem.printSentinel` and `Allocator.dupeSentinel` replace
  `bufPrintZ`/`dupeZ`; `@typeInfo` is struct-of-arrays; Fn reflection
  uses `param_types`/`attrs.callconv`; `@Tuple` replaces
  `std.meta.Tuple`; the template uses `addOptionPathDirectory`;
  `render_shadow` converts matrices via `@ptrCast` (extern-struct
  `@bitCast` is gone); and `aim-direction` uses scalar math because
  0.17.1 miscompiles a 3-lane f64 vector `@floatCast` division under
  `-mcpu baseline` with a GP fault. Vendor updates checked: raylib 6.2
  and Janet 1.43.1 are latest; zjolt/zphysics main is still `1414dba`
  and its Zig 0.17 PR #26 is open, so zjolt got the minimal local
  adaptation (build-time translate-c module with a stdlib shim, plus
  fixed the wrong `IDToShapeMap`/`IDToMaterialMap` Destroy signatures).
  zrecast v0.1.1 is still the latest release; upstream's
  `release-0.2.0` branch adds 0.17 support but is unreleased, breaks
  the API, and adds an aegis dependency, so it stays a separate
  upgrade session and v0.1.1 got the minimal reflection/`@splat` patch.
  Gates: `zig fmt` clean, `zig build test` (112/112 plus the zjolt and
  zrecast suites), safe native build, 13 dev and release wasm bundles
  with web-guard, and the template path-dep native run/screenshot plus
  dev/release wasm builds.

- 2026-12-18 — Added Phase 7 to docs/roadmap.md from the raylib API
  gap review: game-completeness features, led by audio. Also recorded
  that 1:1 raylib parity is not a roadmap goal. Docs-only change; no
  code or tests touched.

- 2026-12-18 — Phase 7 item 1: audio. Vendored raudio.c is compiled
  into the native raylib library and the web object set
  (rcore/rshapes/rtextures/rtext/rmodels/raudio, still no Asyncify
  requirement: raylib uses miniaudio's ScriptProcessor backend, not the
  worklet path). Engine audio state (`src/audio.zig` +
  `src/audio_api.zig`) stays raylib-free behind host hooks
  (`src/audio_host.zig`), and fbl.audio exposes sound and streaming
  music handles, play/stop/pause/resume, volume/pitch/pan, master
  volume, music seek/time, and ready?. Positional playback mixes against
  the active camera pose each frame (linear falloff to :range, pan on the
  camera right vector). Music streams refill every frame. The startup
  graph (`src/systems.zig`) now carries default system defs including
  audio and is validated before Engine.boot. Web gesture unlock: the
  bundle shell (`scripts/web-audio.js`) resumes the suspended AudioContext
  on the first pointerdown, keydown, or touchstart, alongside miniaudio's
  own click/touchend listener. New `examples/audio-demo` loads a ping
  and a seamless music loop, plays center and positional pings, toggles
  music, and adjusts master volume; assets are 148 KB total. Gates:
  engine tests cover audio state/hooks, cfuns (positional mix, props
  validation, streaming tick, unload), and the audio-demo script through
  injected input; native audio-demo boots with PulseAudio, loads both
  WAV files, and saves a screenshot; all wasm bundles rebuilt green with
  web-guard; headless Chromium boots the audio-demo bundle, initializes
  the Web Audio backend, loads the preloaded assets, and renders the
  scene (the AudioContext starts suspended until a user gesture, as
  expected). CDP probe: dispatching a key press flips the AudioContext from
  suspended to running through the shell unlock listener.

- 2026-12-18 — Phase 7 item 2: UI, text, and 2D. Engine UI state
  (`src/ui.zig`, raylib-free) owns font and texture handles behind host
  hooks (`src/ui_host.zig` for Raylib fonts/textures and glyph
  measurement), and pure text layout for wrapping, measurement, and
  alignment. New fbl.render cfuns load/unload fonts and textures and
  report texture size; fbl.draw text! accepts an opts map (font, align,
  valign, wrap width, line-height, spacing), text-size returns the
  wrapped block size, and the new 2D surface covers filled/outline
  circles, ellipses, triangles, polygons, 2D lines, splines (linear,
  basis, catmull-rom, quadratic and cubic bezier), textures, and sprite
  sheet frames. The draw queue owns copied text and point buffers.
  fbl.camera/world-to-screen projects a world point with the same basis
  and perspective as screen-ray (nil behind the camera, :visible inside
  the viewport). fbl.input/chars returns UTF-8 typed text for menus;
  the harness drains Raylib's GetCharPressed queue each real frame.
  `examples/ui-demo` exercises every feature with a bundled
  DejaVuSansCondensed TTF (license file included) and a generated sprite
  sheet. The demo scales its 1100x720 layout from the viewport and
  centers it, so a maximized native window matches the web canvas CSS
  fit. `host.run` grew an opt-in `.resizable` flag (default false); with
  it the web canvas backing follows the browser viewport instead of
  CSS-scaling the initial size, so overlay text renders at display
  resolution. Only ui-demo opts in, leaving other examples unchanged.
  `scripts/wasm-compile-examples` now launches the selected bundles in
  parallel and accepts example names to rebuild one bundle. The ui-demo
  has F1-F4 internal render resolution presets (25/50/75/100%) so the 3D
  scene can drop resolution while the HUD stays crisp at viewport
  pixels. README examples moved below Docs and sorted by example name.
  Gates: engine tests (128 total, including ui state/layout, cfuns, and
  the ui-demo script with injected char input and viewport scaling),
  safe native build, native ui-demo screenshot, all 15 WASM bundles
  with web-guard, and a headless Chromium screenshot of the ui-demo
  bundle.

- 2026-12-19 — Phase 7 items 3 and 4: save storage and coordinated
  time scale. Save data: `src/storage.zig` + `src/storage_api.zig` add
  fbl.storage write!/read/delete!/has? over byte strings. Native builds
  write one file per key under `FABULA_SAVE_DIR` (default `save/`); wasm
  installs hooks in `src/storage_host.zig` that map keys onto browser
  localStorage through `scripts/web-storage.js` (base64 byte values, a
  per-game `fabula:<scripts>:` prefix so examples sharing an origin do
  not collide). localStorage is synchronous and needs no Asyncify; the
  tradeoff is its small quota, documented in protocol.md. Keys are
  validated (1-128 bytes, no separators or control chars); missing reads
  return nil and delete! is idempotent. Janet values serialize with
  `(string (marshal value))` because marshal returns a buffer. New
  `examples/save-demo` uses a score slot with Space/S/L/D and boots from
  the saved slot on both targets. Time scale: fbl.game/set-time-scale! +
  time-scale hold one global scale; Engine.runFrame computes the scaled
  delta once and passes it to the game hook, scene updates (before
  per-scene factors), and Jolt's fixed-step accumulator. The host reads
  the same delta through scaleDelta/lastDelta for camera ticks and raylib
  GLB animation playback, so slow motion and pause stay in sync across
  raylib, Jolt, and script-driven Recast agents (Detour has no clock of
  its own; nav movement follows the scene delta). Input, drawing, audio
  streaming, and the frame counter stay real time; scale 0 pauses motion
  while updates still draw and read input. New `examples/time-demo`
  combines a bouncing Jolt sphere, a Recast pathing agent, and the
  robot.glb clip under 1x/0.5x/0.25x/2x/pause keys. Gates: engine tests
  cover storage hooks/validation, file-backend round trips, save-demo
  save/load/delete, and time-demo pause/resume with physics and agent
  state (137 total); native and wasm builds plus web-guard run in
  scripts/check.

- 2026-12-19 — Cut native and wasm example build time by compiling the
  shared host + engine once instead of once per example. Native
  examples now build a single `fabula-examples` launcher
  (`examples/launcher.zig` + `examples/catalog.zig`); each example's
  Zig file exports `run()` for that catalog, and `run-<example>` steps
  pass the name. The old per-example installed binaries are gone (only
  `fabula-examples` is installed); the 16 example modules no longer
  duplicate the emscripten entry shim. Wasm examples link a shared
  `examples-host-<profile>.o` (one per feature profile, built from
  `examples/wasm_host.zig`, mtime-cached) plus a generated tiny entry
  object; `scripts/wasm-build` keeps the old game-main path. Timings
  here (16-core): all native examples 24s wall / 5m27 CPU -> 15s single
  core; full wasm warm rebuild 14s -> 1.2s (selected bundle 8s -> 0.5s
  when cached; host profiles rebuild in parallel on source changes).
  Verified with `scripts/check`, native `run-save-demo` screenshot, and
  headless Chromium save-demo/time-demo bundles.

- 2026-12-19 — Phase 7 UI scaling and keyboard constants. The overlay
  queue now carries a manual UI scale in `src/ui.zig` exposed as
  `fbl.render/set-ui-scale!` and `fbl.render/ui-scale`, with the value
  echoed by `(fbl.render/settings)` `:ui-scale`. All 2D `fbl.draw/*`
  cfuns convert UI units to viewport pixels at queue time (positions,
  radii, sizes, line widths, font sizes, spacing, wrap widths, texture
  destination sizes, rotation origins, and rectangle outline strokes);
  3D draws, camera projection, pointer coordinates, and the internal
  render resolution stay in viewport pixels, and `fbl.draw/text-size`
  returns UI units so measurements compose with draw calls at any
  scale. Robot Arena gained a shared UI module
  (`examples/robot-arena/scripts/ui.janet`) that loads a TTF font,
  owns the overlay scale, and converts pointer coordinates back to UI
  units for the reticle. Its HUD, settings menu, and debug hint now
  draw through the font/filled-rectangle surface; the settings menu
  shows the current scale and steps it with `[`/`]` presets
  (75/100/125/150/200%). The font and license live once under
  `assets/ui/` and both UI examples preload them in their wasm bundles.
  Input constants: new `fbl.keys` namespace (`src/keys_api.zig`,
  imported by the fbl bridge) binds raylib 6.2 KeyboardKey and
  MouseButton codes as module constants; `tools/gen-fbl-stubs.janet`
  now emits numeric values for constant bindings. The examples'
  `fbl.input/configure!` calls use `fbl.keys/*` instead of raw key and
  mouse-button numbers, except input-demo which keeps the raw codes as
  the legacy reference with a comment; keyboard and mouse constants
  are documented in docs/protocol.md and docs/scripting.md. Gates:
  `zig fmt build.zig src/ --check`, engine tests (140 total, including
  UI-scale queue/text-size tests, keys constant binding, and the
  Robot Arena settings scale probe), safe native build with a Robot
  Arena screenshot, all wasm bundles with web-guard, and
  `scripts/example-index check`.

- 2026-12-19 — Phase 7 materials and visual effects. `src/effects.zig` +
  `src/effects_api.zig` add custom shader handles (`load-shader!` map
  form carries GL33 and optional ES2 sources, `shader-set!` uploads
  number/1-4 tuple uniforms through host hooks), `set-fog!`,
  `set-skybox!` (equirectangular texture or gradient), and `set-post!`
  (`:tonemap` none/reinhard/aces, `:bloom`, `:aa` fxaa). Entity visual
  overrides live in `ent_api` (`:tint` spawn prop, `set-tint!`,
  `get-tint`, `set-material!`, `clear-material!`): tint/alpha, emissive,
  roughness, texture map paths, and custom shader handle, merged per
  entity and freed with entity teardown. The host copies material maps
  on the stack per draw, so shared meshes stay untouched, and splits
  opaque and alpha-blended passes (transparent pass has depth writes
  off). The lit shader gained normal/roughness/emissive map sampling,
  roughness-driven specular, emissive output, exponential fog, and a
  point-light shadow-caster slot (single downward perspective map; spot
  casters unchanged). `src/host_fx.zig` owns the GL33/ES2 skybox and
  post-process shaders; post renders the 3D scene into an offscreen
  render texture and leaves the 2D overlay crisp. Robot Arena enemies
  now store a `:flash` timer set by punch hits and blink red through
  `set-material!`/`clear-material!` on their body and head meshes.
  Added `examples/effects-demo` (tint/flash, alpha glass, normal/
  emissive/roughness-mapped cube, skybox, fog, tonemap/bloom/FXAA, and
  a custom pulsing shader) with generated CC0 assets, plus engine tests
  for material cfuns, shader/fog/skybox/post cfuns, point shadow
  casters, the effects-demo script, and the Robot Arena damage blink.
  Gates: `zig fmt build.zig src/ --check`, `zig build test` (147 total),
  safe native build, native effects-demo screenshot (shaders compiled,
  all effects visible), headless Chromium effects-demo bundle (ES2
  shaders compiled and the scene rendered), wasm example bundles with
  web-guard, and `scripts/example-index check`.

- 2026-12-19 — Effects demo polish after review: fog now uses squared
  exponential distance in the lit shader and the demo uses denser,
  horizon-matched fog so the depth fade is obvious. Bloom radius and
  strength increased in the post shader and the demo adds a bright
  emissive orb so post on/off is visibly different. The skybox uses a
  real CC0 Poly Haven panorama (`kloofendal_48d_partly_cloudy_puresky`,
  Greg Zaal / Jarod Guest) converted to `assets/sky.png`, with credit
  and license note in README and `sky-LICENSE.txt`. Robot Arena damage
  blink uses the original opaque per-entity material override (red tint
  + emissive) on the enemy body and head; a translucent duplicate shell
  was tried and rolled back because it does not fit animated glTF
  meshes. The transparent mesh pass still draws before script 3D
  primitives with depth writes enabled so future alpha effects stay
  correctly ordered. Gates: engine tests, safe native build,
  effects-demo native + headless Chromium screenshots, and
  `scripts/check`.

- 2026-12-19 — Added custom post shader support to `fbl.render/set-post!`
  `:shader handle` (validated shader handle; `false` clears; custom
  post shaders replace the built-in post shader and receive `texture0`,
  `texelSize`, and `aspect`). The effects demo loads a GL33/ES2 fisheye
  lens shader and toggles it with `L`, keeping the HUD undistorted. The
  lens uses a corner-normalized barrel mapping (center magnified, edges
  compressed, no black corners) and the demo clears `:shader` with
  `false` when turning the lens off. Engine tests cover the on/off
  toggle and shader loading. Gates: `zig build test`, native
  effects-demo fisheye screenshot, wasm bundles with web-guard, and
  `scripts/example-index check`.

- 2026-12-19 — Phase 7 animation instances and blending. New
  `src/animation.zig` owns per-entity playback state (tracks, active +
  fading previous clip, speed, event queue, morph weights) behind
  `fbl.ent/anim-play!`, `anim-stop!`, `anim-speed!`, `anim-time`,
  `anim-clip`, `anim-events`, `anim-weights!`, and `anim-weights`. Clip
  metadata comes through the new `render_assets.AnimHooks.info` hook
  (duration + pose duration); the host stores the legacy shared-handle
  playback frame and applies per-entity poses with
  `UpdateModelAnimationEx` (crossfade blend A/B) or `UpdateModelAnimation`
  right before each entity draw, so entities sharing a mesh handle no
  longer share playback state. Events are registered per asset clip via
  `fbl.render/anim-events!` (`{:time :name}` markers); the active track
  fires on crossing and loop wrap, the fading track stays silent, and
  draining clears the entity queue. Morph targets: `src/gltf_nodes.zig`
  parses glTF morph targets (POSITION/NORMAL deltas, GLB BIN/data-URI/
  external buffers) into a doc-level `Morph` aligned with raylib mesh
  order and exposes pure weight-blend helpers; `fbl.render/morph-count`
  reports the target count and the harness lazily snapshots base vertex
  arrays per handle, blends morph weights per entity before skinning, and
  uploads the mutated vertex/normal buffers. Added
  `examples/animation-demo` (three robots sharing robot.glb with walk/
  dance/idle and crossfade/punch markers, speed keys, and the committed
  CC0 morph.glb fixture driven through `anim-weights!`). Gaps noted: glTF
  animation weight channels
  are not parsed (morph weights are script-driven), and per-entity pose
  application still runs the CPU-skinning path per entity/pass (no GPU
  bone-matrix skinning in the lit shader yet). Gates: `zig fmt
  build.zig src/ --check`, `zig build test` (155 total), native
  animation-demo screenshot, wasm bundles with web-guard, and
  `scripts/example-index check`.

- 2026-12-19 — Robot Arena player animation now uses the per-entity API
  (`fbl.ent/anim-play!` on the robot mesh entity) with short clip
  crossfades (idle/walk/jump/punch/damage/die), replacing the shared
  handle playback that snapped between clips. Engine test covers the
  idle -> walk fade blend, and the Robot Arena native screenshot still
  boots clean.

- 2026-12-19 — Robot Arena walk clip plays at 1.4x speed so the stride
  matches the player's 4.2 movement speed better; per-clip speed is
  explicit in the animation module so idle/jump/punch keep their authored
  timing.

- 2026-12-19 — Robot Arena clip mapping updated: Robot_Running (6)
  drives the walk state at authored speed 1.0, and Robot_Yes (13) fills
  the damage flinch slot instead of Robot_No.

- 2026-12-19 — Robot Arena running clip sped up to 1.25x to reduce the
  foot-slide/floating look against the 4.2 movement speed.

- 2026-12-19 — Robot Arena pause and visual effects: `P` toggles a
  paused round (time scale 0, gameplay updates skipped, HUD overlay
  shows Paused; R restart and scene teardown restore time scale 1 and
  pause state). Added `examples/robot-arena/scripts/fx.janet` owning
  arena fog (`color [0.55 0.65 0.74]`, `density 0.042`) and the fisheye
  post shader (`strength 0.32`), both togglable
  from the Graphics settings panel with `F` and `L`; the fisheye shader
  sources are preloaded from `examples/robot-arena/assets/`. While
  tuning the fog toggle, found the lit shader's `viewPos` uniform was
  never uploaded unless specular was enabled, so fog distance was measured
  from the world origin instead of the camera (which just darkened the
  arena at the old dark fog color). Added `lit_shader.setViewPos` and the
  harness now uploads the camera position every frame; retuned the arena
  fog to a lighter haze (a pixel diff of the fog on/off captures moved
  from ~3 to ~22 average channel levels) and lowered the effects-demo fog
  density to 0.018 so its look stays close under the corrected camera
  distance. Engine
  tests cover pause freeze/resume, effects defaults, F/L toggles, and
  teardown cleanup.

- 2026-12-19 — Robot Arena fog density is now adjustable in Graphics
  settings with Up/Down (step 0.008, clamped to 0.008..0.12, default
  0.042), matching the raylib fog-example control shape; the panel shows
  the live density value.

- 2026-12-19 — Fog matched to the raylib fog-rendering example: added
  `:start` to `fbl.render/set-fog!` (clear distance before fog begins,
  default 0; `nil` resets it) and `fogStart` in the lit shader. Robot
  Arena now uses `:start 11`, density 0.075, and a fog color matching the
  clear background, so the player and nearby enemies stay crisp while
  the far arena fades into the background; Up/Down still steps density.

- 2026-12-19 — Floor grid and arena walls moved from flat `fbl.draw`
  primitives to lit/baked scene meshes so they respect lighting and fog
  (the flat primitives bypass the lit shader). The arena grid is two
  baked thin-cube batches and the boundary walls are lit cube entities.

- 2026-12-19 — Robot Arena floor and pillar textures now match the Kenney
  Prototype Textures sample look: the floor tiles the colored Green grid
  texture (`floor.png`, 4x4 repeats) and the pillars use the Dark grid
  texture (`pillar.png`) at full color (no tint), giving crisp white grid
  lines on colored/dark prototype panels. The CC0 license file is
  committed beside them and credited in README. The floor stays a
  lit/fogged mesh, so its grid fades with distance; boundary walls remain
  lit cube entities.

- 2026-12-19 — Robot Arena textures reverted to the softer blue palette:
  Light grid floor (tinted `[0.30 0.45 0.50]`) and Light checker pillars
  (tinted `[0.50 0.65 0.72]`) so the crisp green floor and high-contrast
  dark grid lines no longer strain the eyes or alias on the pillars.

- 2026-12-20 — Native macOS support. Build the vendored GLFW amalgamation
  as Objective-C for Cocoa and link the Apple SDK frameworks used by
  raylib. Linux keeps its X11 backend. Native netrepl uses non-blocking
  libc sockets with per-platform SIGPIPE suppression; the wire protocols
  and loopback binding are unchanged. The watcher uses Zig's Darwin `stat`
  and Linux `statx` declarations instead of assuming a glibc struct layout;
  wasm keeps the Emscripten layout. The web example builder now works
  with macOS's system Bash. No dependency or
  Janet protocol changes. Added a macOS PR job for tests and the safe build.
  Gates: `scripts/check` with system Bash (including the wasm example
  builds and web-guard), 155 engine tests, input-demo and Robot Arena
  screenshots on Apple Silicon, input-demo REPL round-trip, and a starter
  game run using a local Fabula dependency. The x86_64 macOS safe build
  linked; macOS runtime was only verified on Apple Silicon. On Ubuntu
  24.04 arm64 in OrbStack, all 328 tests passed (including vendor suites),
  the safe build linked, and input-demo rendered under Xvfb.
  PR #46 follow-up: a temporary raylib fullscreen probe measured
  ReleaseSafe on an Apple M2 Pro at 1920x1200, with no player input.
  Over 10 seconds after a 3-second warmup, Robot Arena and Feles Tales
  Level 1 averaged 55.5 and 54.5 FPS with the default 60 FPS cap, or
  351.1 and 1108.7 loop frames/s with the cap disabled. Screenshots
  are in the PR; the probe is not part of the engine.
  The template's Release section now lists Linux, macOS, and WebAssembly
  commands and explains which native tools and libraries each needs.
  Verified the starter's Apple Silicon, Intel macOS, and WebAssembly
  release builds against the local engine.
- 2026-12-19 — Phase 7 physics gameplay hooks. New
  `vendor/zjolt/libs/JoltC/FabulaPhysicsC.{cpp,h}` plus
  `vendor/zjolt/src/fabula_ext.zig` (re-exported from `zphysics.zig` and
  compiled into the joltc archive natively and by `scripts/web-build`)
  add filtered ray/shape queries and constraint creation on top of the
  pinned vendored joltc. `vendor/UPSTREAM` now records the full local
  drift inventory for zjolt and zrecast (Zig 0.17 adaptations, character
  mirror fixes, this Jolt extension) as the source for a future fork.
  Collision layers: bodies carry `:layer`
  (0..7) and an 8-bit `:mask` (number or layer list), packed into the
  Jolt object layer (mask high byte, layer bits 1..3, moving bit 0);
  broad-phase mirrors the low byte (16 layers), static-static stays
  filtered, and `fbl.phys/set-layer!` changes it at runtime. Characters
  accept `:layer`/`:mask`, filter bodies through the same masks, and
  skip sensor bodies. Sensors (`:sensor true`) report overlaps through
  a `ContactListener` wired to `fbl.phys/contact-events` (`:added` and
  `:removed`, entity ids, pose, `:sensor` flag; removed keeps the last
  pose). `fbl.phys/raycast` accepts `:mask`/`:ignore`/`:sensors`;
  `fbl.phys/shape-cast` sweeps convex shapes from `:from` to `:to`
  (`:rot`, `:mask`, `:ignore`, `:sensors`). Shapes grew convex hull
  (`:hull :points`) and tapered capsule; `fbl.phys/set-rot!` sets and
  normalizes body rotation; `fbl.phys/joint-add!`/`joint-remove!`
  support fixed, point, hinge, slider, distance and cone joints (world
  or local space, optional world attachment, points/axes/limits/
  friction, auto-detect), with joints freed when either body is
  destroyed and bodies activated when a joint goes away. Added
  `examples/physics-hooks` (live sensor pad, layer ghost wall, hull and
  tapered capsule, hinge/slider joints, shape-cast sweep, filtered
  raycast pair, kinematic spinner, contact/event HUD) wired into the
  catalog, native launcher, web bundles, README table, protocol docs
  and regenerated fbl stubs. Robot Arena gained a shock-pad sensor that
  damages enemies through contact events, and its punch/LOS raycasts
  now use `{:sensors false}` so triggers never block combat. Gates:
  `scripts/check` (fmt, engine tests, ReleaseSafe native, all 20 wasm
  example bundles, web-guard), native physics-hooks and Robot Arena
  screenshots, and `scripts/example-index check`.
- 2026-12-20 — Dropped ASYNCIFY from hello-main, input-demo, and
  gltf-view. All three run through host.run's rAF web loop, so the
  instrument only added ~3.37 MB per bundle. Verified each rebuilt
  bundle boots in headless Chromium (hello print, input-demo scene,
  gltf-view render); only triangle keeps ASYNCIFY for its synchronous
  raylib loop.
- 2026-12-20 — Refactored the PR workflow only. Checks are lint,
  test (Ubuntu/macOS matrix, Debug `zig build test`), build
  (Ubuntu/macOS matrix, `zig build -Doptimize=safe`), and the
  independent wasm bundles + Pages preview job. Native jobs skip
  `.zig-cache` caching because Zig 0.17 C cache keys include source
  mtime/inode and miss on fresh checkouts; setup-zig caching stays on
  for wasm, where it hits. Release workflow unchanged. Gates: fmt,
  example-index, engine and vendored tests, safe native build, wasm
  release bundles with web-guard.
- 2026-12-20 — Organized `scripts/` by purpose. Runtime Janet
  stubs stay in `scripts/lib/fbl/`; web build tooling, the example
  catalog, the bundle guard, the hot-reload gate, and the injected
  Emscripten JS moved under `scripts/web/` (JS in `scripts/web/js/`);
  Pages, README example index, and Stabilis install moved under
  `scripts/site/`. Downstream entry points `scripts/wasm-build`,
  `scripts/install-tools`, and `scripts/lib/` kept their paths.
  Updated workflows, docs, and internal references. `AGENTS.md` now
  records the stable-root-paths rule and the documentation style notes.
  Gates:
  `scripts/check` green (fmt, engine + vendored tests, safe native
  build, all wasm example bundles, web guard) and
  `scripts/web/hotreload` green.
- 2026-12-20 — Fixed the web physics-hooks runtime crash and removed the
  scattered stack flags. The bundle used the default 64 KB Emscripten
  stack, but a Jolt contact step needs about 69 KB, so the stack
  underflowed. `scripts/web/build` now applies one shared 1 MB stack to
  every wasm link (`WEBB_STACK_SIZE` overrides it), including the
  downstream `scripts/wasm-build` path. Replaced the per-bundle 8 MB
  flags in `scripts/web/bundles` and `scripts/wasm-build`; game builds
  can override it with `wasm-build --stack-size=<bytes>`, forwarded by
  the template's `-Dwasm-stack-size`. The template README and
  `docs/architecture.md` list the wasm stack overflow errors (`index out
  of bounds`, `memory access out of bounds`, `unreachable`) and how to
  raise the stack. All 20 examples booted in headless Chromium with no
  wasm traps.

- 2026-12-20 — Phase 7 asset pipeline beyond glTF. `src/ui.zig` now
  tracks image handles (RGBA8 CPU pixels), textures, render textures,
  and a scene target alongside fonts/textures; `src/ui_host.zig` owns
  the raylib Image/Texture2D/RenderTexture objects and hooks for load,
  procedural generation (`color`, `checkered`, `gradient-linear`,
  `gradient-radial`, `white-noise`, `perlin-noise`, `cellular`,
  `pixels`), pixel read/write, texture-from-image with filter/wrap/
  mipmap options, texture refresh, and render texture create/unload.
  New `src/texture_api.zig` exposes `fbl.render/load-image!`,
  `unload-image!`, `image-size`, `gen-image!`, `image-pixel`,
  `set-image-pixel!`, `image->texture!`, `update-texture!`,
  `create-render-texture!`, `unload-render-texture!`, and
  `set-scene-target!`. `fbl.draw/begin-target!`/`end-target!` queue 2D
  draws into a render texture; draws inside a target use raw target
  pixels and ignore the overlay UI scale, and the host closes an open
  target safely after the last overlay item. `set-scene-target!` renders
  the 3D scene into a render texture and bypasses resolution/post
  processing. Runtime mesh buffers: `fbl.render/mesh-new!` and
  `mesh-update!` accept flat XYZ verts, triangle indices, normals (smooth
  normals computed when omitted), UVs, RGBA vertex colors, tint, and an
  optional texture; the host updates same-size dynamic VBOs in place via
  `UpdateMeshBuffer` and rebuilds the model on topology changes, keeping
  the albedo texture and the handle valid. Material map overrides
  (`:albedo-map`, `:normal-map`, `:emissive-map`, `:roughness-map`) and
  `set-skybox!` now accept texture handles as well as paths. Lazy
  loading: new `src/preload.zig` + `src/preload_api.zig` add the
  `fbl.assets` namespace (`preload!`, `request!`, `ready?`, `status`,
  `get`, `progress`, `release!`, `clear!`) with descriptors for gltf,
  image, texture, font, shader, sound, and music; the engine steps one
  pending job per frame before updates, keeps glTF handles pinned with a
  retain, unloads handles on release/clear, and validates manifests
  atomically. Added `examples/asset-demo` (manifest-loaded robot, font,
  sprite image, and floor texture; animated procedural pixel texture on
  a cube; animated runtime mesh wave grid; a 2D render-texture target
  drawn on the HUD; lazy font request on L) wired into the catalog,
  native launcher, web bundles, and README table. Robot Arena now uses
  a procedural radial texture and animated runtime mesh surface for the
  shock pad, and a render-texture radar minimap in the HUD; the existing
  pad sensor and combat logic are unchanged. Gates: `scripts/check`
  (fmt, engine tests 169, ReleaseSafe native, all 21 wasm example
  bundles, web guard), native asset-demo screenshot, native Robot Arena
  screenshot, and `scripts/example-index check`. Deferred: async file
  fetch on web (files still preload in the bundle and the manifest
  defers initialization/upload), image drawing operations beyond pixel
  edits, and mesh update of material texture path (use a material map
  override for swapping textures at runtime).

- 2026-12-21 — Planned web asset delivery in the roadmap and corrected
  the scripting guide. A temporary template build with a 25 MiB unused
  file passed the guard with 2,328,260 bytes of wasm and 26,257,061
  bytes of startup data. The guard measures wasm only. The proposed
  design uses the existing asset queue and one game scene that swaps
  level data, following Feles Tales.
  No runtime or protocol changes. `scripts/check` and the example index
  check passed. The native Asset Demo ran for 30 frames.

- 2026-12-21 — Web asset delivery, first milestone. Feles Tales keeps
  one game scene and queues the next GLB at 75% of the Z distance
  from spawn to exit. Collect one pickup to leave. Level 2 loops back
  to Level 1. R restarts the current level or retries a failed load.
  The queue pins each map while the level builder uses its handle.
  The 20 MiB checks still cover only the wasm binary. Both maps remain
  in the startup data until the web packaging milestone.
  Verified `scripts/check`, the example index and 170 engine tests,
  including failure, retry and teardown. A native REPL probe completed
  four swaps and a restart. A headless Chromium probe verified early
  loading, a skipped trigger, restart and direct entry into Level 2.
  Release baseline on localhost with SwiftShader and HTTP caching enabled
  (one cold and one warm run, navigation to the frame after Level 1
  loaded) was 351 ms cold and 232 ms warm. The files were 4,107,444
  bytes of wasm, 426,622 bytes of JS and 214,514 bytes of data. All
  three came from the HTTP cache on the warm run.

- 2026-12-21 — Deferred on-demand web assets. Dropped the per-file
  packaging change and kept the `.data` preload for now. Moved the
  individual-file delivery and cross-target verification milestones to
  the optional list in the roadmap. Item 2 stays unimplemented until
  startup size or load time becomes a problem.
