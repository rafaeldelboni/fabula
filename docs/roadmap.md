---
title: Roadmap
slug: roadmap
---

# Fabula — Roadmap

This working plan was written for the AI agents developing Fabula. For
an introduction and setup instructions, start with the [README](../README.md).

Method: short supervised agent sessions. One milestone per session. A session
ends with native build + wasm build + tests green, and `journal.md` updated.
Failed sessions are reverted, not debugged forward.

## Phase 0 — Skeleton (3 sessions) — COMPLETE

Status: complete (2026-12-02, sessions 1–2). Janet 1.43.1 vendored; raylib
6.2 vendored after the renderer pivot; zjolt (Jolt 5.3.1) + zrecast vendored and
tested (174/174); wasm build green (`scripts/wasm`); `scripts/check` runs
tests + ReleaseSafe native + wasm.

Acceptance gates:

- [x] `build.zig` compiles raylib (vendored), zjolt (vendored Jolt), zrecast
      (vendored Recast/Detour), Janet amalgamated — all pinned, all committed
      (spike: native compiled + native triangle passed; web gate
      impossible → pivot, see journal 2026-12-02)
- [x] emsdk + zig wasm target wired (`scripts/wasm`: zig objects + emcc link)
- [x] local script: `zig build test` + native build + wasm build
      (`scripts/check`)
- [x] WASM BINARY GATE (pivoted renderer): raylib renders a triangle
      natively (X11/OpenGL 3.3) AND in a browser tab (WebGL2, verified via
      headless Chromium screenshot)

## Phase 1 — Renderer core (8–15 sessions)

- [x] Window, orbit-camera (app-level), glTF mesh loading
  (2026-12-02, sessions 1–2; details in docs/journal.md)
- [x] Camera as engine system: engine-orbit camera (`src/camera.zig`)
      drives the glTF viewer; apps only feed pointer deltas and map the
      orbit position onto raylib's Camera (2026-12-02). No camera/ cfuns
      in the protocol yet — a default camera namespace waits for the
      human's protocol sign-off
- [x] Minimal ECS (entity store, transforms) — `src/ecs.zig`, tested;
      origin tags + bulk teardown match the protocol; no Janet cfuns yet
      (landed without a journal entry; verified by tests 2026-12-02)
- [x] Input as engine system: action-based config (`input/configure`,
      `pressed?`/`just-pressed?` from protocol), no raw keys in apps
      (2026-12-02; cfuns in `src/input_api.zig`, systems startup graph in
      `src/systems.zig`, demo in `examples/input-demo`; engine boot on
      wasm still pending, so the demo is native-only)
- [x] **Static geometry batching**: level meshes merged per material at
      import; acceptance: a ~500-object test level imports to <20 draw calls
      (2026-12-02; `src/render_batch.zig` + `examples/batch-view`: 528
      objects bake to 2 batches = 2 draw calls/frame, native + wasm)
- [x] Light budget defaults (one shadow-caster) + `(render/stats)` cfuns
      (2026-12-02; `src/lighting.zig` budget with warn-once, `render_stats`
      + `render_stats_api` cfun, `lit_shader.zig` shared; `FABULA_UNLIT=1`
      knob for the lit/unlit A/B; wasm verified in-browser by the human)
- [x] wasm target keeps working through every milestone — bundles rebuilt
      green at every session; final Phase 1 check: batch-view in a real
      browser at the rAF-capped 59 fps (2026-12-02)

Phase 1 status: complete (2026-12-02, sessions on this date). Open
leftovers recorded in docs/journal.md belong to later phases: engine
boot on wasm was closed by Phase 4 session 1 (fabula-hello-main boots
Janet on web); the cosmetic WebGL `vertexAttribPointer` noise in raylib's ES2 batch
path remains (raylib upgrade session).

### Shadow rendering — to happen in Phase 1

The light budget's shadow-caster slot grows an actual render pass
(supersedes "deferred" notes above). Agreed toggle structure so existing
scenes see zero behavior or frame-cost change until a scene opts in:

- Per-light `cast_shadows` flag (script-visible): budgeted directional
  defaults to off; point/spot stay no-shadow unless flagged (matches the
  floors-not-ceiling policy).
- Runtime knob `FABULA_SHADOWS=0` (web: baked at build time) skips the
  pass and sets `shadowEnabled = 0` in the shader — identical output and
  frame cost to today.
- Shader term uses the fixed-slot pattern (uniforms always present, no
  recompiles); unbound sampler or disabled flag evaluates to `lit`.
- The pass belongs to the render system (adapters may not need new calls
  if the engine drives the shadow pass when a caster is enabled).
