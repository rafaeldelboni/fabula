# Fabula — Janet Protocol

This is the contract between the engine and everything that scripts it:
game scripts, the editor, and the live REPL. The human maintains this
document. Engine code implements it; it does not extend it without
sign-off.

Design rules:

- Entities are opaque handles (integer ids). Never expose raw Zig
  pointers to scripts.
- Entities carry an **origin** tag at spawn; bulk cleanup removes by
  origin (level change = one call).
- Transform/position data crosses as Janet tuples or arrays of numbers.
- Every mutating function is safe to call from the REPL while the game
  loop is running (deferred or immediate execution noted per function).
- Error handling: invalid input returns Janet errors; script errors
  never crash the engine.
- **Native interop is namespaced under the `fbl` module tree.** A call
  reads `fbl.scene/register!`, never bare `scene/register!`: game
  scripts stay lint-clean in editors (no unknown-symbol noise on
  reserved names) and engine-bound names cannot collide with game code.
- Mutating functions end in `!` (docs/scripting.md naming rule).

## Why `fbl.<ns>/fn` resolves

Each namespace is a real Janet module (`fbl.scene`, `fbl.ent`, ...)
shipped as an editor-facing stub under `scripts/lib/`. The engine
imports every namespace at boot with the dotted alias and fills the
module tables with the real cfuns; scripts bind with the same import
when the editor needs static resolution:

```janet
(import fbl/scene :as fbl.scene)
```

Janet resolves `fbl.scene/register!` as module `fbl.scene`, member
`register!` — one level (verified: Janet module refs are one member
deep; nested paths like `fbl.scene.game/...` do not resolve).

## Host harness — the only Zig a game writes

There is ONE shared host harness (Zig, reused by every example and by
the real games). It owns everything that was repeated across the
attempt's examples so far: window + present, device feeds (keys/
buttons/axes -> fbl.input, pointer deltas -> fbl.camera), wall-clock dt,
the engine runFrame call, drawing entities that carry a `:mesh`, and
the `FABULA_*` harness (shot/stats/fps cap/repl gate) plus the
native/wasm entry shim. A game's entire Zig side is the harness call:

```zig
pub fn main() void {
    host.run(.{ .title = "my game", .scripts = "my-game/scripts" });
}
```

The script root is host opts data — no magic paths: game imports
resolve under `.scripts` (module path template `<scripts>/:all:.janet`)
and the main script defaults to `<scripts>/main.janet`.

Most of a game's code is Janet: the main script (and the scenes it
loads) register scenes, drive behavior in `:update`, and draw their
visuals through `fbl.draw/*`. The engine auto-draws entities that
carry a `:mesh`; everything else is script-drawn. Nothing example-
specific lives in Zig unless it genuinely cannot (new device kinds,
new engine systems).

Decisions recorded 2026-12-03 (protocol tuning day + the reset
follow-up):

- `fbl.<ns>/fn` namespacing (above), verified against Janet 1.43.
- `fbl.scene/register!` takes a MAP of scenes only (no key/def arity).
- Thin-main contract (above).

Planned namespaces (to be filled in as phases land):

## fbl.scene/ — lifecycle

Scenes follow a Phaser-like lifecycle, managed from Janet:

- `(fbl.scene/register! {:key1 def1 :key2 def2 ...})` — the map form is
  the only form. A def is a table/struct with optional `:preload`,
  `:create`, `:update`, `:destroy` functions and `:depends` (array of
  scene keys; missing and cyclic depends rejected). All scenes in one
  map share one graph validation, so they may depend on each other.
  Duplicate keys throw.
- `(fbl.scene/switch! key)` / `(fbl.scene/push! key)` / `(fbl.scene/pop!)`
  — deferred to end of frame (deactivating scenes run `:destroy`, new
  ones run `:preload` then `:create`).
- `(fbl.scene/set-delta-factor! key factor)` — time-scale one scene
  (slow-mo, pause) without affecting physics or other scenes.
