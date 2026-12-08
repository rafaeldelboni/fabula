# Fabula — Roadmap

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
10. [x] Proof targets (2026-12-08): combat (sensors/triggers, health in
    ent/data, impulse knockback) and score (HUD) as
    examples/combat — a pure Janet script over the harness: hazard
    zone / melee pulse / pickups / projectile proximity / enemy aggro
    are overlap-sphere polls, hp hangs on phys entities through
    fbl.ent/data, kills knock bodies away with apply-impulse! + a stun
    window, and the HUD is fbl.draw/text!. The example rides the rest
    of the surface for coverage: scene stack (push!/pop! + pause over a
    zero delta factor, gameover via switch!), wave director in the
    fbl.game/set-update! hook, nav bake/find-path/random-point,
    gen-mesh! + bake! + robot.glb (gltf-nodes/anim-count/anim-frame!),
    point+spot lights, camera follow/first-person, screen-ray picking,
    raycast turret LOS and beam. The known gap (sensor/trigger
    overlap) got its mini tuning round, plus two lessons the example
    forced, all flagged for veto in protocol.md:
    `(fbl.phys/overlap-sphere pos radius)` (body/character bounds
    query, between steps — the sensor/trigger surface),
    `(fbl.phys/body-velocity id)` (read side; body-driven mobs refresh
    control velocity per frame and would otherwise eat the falling
    component), and fbl.ent/data materializing a bag on demand for
    entities spawned by fbl.phys (health on bodies). Engine gate: the
    combat script runs in the engine suite (stub GPU hooks) with an
    injected-key melee lane; kills land in the HUD text. Native
    ReleaseSafe + wasm bundle (phys+nav, NO_ASYNC) green.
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

## Phase 5 — Crocotile integration (4–8 sessions)

Levels are built in Crocotile 3D; Fabula imports its output.

- glTF/GLB path (preferred for geometry): already loads in Phase 1;
  map Crocotile custom properties (glTF node extras) to Janet-visible
  component data
- Scene-data JSON path: parse .ctrn / "Export Scene Data" JSON for
  objects, instances, lights, cameras, custom global properties
- `(level/load-croctile path)` and `(level/load-gltf path)` in protocol
- Marker convention: object names / custom properties attach behavior
  via a mapping table in game scripts
- Collider generation from tile geometry (boxes or convex hulls per
  instance)

An in-house Crocotile-style editor is NOT part of this roadmap. It can be
added later if the Crocotile round-trip ever proves limiting; the engine
protocol it needs (selection, gizmos, undo) is the same one the game uses.

## Phase 6 — Hardening (8–12 sessions)

- Level authoring round-trip polish: import, fix, re-import from
  Crocotile stays fast (asset caching, glTF extras -> components)
- Prefabs (Crocotile .c3dp object exports as reusable entities)
- Hot path: edit level in Crocotile -> reload -> see changes via netrepl
  without restarting the game
- Packaging; wasm binary budget check; docs update
- Phase 6 packaging shape (sketched in docs/architecture.md):
  engine-as-lib (build.zig.zon dependency) + game boilerplate template

## Later / optional

- SharedArrayBuffer threading on web (currently deferred)
- In-house Crocotile-style editor if the round-trip workflow ever
  proves limiting (Janet-scripted editor behaviors: auto-tile rules,
  randomizers)
- Jolt version bumps as own sessions, gated by ABI drift tests

Calibration: ~2–2.5 calendar months from empty repo to "author a level in
Crocotile, import it, and script it live," assuming daily human review —
the in-house editor is gone from the critical path.