- [x] De-risking spike first (option A): shadow-map over real glTF data
  with the lit shader's alpha-discard semantics — the one unproven
  wrinkle (transparent texels must discard in the shadow pass too, or
  the canopy self-shadows wrongly). Candidate host: examples/gltf-view.
  (2026-12-02; A/B in the host proved both halves: cutoff 0.0 — no
  discard — corrupts self-shadowing exactly across the canopies;
  cutoff 1.1 — all discarded — empties the map. Details in
  docs/journal.md.)
- [x] Engine adoption behind the toggle structure above (per-light
  `cast_shadows`, runtime knob, zero-cost off-path).
  (2026-12-02; `src/render_shadow.zig` + the fixed-slot shadow term in
  `src/lit_shader.zig`; FABULA_SHADOWS=0 verified pixel-identical to the
  pre-shadow build apart from the FPS label; web verified with the
  same raw-GLES3 depth texture and the Module.ENV bake.)

## Phase 2 — Physics (6–10 sessions)

- [x] Jolt init (single-threaded), body create/destroy, entity<->body
      sync (2026-12-03, first session; `src/physics.zig` seam with the
      two-layer rig, `spawnLinked`/`sync` against the ECS store, tested;
      host: `examples/physics-shapes`, the engine port of Jolt's official
      Hello World (floor + velocity drop) with the performance test's
      PyramidScene layout, raylib-primitive rendering; native gate and
      wasm bundle green — physics-on-wasm proven by a node probe:
      init/world/120 steps, box settles on the floor). wasm ABI findings
      (em_alloc 16-byte alignment, Jolt stack size, wasm32 mirror drift)
      in docs/journal.md
- [x] Raycast: `World.raycast(from, to)` -> body/pos/normal/fraction
      (narrow-phase query, COM-relative world-space surface normal);
      demo-verified with injected clicks (2026-12-03; `src/physics.zig`,
      host `examples/physics-shapes`)
- [x] Character controller (2026-12-03, session 3; `src/physics.zig`
      `Character`/`spawnCharacter` on Jolt's CharacterVirtual, wasm32
      mirror rework unblocked it; host `examples/physics-shapes` grew a
      playable capsule: WASD walk, Space jump, camera follow),
      walls/ramps probed: wall holds, 20 deg ramp climbs, 60 deg ramp
      refused (max_slope 50)
- [x] Determinism notes documented (fixed timestep; architecture.md
      Game loop section, 2026-12-03)

## Phase 3 — Navigation — COMPLETE (2026-12-03, both deliverables in
## two sessions; both agents-follow-path samples land here, the Janet
## protocol surface lands in Phase 4 with the rest of the cfuns)

User-shaped deliverables (2026-12-03): (1) a sample with agents moving
and avoiding obstacles; (2) the same combined with physics — static
geometry is baked as obstacles, dynamic bodies are not, so agents can
push them.

- [x] Navmesh bake from level meshes, Detour path query (2026-12-03,
      session 1; `src/nav.zig` seam: `Nav.bake` from an indexed
      triangle soup with agent dims (radius/2 cell size), buffer-based
      `findPath` (nearest-poly -> corridor -> straight path, `.partial`
      for unreachable goals) and `randomPoint`; tested — detour around a
      wall, partial-in-island, off-mesh -> null, random-on-mesh; host
      `examples/nav-agents`: one triangle soup feeds both bake and draw,
      six agents wander by random-goal -> corners; native gate, wasm
      bundle (245 KB, nav ffi minus tilecache/crowd/abi units) and
      headless Chromium pass)
      wasm bundle (245 KB, nav ffi minus tilecache/crowd/abi units) and
      headless Chromium pass)
- [x] Deliverable 2: physics + nav — static colliders baked as
      obstacles, dynamic pushable bodies excluded from the mesh
      (2026-12-03, session 2, same session as the milestone above per
      user instruction; host `examples/nav-physics`: the level soup is
      both the navmesh source and static Jolt bodies, dynamic crates
      are pushable bodies never baked, agents are CharacterVirtual
      characters driven along navmesh corners, chest-ray probe shoves
      crates via `physics.World.applyImpulse`-family velocity-set;
      FABULA_PROBE=1 pins a scripted lane: agent walked (-3,0)->(-9,0)
      THROUGH a crate at (-6,0) pushing it to x=-10.03; native gate,
      wasm bundle 1.72 MB (joltc + zrecast), headless Chromium pass)

## Phase 4 — Janet layer (6–10 sessions) — RESET, restart below

The first Phase 4 attempt (sessions 2–8: boot/cfun bridge, scenes,
ent/render spawn, phys/nav, camera/lights, netrepl, hot-reload) was
reset on the human's call: the examples carried too much boilerplate,
CI regressed (engine tests started linking the full raylib lib; wasm
bundles tripled by carrying jolt/zrecast/janet archives) and the API
shape changed underneath the work (fbl.<ns>/fn namespacing, map-only
register!, thin main). The signed-off protocol is the only deliverable
that survived — docs/protocol.md now carries the reset decisions:

- Every cfun is a member of a dotted module `fbl.<ns>` — scripts read
  `fbl.scene/register!`, never bare engine names. Editor-facing stubs
  ship under `scripts/lib/` (`fbl/<ns>.janet`); the engine imports
  each namespace at boot and fills the tables with real cfuns.
- `(fbl.scene/register! {:k1 def1 ...})` — map form only.
- Thin main: the engine evaluates `scripts/main.janet` at boot; hosts
  do boot / runFrame / device feed / protocol draw / present. Nothing
  else per example.

Restart plan (session boundaries flex). NEXT SESSION starts at 2.

1. [x] Harness + Janet boot + fbl bridge (2026-12-03; details in
   docs/journal.md): shared host harness (`host.run`), fbl.<ns> bridge
   filling the scripts/lib/fbl/ editor stubs with real cfuns
   (fbl.input, fbl.render live; errors propagate without crashing the
   engine), hello-main gate native + wasm (first web Janet boot). Gate
   met: hello-main boots, script errors eval-fail cleanly.
   - Keep the engine module raylib-free so the test suite stays light
     (CI-regression guard from the reset).
2. [x] Engine loop + fbl.scene (map register!, deferred switch/push/pop,
   delta factor) + fbl.input + fbl.draw (2026-12-03; details in
   docs/journal.md): engine runFrame (game hook -> scene updates ->
   deferred transition), input-demo ported to a pure Janet script whose
   whole Zig side is one host.run call (wasm bundle verified by a
   headless Chromium canvas screenshot matching native). Gate met:
   register! validates missing/cyclic deps, transitions deferred,
   delta factors scale a single scene's :update, XTEST-injected W walks
   the sphere through the whole chain (key -> poll -> action query ->
   script update -> draw queue -> present).
3. [x] fbl.ent + fbl.render spawn (+ gltf-view port) (2026-12-03;
   details in docs/journal.md): data-first entities over the ECS store
   (engine-managed :mesh/:pos/:rot/:scale keys + script-private data
   bag), gltf/glb asset cfuns with the node data parsed engine-side
   (pure, testable) and the GPU half behind a host loader hook, harness
   auto-draw of :mesh entities under the lit shader + default shadow
   rig + camera auto-framing, and gltf-view as a pure Janet script.
4. [x] fbl.phys + fbl.nav (physics-shapes + nav-agents ports, script-drawn
   via fbl.draw) (2026-12-03; details in docs/journal.md): phys ids are
   entity ids with an ent-teardown hook freeing bodies/characters, the
   engine runFrame carries the fixed-timestep physics step (1/60,
   catch-up cap 5, dt 0 while hidden via the harness), and comptime
   feature switches keep script-only wasm bundles jolt/zrecast-free.
   Port gaps recorded for later sessions: draw rotation knob, line
   primitive, camera follow/picking.
5. [x] fbl.camera + lights (nav-physics port) (2026-12-04; details in
   docs/journal.md): the full camera mode surface (set-mode!/
   update!, follow damp, first-person, screen-ray picking, orbit
   rotate/zoom; harness pointer feeds + pose publish) and the fbl.render
   light cfuns (light-add!/remove!/set! over the budget rig; shader
   hookup lands with Phase 5); fbl.draw grew the rotation knob
   (optional rot on cube!/cube-wires!) and line! (the session-4 port
   gaps); nav-physics is a pure Janet port (soup bake, statics,
   pushable crates, CharacterVirtual wanderers, orbit-center camera
   follow, screen-ray click routing) — probe lane reproduces the Zig
   demo's push numbers (crate0 -> -10.03).
6. Port the remaining Zig examples as pure Janet scripts over the
   harness: batch-view, shadowmap, shadow-boxes. They proved the
   batching and shadow rigs and keep those paths exercised under the
   harness; the ports force the light-cfun shader hookup (directional
   + spot, light-set! position/color/intensity) and surface whatever
   overlay gaps they carry in the journal. triangle stays a pre-Janet
   build gate by design, not a port. One session each, or batched as
   capacity allows.
   [x] Partial (2026-12-07): the light-cfun shader hookup (directional
   + point + spot + the shadow-caster slot, per-frame from the
   fbl.render rig) + shadowmap and shadow-boxes as pure Janet scripts,
   including the animation surface the dancing robot forced
   (fbl.render/anim-count + anim-frame! over host anim hooks);
   details/docs/veto flags in docs/journal.md and the protocol render/
   section. The batch-view protocol question got its answer in the
   follow-up pass below.
   [x] Complete (2026-12-08): the primitive-mesh surface
   (fbl.render/gen-mesh! spec + optional color -> mesh handle, raylib
   GenMesh* behind a harness hook; engine stays raylib-free, engine
   suite tests it with stub hooks) + the bake surface the batch-view
   protocol question forced (fbl.render/bake! high-level instance bake
   over mesh handles -> the same handle type; render_batch stays the
   merge engine; sources pinned by engine-side refs until the baked
   handle releases; agent fills flagged for veto in protocol.md). The
   cube GLB stopgaps (assets/examples/cube-*.glb +
   tools/gen-cube-glbs.py) are deleted; shadowmap/shadow-boxes spawn
   their box geometry via gen-mesh!, and batch-view is a pure Janet
   script (16 instances of the fixture bake to 2 draw calls, 528
   objects; the fixture's mesh-bounds read sizes the grid; its
   FABULA_LIGHTS point-light A/B rides the light cfuns); ports look/
   behave like the Zig originals. Gaps recorded in docs/journal.md:
   bake sources are per-handle material groups (no cross-handle
   material dedup), baked handles are not bake sources, the point-only
   light hookup needed the harness to skip the depth pass (it would
   have rasterized into the main framebuffer), and the robot's per-draw
   RED tint stays impossible (tints live in materials).
   [x] (2026-12-08) One session each, batched: the two shadow demos and
   the batch-view port plus the mesh surface all landed in this pass.