- Update runs only for scenes with an `:update` fn; `:destroy` is the
  only place that must clean scene-local state.

## fbl.ent/ — entities

Entities are data-first: the caller passes a props table, the engine
keeps it and attaches handles. Game logic lives in scripts.

- `(fbl.ent/new! origin props)` -> id — `origin` is required (drives
  bulk teardown). `props` is a mutable table (or a struct literal,
  copied into an engine-owned table); it may carry `:mesh` (a handle
  from `fbl.render/load-gltf`), `:pos [x y z]`, `:rot [x y z w]`,
  `:scale [x y z]`, plus any script-private keys.
- `(fbl.ent/destroy! id)`
- `(fbl.ent/alive? id)` — true while the entity exists; the guard for
  script-side id lists (teardowns are immediate, and a netrepl client
  can remove entities from the live game — filter lists before any
  ent-state read, dead ids throw)
- `(fbl.ent/remove-by-origin! origin)` — bulk cleanup for level teardown
- `(fbl.ent/set-pos! id [x y z])`, `(fbl.ent/get-pos id)`
- `(fbl.ent/set-rot! id [x y z w])`, `(fbl.ent/get-rot id)`
- `(fbl.ent/set-scale! id [x y z])`, `(fbl.ent/get-scale id)`
- `(fbl.ent/data id)` -> the per-entity mutable table (FSM state,
  timers, counters). Engine-owned; value-level immutability discipline:
  keep immutable values inside and swap whole values. Event hooks are
  intentionally open until gameplay proves the need. Bodies and
  characters spawn without a bag; reading data materializes one on
  demand (the combat proof hangs :hp on phys entities).

## fbl.input/ — action-based

Game code queries actions, never raw keys:

- `(fbl.input/configure! {:key->action ... :button->action ...
  :axis-index->action ...})` — gamepad keys optional, but both gamepad
  maps required together or neither; invalid config throws
- `(fbl.input/pressed? action)`, `(fbl.input/just-pressed? action)`
- `just-pressed?` flags clear at end of frame after update callbacks

## fbl.phys/ — physics (Jolt)

One props table per component kind, builder style. Invalid props throw.
`:origin` is required on spawn props. The engine steps bodies and
characters once per fixed timestep (1/60, catch-up capped); scripts
never step physics.

- `(fbl.phys/body-add! props)` -> id — props: `:shape` (one of
  `{:kind :box :size [hx hy hz]}`, `{:kind :sphere :size [r]}`,
  `{:kind :capsule :size [half-height r]}`,
  `{:kind :cylinder :size [half-height r]}`), `:pos`,
  `:rot [x y z w]`, `:motion :dynamic` (default) | `:static` |
  `:kinematic`, `:mass`, `:friction`, `:restitution`,
  `:angular-damping`
  - `{:kind :mesh ...}` (static terrain/level bodies only; Jolt
    MeshShape, triangle soup) is not in the parse surface yet; dynamic
    mesh props go through a convex hull shape (to come with Phase 5
    colliders).
- `(fbl.phys/body-remove! id)`, `(fbl.phys/body-pos id)`,
  `(fbl.phys/body-rot id)`, `(fbl.phys/body-velocity id) -> [x y z]`,
  `(fbl.phys/set-pos! id [x y z])`,
  `(fbl.phys/set-velocity! id [x y z])`,
  `(fbl.phys/apply-impulse! id [x y z])`,
  `(fbl.phys/set-gravity! [x y z])`
- `(fbl.phys/raycast from to)` -> hit table
  `{:body :pos :normal :dist}` or nil; runs between steps
- `(fbl.phys/overlap-sphere pos radius)` -> array of entity ids (bodies
  and characters) whose bounds intersect the sphere at pos —
  bounds-accurate (shape AABBs, never exact hulls), statics included,
  so scripts filter against their own id sets. Runs between steps like
  raycast. Sensor/trigger logic is script polls at a position + radius
  from here: a zone trigger is a poll at the zone center each frame,
  an area attack is a poll around the attacker; bodies solving
  collisions remain the engine's job (proof: examples/combat). Agent
  fill flagged for veto (the combat proof example's sensor/trigger
  gap).