7. [x] NetREPL native (2026-12-08; details in docs/journal.md):
   src/netrepl.zig server over raw Linux syscalls (std networking behind
   std.Io, which the engine does not carry), non-blocking, polled from
   runFrame; line protocol (netcat/telnet) `= result` / `E error` with
   Janet's own pretty printer for replies; dev-tooling build switch
   `-Dnetrepl=false` compiles zero server code (features.netrepl, the
   phys/nav pattern — down the Phase 6 game template defaults the
   shipped artifact off); runtime knobs FABULA_REPL=0/FABULA_REPL_PORT.
   Gate: socket round-trip in the engine suite (connect, eval, result,
   error) + live netcat probe against a running demo binary.
   - AMENDED same day for standard spork-netrepl editor clients — they
     speak the spork netrepl WIRE protocol, not a plain line protocol.
     src/netrepl.zig now auto-detects per connection: spork
     length-prefixed frames (4-byte LE + payload; 0xFF/0xFE control
     prefixes) vs netcat lines. Framed replies follow spork's chunk
     pattern so FIFO client callback queues bind the RESULT to the
     eval's callback: [0xFF reply, "", prompt, RESULT, prompt] with
     RESULT = captured print output + the pretty-printed value.
     Default port moved 9360 -> 9365 (the spork netrepl default; a
     default-configured editor client binds with zero config).
     Verified with a real spork-netrepl editor client session (connect
     + evals) and a client-emulation gate in the engine suite.
8. [x] Hot-reload (2026-12-08; details in docs/journal.md): fbl.game/
   reload! + mtime watch + module-cache drop; scene teardown + fresh
   register! makes re-definitions bind in the running game; watcher
   rides -Dnetrepl (game releases strip both), cfun stays everywhere.
9. [x] Web script hot reload (2026-12-08; details in docs/journal.md).
   PIVOT on the human's call after the first attempt: the netrepl
   WebSocket-bridge shape (a local proxy tool piping editor TCP to
   the page) was reverted — the editor netrepl workflow stays
   NATIVE-only, and the web live-edit loop is hot reload instead:
   the bundle's shell polls the served game scripts and mirrors
   saves into the virtual FS where the engine's own mtime watcher
   reloads (same machinery as native; save a script, the running
   wasm re-evaluates it). Gate: scripts/web-hotreload (save +
   re-eval + fix + second reload, asserted in-browser).
10. [x] Robot Arena (2026-12-09) proves combat and score in one
    Janet game. Raycasts gate punch hits, entity data holds health,
    physics impulses knock back capsule enemies, and the HUD shows
    health and score. See docs/journal.md for the API gaps and checks.
11. [x] Agent-refactor (flagged by the item-6 review, 2026-12-08; the
    agent does it, the human reviews): ALL TAGGED-TUPLE data shapes
    in the cfun surface go map-first — the human rejects
    tuple-as-variant encodings, not just gen-mesh!'s spec. Known
    instances: gen-mesh! spec (`[:cube w h d]`, agent fill) and
    fbl.phys/body-add!'s :shape prop (`[:box hx hy hz]`). New shape
    (agent fill): `{:kind :cube :size [w h d]}` / `{:kind :box :size
    [hx hy hz]}`. Touch the spec/shape parsers (render_assets_api
    genSpecOf; the shape parse in phys_api), the docs (protocol.md
    render/ + phys/ entries and their veto flags — amended right
    along with the code, regenerated editor stubs), and the call
    sites (shadowmap, shadow-boxes cube-spec; physics-shapes,
    nav-physics shape props). Number tuples (`[x y z]` positions,
    `[x y z w]` rotations, `[r g b]` colors) stay tuples — the
    protocol's transform-data rule; only VARIANT encodings change.
    DONE the same day (details in docs/journal.md): gen-mesh! spec
    and body-add! :shape are maps (:kind + :size), parsers/call
    sites/protocol entries/stubs amended, tuple form throws, and the
    same session stripped phase/session jargon from code and scripts
    per the standing comment policy (docs/** untouched).

The earlier attempt's engine-side learnings stay in journal.md history
(Janet keyword-call dispatch, fixed-timestep accumulator design, host
wall-clock dt, wasm syscall/link details).

## Phase 5 — glTF level pipeline (complete)

Skipped the old level-tool-integration phase (2026-12-09, human call;
the dropped decision record lives in the journal):
the level format is a glTF/GLB scene with custom properties instead of
any tool's scene-data JSON scheme (feles-tales precedent). Levels are
authored in Blender (or any glTF exporter that carries node extras);
Fabula consumes the GLB and maps node extras -> entities.

- [x] The glTF reader exposes node hierarchy, world transforms, mesh
  references, extras, and punctual light definitions.
- [x] Render batching, static Jolt bodies, and Recast baking use geometry
  from the loaded scene.
- [x] The Feles Tales Level 1 export is the shipped fixture. The Janet
  adapter maps the authored colliders, lights, player, enemy patrols,
  scores, and exit area. The exit prints the next level.

An in-house editor is NOT part of this roadmap. The extras convention
is editor-agnostic: any tool that can export glTF with custom
properties works. If an editor is ever added later, the engine
protocol it needs (selection, gizmos, undo) is the same one the game
uses.

## Phase 6 — Hardening (8–12 sessions)

- [x] Packaging, wasm binary budget check, docs update (2026-12-10,
      first session). The binary budget was already CI-enforced
      (scripts/web-guard, 20 MiB per `.wasm` file), so it closed as documented.
      The packaging shape landed: engine + host modules published from
      build.zig so downstream reaches them via its build.zig.zon
      dependency. Game boilerplate in template/ carries game content
      only. The wasm build and bundle contracts stay engine-owned:
      scripts/wasm-build runs from the game root through a `zig build
      wasm` step, so game repos redistribute no tooling. Verified by a
      real downstream checkout with a path dep (native + wasm +
      contracts green, starter scene boots and draws).
      architecture.md "Distribution" records the landed shape.
      Deferred: downstream CI template and asset packaging (wasm
      preload manifests).
- [x] Graphics settings with a Janet menu for internal resolution and
      FPS caps, render resolution separate from viewport size, inside
      Robot Arena (2026-12-10, same session). fbl.render grew
      set-resolution!, set-fps-cap! and settings (veto flags in
      protocol.md). The harness renders the 3D scene into an
      internal-resolution render texture and aspect-fits it back.
      Overlay, input and picking stay viewport pixels. The resolution
      keeps the viewport aspect and tracks the viewport until a script
      locks it. Web caps re-register the rAF loop (no asyncify).
      Robot Arena opens the panel with G (resolution presets
      25/50/75/100%, FPS cap 0/30/60/120/240). Native probes verified
      the menu, the 480x300 render in a 960x600 viewport, the
      aspect-keep adjust (a 400x400 request becomes a 400x250 texture,
      full-window blit, no letterbox) and the readback. Web: the
      rebuilt bundle boots in headless Chromium (no regression). A
      browser-side settings walkthrough stays for human review.
- [x] Packaging shape (sketched in docs/architecture.md): landed above.
      engine-as-lib (build.zig.zon dependency) + game boilerplate template
- [x] Graphics settings example with a Janet menu for internal resolution 
      and FPS caps. Keep render resolution separate from viewport size.
      This can go inside existing example (Robot Arena)
- [x] Packaged example, a new repo using the engine as zig lib and port Robot Arena
      to a new repository to use the engine.
- [x] Hot path: edit level in Blender -> re-export -> see changes via netrepl
      or web hot reload without restarting the game

## Phase 7 — Game-completeness features

Audio is the only whole engine system missing. The other items are
gameplay surfaces around systems that already work. Items 1–5 close
the "ship a small game" gap; items 6–13 follow. The full 1:1 raylib
API (619 functions) was reviewed and is not a roadmap goal.
After each step implemented add a example related to the new features added.
If possible always improve robot-arena with new features

- [x] Audio: compile `raudio.c` in the native and web builds, add the
      audio system to the startup graph, expose Sound and Music handles,
      positional playback, volume/pitch/pan, and streaming. Web audio
      needs browser gesture unlock (2026-12-18; `src/audio.zig` +
      `src/audio_api.zig` + `src/audio_host.zig`, startup graph
      default defs validated at boot, `scripts/web-audio.js` gesture
      unlock, `examples/audio-demo`; details in docs/journal.md)
- [x] UI, text, and 2D: font loading (TTF), text measurement/wrap/align,
      sprite and texture drawing, world-to-screen projection, filled 2D
      primitives and splines, char input for menus. (2026-12-18;
      `src/ui.zig` + `src/ui_api.zig` + `src/ui_host.zig`: fbl.render
      load-font!/unload-font!/load-texture!/unload-texture!/texture-size,
      fbl.draw text! opts/text-size, texture!/sprite!, filled 2D shapes
      and splines, fbl.camera/world-to-screen, fbl.input/chars;
      `examples/ui-demo`; details in docs/journal.md)
- [x] UI scaling and Robot Arena UI refactor: add a manual UI scale
      option for overlay drawing, then move Robot Arena's HUD and
      settings menu onto the UI/text surface with a runtime UI scale
      control. (2026-12-19; `src/ui.zig` + `src/ui_api.zig` hold the
      overlay scale for `fbl.draw/*` in UI units, `fbl.render/settings`
      reports `:ui-scale`, and `examples/robot-arena` loads the shared
      TTF font for its HUD/settings/debug panels with `[`/`]` scale
      presets; details in docs/journal.md)
- [x] Save data and persistence: storage abstraction for native files
      and browser storage (localStorage/IndexedDB). (2026-12-19;
      `src/storage.zig` + `src/storage_api.zig`: fbl.storage write!/read/
      delete!/has? over byte strings; native files under
      FABULA_SAVE_DIR (default save/), web localStorage through
      scripts/web-storage.js with a per-game prefix; `examples/save-demo`)
- [x] Enable coordinated slowdown/pause of time/delta between raylib/jolt/recast
      (2026-12-19; fbl.game/set-time-scale! + time-scale: one scaled
      delta drives the game hook, scene updates, Jolt fixed-step
      accumulation, camera damping, and raylib animation playback;
      input/drawing/frame counter stay real time; `examples/time-demo`
      combines physics, Recast agents, and an animated GLB)
- [x] Keyboard constants, instead typing numbers to define inputs, would be better
      to just use a imported constant (2026-12-19; `fbl.keys`
      namespace mirrors raylib 6.2 keyboard and mouse codes, generated
      stubs keep numeric values, and examples use `fbl.keys/*` instead
      of raw numbers (input-demo keeps raw codes as the legacy
      reference); details in docs/journal.md)
- [x] Materials and visual effects: per-entity tint or material
      override, alpha blending, normal/emissive/roughness maps, skybox
      and fog, post-processing (tonemap/bloom/AA), custom shaders,
      point/spot shadow options. (2026-12-19; `src/effects.zig` +
      `src/effects_api.zig` + `src/host_fx.zig`, `fbl.ent` material
      overrides, `lit_shader` maps/fog/point caster, `examples/effects-demo`;
      Robot Arena enemies blink red on damage; details in docs/journal.md)
- [x] Animation instances and blending: per-entity playback state, clip
      crossfade/blending, animation events, speed control, morph targets.
      (2026-12-19; `src/animation.zig` owns per-entity tracks, crossfade
      blend weights, event crossing/queues, speed, and morph weights;
      `src/gltf_nodes.zig` parses glTF morph target deltas and blend math;
      `fbl.ent/anim-play!/anim-stop!/anim-speed!/anim-time/anim-clip/
      anim-events/anim-weights!` + `fbl.render/anim-events!/morph-count`;
      harness applies per-entity poses with raylib's Ex blend and per-entity
      morph vertex updates; new `examples/animation-demo` (three robots on
      one handle with different clips/events/speed, crossfades, and the
      morph blob); details in docs/journal.md)
- [x] Physics gameplay hooks: contact and trigger events, sensors,
      collision layers and filters, joints, shape casts, filtered
      raycasts, more shapes, body rotation setter.
- [x] Asset pipeline beyond glTF: Image and Texture handles, render
      textures, runtime mesh buffers, procedural textures, lazy/async
      loading with a preload manifest. (2026-12-20; `src/ui.zig` +
      `src/texture_api.zig` add image/procedural image/texture-from-image
      handles and render textures, `fbl.draw/begin-target!`/`end-target!`
      and `set-scene-target!`; `src/render_assets.zig` +
      `src/render_assets_api.zig` add `mesh-new!`/`mesh-update!` dynamic
      buffers; `src/preload.zig` + `src/preload_api.zig` add the
      `fbl.assets` manifest queue stepped one job per frame; material
      maps and skyboxes accept texture handles; `examples/asset-demo`;
      Robot Arena got a procedural shock-pad texture, animated runtime
      mesh pad, and render-texture radar; details in docs/journal.md)
- [ ] Add an in-game loading screen example with a progress bar and error handling using `fbl.assets/preload!` and `fbl.assets/progress`.
- [ ] Entity and scene gameplay basics: entity query by origin/tag,
      gameplay transform hierarchy, events, prefab spawn helper,
      serialization.
- [ ] Input completeness: touch and gestures, gamepad
      rumble/mappings/connect events, mouse wheel for scripts, debug raw
      input surface.
- [ ] Navigation for crowds: Detour crowd and local avoidance, dynamic
      obstacles/tile cache, off-mesh links.
- [ ] Rendering scale and window config: instancing cfuns, LODs,
      fullscreen/resize/vsync/MSAA, cursor shape, title, icon, clipboard.
- [ ] Platform and browser interop: JS bridge for fetch, WebSocket,
      storage, fullscreen.
- [ ] Script DX: vector/quaternion/matrix library, game-script test
      runner integration, profiler and debug-draw helpers.
- [ ] **Refresh the Janet examples from before Phase 7.** Keep each demo
      focused on what it teaches. Follow the [scripting guide](scripting.md)
      and review each example using these patterns from Feles Tales.
    - Keep scene callbacks short. Give each step a name that describes
      its job. Pass state and settings into helpers. Destructure the
      fields they use and keep helpers private with `defn-` when possible.
    - Review nested `let` forms. Combine bindings that run together in
      one `let`. If an inner block makes a separate decision or performs
      a task you can name, extract a function. Keep calculations inside
      the branch that makes them safe, such as checking distance before
      dividing by it.
    - Separate decisions from effects. For example, in
      [nav-physics](../examples/nav-physics/scripts/main.janet), extract
      the waypoint and velocity calculations from `step-agent`. Test them
      with plain values for an empty path, a reached waypoint and a
      distant target. Keep raycasts and physics updates in `!` functions.
    - Use `?` for predicates. Use `when-let` or `if-let` when the bound
      value is the condition. Use `merge-into` for related table updates
      and `update` when a new value depends on the old one.
    - Use text layout and UI scaling for readable controls and stats.
      Use materials or lighting to highlight a selected agent or a
      raycast hit. Keep the raw key codes in `input-demo` as a reference.
    - Test new public pure functions, including edge cases. On native
      and web, verify that controls still work and the HUD fits at small
      and large viewport sizes.
- [ ] **Turn [Robot Arena](../examples/robot-arena/) into a wave survival
      game.** Replace the single round with a countdown, combat, a short
      break between waves, game over and restart. Advance when all enemies
      in the wave are defeated. Count each defeat once, whether the last
      hit came from a punch or the shock pad. Keep the score across waves.
      Increase enemy count and speed with tunable limits. Show the wave,
      remaining enemies, health, score and best score on the HUD. Add a
      space skybox and audio cues for incoming waves and hits. Save new
      records with `fbl.storage`. On native and web, play through three
      waves, pause during a countdown, lose and restart. Check that the
      new run starts clean and the best score survives closing and
      reopening the game, even after a lower score.

### Web asset delivery

The first milestone is done. Keep one set of paths and Janet scripts.
Native builds read files from disk. No folder markers or separate lists
for each target.

The [web guard](../scripts/web/build) limits the `.wasm` binary to 20 MiB.
Keep that guard. Today Emscripten puts assets in a separate `.data` file
that must finish downloading before the game starts. The existing
[`fbl.assets` queue](../src/preload.zig) delays handle creation only.

**Levels are game data.** Follow the Feles Tales pattern. Keep one
`:game` scene active. A Janet table maps level keys to GLB paths, the
next level and any custom behavior. Pass ready handles to a shared
level builder. Leave [scene registration](../src/scene_api.zig) alone.
Its `:preload` callback runs immediately before `:create`. Neither needs
to wait for downloads.

For example, call this helper from the game update with a key and path
chosen at runtime. Each level needs a distinct asset key.

```janet
(defn queue-level! [key path]
  (when (nil? (fbl.assets/status key))
    (fbl.assets/preload! {key {:kind :gltf :path path}})))

(when (or (>= progress 0.75) at-exit?)
  (queue-level! next-key next-path))
```

The threshold belongs to the game. The exit also requests the level if
the player skips the trigger. A single file can use `request!` instead.
For a group, queue the missing keys together and check only that group's
status. Queue shared models once and keep them alive across levels.

Implement in order, one milestone per session. Keep the animation frame
loop and existing Asyncify policy. Run the normal session gates and
append results to the journal after each milestone.

1. [x] **Load two levels in one game scene.** Start with the existing
   queue and packaged files. Extend [Feles Level](../examples/feles-level/)
   with the second CC0 map from Feles Tales (`resources/public/assets/level2.glb`).
   Update the existing asset credit. In [main.janet](../examples/feles-level/scripts/main.janet),
   keep the current level, pending target and exit request in game state.
   Queue the first level at startup. Draw a loading screen until ready.
   Early loading must leave the current world playable.

   At the exit, remember the request even if loading takes several frames.
   On failure, keep the current level and offer retry by releasing the
   failed key and queuing it again. Once ready, apply the swap at the
   start of a game update before walking entities. In
   [level.janet](../examples/feles-level/scripts/level.janet), accept
   the handle from `fbl.assets/get` instead of loading the path again.
   Remove old entities by origin, lights and navigation data. Release
   only the outgoing level's keys. Build the new world, attach the camera
   and reset level state. Never clear the whole queue on a level change.

   **Gate.** Verify direct entry, early loading, a skipped trigger,
   restart, and repeated swaps without registering or switching scenes.
   Check that no old colliders, lights or navigation data survive. Measure
   cold and warm startup before changing web packaging.

## Later / optional

### On-demand web assets

Keep the `.data` preload until startup size or load time becomes a
problem. These milestones replace it with per-file delivery:

- [ ] **Deliver individual files on demand.** Share one packaging step
      in [scripts/web/](../scripts/web/) between [wasm-build](../scripts/wasm-build)
      and [compile-examples](../scripts/web/compile-examples). Keep scripts
      and engine stubs in `.data`. Generate a deterministic index of game
      paths, sizes, dependencies and relative URLs based on file content.
      Use the same game paths as native in the example catalog. Reject
      conflicting paths and paths escaping declared roots. Publish identical
      bytes once. Keep URLs stable across unrelated edits.

      Load only the index at boot alongside the code and scripts. Add a
      loader under `scripts/web/js/` with up to four concurrent requests.
      Mount complete files at their game paths before decoding. Resolve
      local glTF and GLB buffers and images, skipping embedded data. Fetch
      the shader pair selected by [preloadLoad](../src/engine.zig).

      Poll file readiness from the engine. Skip waiting jobs and finish at
      most one handle per frame. Keep jobs `:pending` until usable. Report
      timeouts, bad responses, missing dependencies and decode errors as
      `:failed`. Share transfers across keys. Cancel unused transfers and
      ignore late results after release, clear, key reuse or shutdown. Free
      temporary buffers and unmount files after the last reader releases
      them. Keep streaming music files alive while open.

      Resolve URLs relative to the deployed game. Revalidate the index and
      document long-lived HTTP caching for content-based URLs. Update the
      guard and [Pages copy step](../scripts/site/build-pages) to verify and
      publish the referenced files. Keep parallel example builds safe.

      Migrate the template and examples to the queue as part of the
      packaging change. Replace direct path loads with ready handles and
      remove platform path fallbacks. Audit path-only calls such as
      `load-cubicmap!` before removing bundled assets. If a handle input
      needs a protocol extension, get maintainer approval for that specific
      change. Do not add a scene API or a second asset system.

      **Gate.** Build a temporary downstream game with over 20 MiB of unused
      assets. Verify zero bytes from those assets in `.data` or startup
      requests. Boot all examples and the template under a URL subdirectory.
      Verify overlapping transfers on a cold load. With caching enabled,
      change one texture and verify only its asset body transfers again.
      Test missing files, out-of-order responses and release during fetch.

- [ ] **Verify the same game on both targets.** Run the Feles Level
      example with identical Janet code on native and web.
      Test a fast exit, a failed download and retry, and repeated level
      changes. Hold the level 2 response in a browser test. Verify level 1
      still draws and accepts input during preparation. Assert zero level 2
      requests before the trigger, one transfer per unique file after it,
      no second transfer at the switch and no growth in retained files
      after repeated teardown. Compare startup bytes and time to first
      playable frame with the baseline. Measure the longest frame during
      loading. A large decode can still stall one frame.

      Update the scripting, architecture and template guides. Get approval
      to correct the bundle wording in [the protocol](protocol.md). Run
      `scripts/check`, `scripts/web/hotreload`, the release Pages build and
      a real downstream template build. Keep the large fixture temporary.

- [x] Bump everything to zig 0.17 (2026-12-18; Zig 0.17.1 on `PATH`, no
      vendored compiler in `tools/`)
- [x] Native macOS support (2026-12-20): GLFW/Cocoa and Apple SDK
      framework linkage, with the Janet input demo verified on Apple
      Silicon. Web stays the everywhere target.
- [ ] Native Windows support (optional).
- Jolt version bumps as own sessions, gated by ABI drift tests
- Consider vendors as forks and import as normal zig libs
- SharedArrayBuffer threading on web (currently deferred)
- KHR_lights_punctual if lights-as-empties proves clunky
- In-house glTF-scene editor (Janet-scripted editor behaviors) if the
  level workflow ever proves limiting
- Level round-trip polish: export -> import -> fix -> re-export stays
  fast (asset caching, extras -> components)
- Prefabs: a GLB/Blender object export as a reusable entity

Calibration: ~2–2.5 calendar months from empty repo to "author a level in
Blender, export GLB, import it, and script it live," assuming daily human
review — the in-house editor is gone from the critical path.