Character controller (CharacterVirtual under the hood); the engine
steps characters — scripts only set velocities:

- `(fbl.phys/character-new! props)` -> id — props: `:origin`, `:pos`,
  `:half-height`, `:radius`, `:max-slope-deg`, `:mass`,
  `:max-strength`
- `(fbl.phys/character-set-velocity! id [x y z])`
- `(fbl.phys/character-velocity id)`,
  `(fbl.phys/character-on-ground? id)`
- `(fbl.phys/character-remove! id)`

## fbl.nav/ — pathfinding (Recast/Detour)

- `(fbl.nav/bake! meshes opts)` — high-level: `meshes` is an array of
  mesh handles (level geometry) or an explicit soup table
  `{:verts [...] :tris [...]}`; opts: `:radius` (agent radius, drives
  cell size). A rebake replaces the active navmesh. Soup winding must
  face up.
- `(fbl.nav/find-path from to)` -> array of `[x y z]` waypoints or nil;
  unreachable goals yield a partial path when one exists
- `(fbl.nav/random-point)` -> `[x y z]` on the navmesh or nil (kept
  engine-side: the point must lie on the navmesh)

## fbl.render/ — assets, lights, stats

- Asset loading:
  - `(fbl.render/load-gltf path)` -> gltf handle (glTF/GLB)
  - `(fbl.render/gltf-nodes handle)` -> node tables
    `{:name :extras :pos :rot :scale}` — names + custom properties as
    data for the feles-tales-style adapter pattern (glb scene ->
    entities). The full level/ mapping lands with Phase 5.
  - `(fbl.render/anim-count handle)` -> n — skinned animations on the
    asset (0 when none); `(fbl.render/anim-frame! handle anim frame)`
    — apply a pose per frame; `frame` is a script-owned counting value
    that the host wraps modulo the animation's keyframe count. Agent
    fill flagged for veto (the shadowmap port's dancing robot). Poses
    are asset-scoped: one animated mesh entity per handle — the combat
    proof drives the player body's anims with a state
    machine (idle/walk/jump/punch); a second animated entity on the
    same handle would mirror the pose (share deliberately or load the
    asset twice).
  - `(fbl.render/gen-mesh! spec color?)` -> mesh handle — a primitive
    mesh from a spec map (`{:kind :cube :size [w h d]}`, `{:kind
    :plane :size [w len res-x res-z]}`, `{:kind :sphere :size [radius
    rings slices]}`, `{:kind :cylinder :size [radius height slices]}`);
    optional `color` is the material albedo tint, floats
    0-1 (default white). The handle is the same type load-gltf
    returns: attachable to `:mesh` entities, lit, shadow-casting.
    Agent fill flagged for veto (replaces the cube-GLB stopgaps the
    shadowports shipped in the first item-6 pass).
  - `(fbl.render/bake! instances)` -> mesh handle — static geometry
    batching over mesh handles: `instances` is an array/tuple of
    `{:mesh handle :pos [x y z]}` (an instance expands to every mesh
    of the handle, each translated by `:pos`), and the result is one
    batched handle with one mesh per material internally (a level's
    worth of repeated meshes in a handful of draw calls; groups split
    at the u16 index space). Sources stay pinned (refcounted) until
    the baked handle releases. Static-only by design: the bake is an
    import-time data transform, not per-frame, and baked handles are
    not bake sources. Agent fill flagged for veto (the batch-view
    port's protocol question: scripts cannot read mesh vertex/index
    data, so batching ships as this high-level call, not raw vertex
    plumbing).
  - `(fbl.render/mesh-bounds handle)` -> `{:min [x y z] :max [x y z]}`
    or nil — scene-space bounds (read-only; instance layouts,
    camera framing). Agent fill flagged for veto.
  - GPU resources free when the last entity referencing the mesh is
    destroyed (engine-side refcount; shutdown releases stragglers) —
    the implementable reading of the origin-teardown guarantee for
    shared assets
- Lights (budget policy: one shadow-casting directional by default,
  ~4 point/spot max):
  - `(fbl.render/light-add! props)` -> id — props: `:kind
    :directional | :point | :spot`, `:cast-shadows` (default false),
    `:enabled` (default true). Over-budget lights are rejected (throw);
    violations log once.
  - `(fbl.render/light-remove! id)`, `(fbl.render/light-set! id props)`
  - per-light position/color/intensity uniforms land with Phase 5's
    shader hookup
- `(fbl.render/stats)` -> `{:fps n :draw-calls n :triangles n :meshes n}`
- `(fbl.render/set-pixel-ratio ratio)` — explicit, never auto-halved

## fbl.camera/ — cameras

Several engine-implemented modes; scripts pick one and drive it. The
published pose (`pos`/`target`) feeds the harness rl.Camera, so mode
switches move the actual view.

- `(fbl.camera/set-mode! mode props)` — `:orbit` (props: `:center`,
  `:distance`), `:follow` (props: `:target` entity id, `:offset`,
  `:lerp` — pos = target + offset, the followed point damps toward the
  entity at `:lerp` per second), `:first-person` (props: `:pos`, `:yaw`,
  `:pitch`, yaw 0 faces +z)
- `(fbl.camera/update! props)` — mode-specific knobs (same prop keys;
  e.g. an orbit camera's `:center` per frame for scripted follow)
- `(fbl.camera/orbit-rotate! dx dy)`, `(fbl.camera/orbit-zoom! d)` —
  orbit-state wiring for scripted pointer driving (the harness also
  feeds drag deltas/wheel)
- `(fbl.camera/pos)` -> `[x y z]`, `(fbl.camera/target)` -> `[x y z]`
- `(fbl.camera/screen-ray)` / `(fbl.camera/screen-ray x y)` ->
  `{:pos [x y z] :dir [x y z]}` — ray through a screen pixel (default:
  the current pointer position), matching raylib's perspective
  GetScreenToWorldRay at the harness fovy/viewport. Picking is script
  math from here (intersect your ground plane and route the hit).

## fbl.draw/ — script-owned visuals

Immediate-mode primitives queued from Janet and flushed by the host
harness at present (batch is per-frame; cleared automatically — call
from `:update`/`:create` freely). Colors are `[r g b]` 0–255 tuples or
`[r g b a]`.

- `(fbl.draw/cube! pos he color)` / `(fbl.draw/cube! pos he color rot)`,
  `(fbl.draw/cube-wires! ...)` — optional `rot` quaternion `[x y z w]`
  (session-5 rotation knob; physics-synced props tumble correctly)
- `(fbl.draw/sphere! pos radius color)`,
  `(fbl.draw/sphere-wires! pos radius color)`
- `(fbl.draw/capsule! pos half-height radius color)`
- `(fbl.draw/cylinder! pos half-height radius color)`
- `(fbl.draw/line! from to color)` — 3D segment (path polylines,
  debug traces)
- `(fbl.draw/plane! pos [hx hz] color)`, `(fbl.draw/grid! rows spacing)`
- `(fbl.draw/text! string x y size color)`
- Draws from scripts are the ONLY non-Zig path to primitives; engine
  auto-draws entities with a `:mesh`; the two do not conflict (draws
  are an overlay batch ordered by call sequence).

## fbl.game/ — loop and lifecycle

- `(fbl.game/quit)`
- `(fbl.game/set-update! fn)` — fn runs every frame with
  `{:frame n :delta dt}` (`dt` = raw frame delta; scene delta factors
  do not apply to this hook)
- `(fbl.game/frame)` -> current frame counter
- `(fbl.game/reload!)` — re-evaluate the engine-loaded scripts
  (hot-reload); the environment survives
- The engine owns the fixed-timestep loop (accumulator, catch-up cap,
  skip-while-hidden); scripts never step physics themselves
- Hot-reload applies at the start of the next frame (never re-enters
  mid-frame): the game script modules under the scripts root drop
  from Janet's module cache, active scenes run :destroy and the
  registration graph clears, then the engine-loaded main
  re-evaluates in the same env (re-definitions replace; the fresh
  register! rebinds the new closures). Entities come back through
  the re-created scenes. Top-level defs from other sources, dyn
  bindings and engine states survive — agent fill flagged for veto,
  amended right along with the code
- The mtime watch (native: netrepl-enabled builds only; web dev
  bundles: the shell poller mirrors saved scripts into the virtual
  FS so the same watch fires — the reload! cfun stays everywhere)
  polls the engine-loaded scripts
  (main + module-cache entries under the scripts root) and reloads
  on change. A broken edit fails that frame's reload (error logged,
  sticky `hot-reload failed: <message>` line on the window until the
  next successful reload; the window keeps running); fixing the file
  reloads cleanly. Applied reloads log `fabula: hot reload applied`.

## fbl.level/ — Crocotile integration (Phase 5)

Levels are authored in Crocotile 3D. Fabula imports its output; it does
not author levels. Engine guarantees: teardown removes by origin and
frees GPU resources.

- `(fbl.level/load-croctile path)` — parse .ctrn / scene-data JSON,
  spawn entities from objects and instances (returns level root id)
- `(fbl.level/load-gltf path)` — same via glTF/GLB export; a script
  adapter over `fbl.render/load-gltf` + `fbl.render/gltf-nodes` +
  `fbl.ent/new!`
- `(fbl.level/instance-info id)` — source object name, tile layer,
  custom props (behavior attaches by marker)
- `(fbl.level/colliders-from-meshes)` — simple box/convex colliders
  from imported tile geometry

Marker convention: scripts attach behavior to Crocotile objects by
name or custom property (`spawn-player`, `light`, `nav-blocker`). The
mapping table lives in game scripts, not in the engine.

## editor/ — in-house editing (optional, later)

No deliverable in the current roadmap. If it ever happens: selection,
gizmos, grid/plane snap, tile stamping, undo/redo as fbl.editor/ cfuns.

Status: session 1 landed the editor stubs (scripts/lib/fbl/), the
shared host harness (`host.run`) and the fbl bridge with real cfuns for
fbl.input and fbl.render/session; session 2 landed the engine loop
(fbl.game hook + frame counter + quit), fbl.scene lifecycle, and the
fbl.draw immediate-mode queue; session 3 landed fbl.ent and the
fbl.render asset cfuns with harness auto-draw of :mesh entities and the
gltf-view port; session 4 landed fbl.phys and fbl.nav with the
physics-shapes and nav-agents ports; session 5 landed the full
fbl.camera mode surface (set-mode!/update!, follow damp, first-person,
screen-ray picking) and the fbl.render light cfuns (light-add!/
remove!/set! over the budget rig; shader hookup lands with Phase 5),
the fbl.draw rotation knob + line!, and the nav-physics port (wander,
crate push, orbit-center camera follow). Item 6 landed the light-cfun
shader hookup (directional + point + spot + the caster slot) and the
shadowmap/shadow-boxes ports, then the primitive-mesh surface
(gen-mesh!, bake!, mesh-bounds — agent fills flagged for veto) and the
batch-view port. The combat proof target (item 10) landed
fbl.phys/overlap-sphere and fbl.phys/body-velocity plus the demand
growth of fbl.ent/data bags for phys entities (all flagged for veto in
their entries). Debug harness flags (`FABULA_*`) stay out of the
protocol — example-host concerns. Game host cfuns (e.g. batchview/lights,
navphysics/probe) stay outside the fbl.* tree per the namespacing rule.
