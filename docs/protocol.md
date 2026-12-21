---
title: Janet API reference
slug: protocol
---

# Fabula Janet protocol

This is the API reference for Janet game scripts, editor tools, and
the live REPL. Changes to this contract require maintainer approval.
See the [scripting guide](scripting.md) for ways to use the API in a game.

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

Janet resolves `fbl.scene/register!` as member `register!` of module
`fbl.scene`. The portion after `/` is a single member name.

## Starting a game from Zig

The shared Zig host opens the window, reads input, advances the engine,
and draws entities with a `:mesh`. A game can start it with one call.

```zig
const host = @import("host");

pub fn main() !void {
    try host.run(.{ .title = "My Game", .scripts = "scripts" });
}
```

The `.scripts` option sets the directory for game imports and the
default entry script, `main.janet`. Set `.unlit = true` to display mesh
textures without scene lights or shadows. Set `.resizable = true` to let
the window resize; on web the canvas backing follows the browser
viewport instead of CSS-scaling the initial size. Scale HUD layout from
`(fbl.render/settings)` `:viewport`. The [game template](../template/)
includes the entry point used by the web build.

Most of a game's code is Janet: the main script (and the scenes it
loads) register scenes, drive behavior in `:update`, and draw their
visuals through `fbl.draw/*`. The engine auto-draws entities that
carry a `:mesh`; everything else is script-drawn. Nothing example-
specific lives in Zig unless it genuinely cannot (new device kinds,
new engine systems).

## Scene lifecycle (`fbl.scene/`)

Scenes follow a Phaser-like lifecycle. The engine updates scenes that
define `:update`. Clean up scene-local state in `:destroy`.

### `(fbl.scene/register! scenes opts?)`

Register a map of scene keys to tables or structs. Each scene can define
`:preload`, `:create`, `:update`, `:destroy`, and a `:depends` array of
scene keys. Scenes registered together can depend on each other. The
engine rejects duplicate keys and missing or cyclic dependencies.

Pass `{:start-only [:key1 :key2]}` to replace the active stack at the end
of the frame. The engine starts the listed scenes from bottom to top.
Keys must be registered and distinct. Omitted scenes stay registered and
can start later with `push!` or `switch!`. An empty list clears the
stack. Without `:start-only`, the caller controls scene activation.

### `(fbl.scene/switch! key)` / `(fbl.scene/push! key)` / `(fbl.scene/pop!)`

Change the active stack at the end of the frame. Scenes that leave run
`:destroy`. New scenes run `:preload`, then `:create`.

### `(fbl.scene/set-delta-factor! key factor)`

Scale the delta passed to one scene's update callback for effects such
as slow motion or pause. It multiplies the global time scale from
`fbl.game/set-time-scale!`. Other scenes and physics keep their usual
delta.

## Entities (`fbl.ent/`)

Entities are data-first: the caller passes a props table, the engine
keeps it and attaches handles. Game logic lives in scripts.

### `(fbl.ent/new! origin props)` → id

Create an entity with a required `origin` for bulk cleanup. Pass a
mutable `props` table or a struct literal that the engine copies into a
table. It can contain `:mesh` (a handle from `fbl.render/load-gltf`),
`:pos [x y z]`, `:rot [x y z w]`, `:scale [x y z]`, `:tint [r g b a]`
(floats 0 to 1), and script-private keys.
Set `:position-source` to an existing entity id to draw the mesh at that
entity's displayed position plus `:pos`. Character controllers and moving
rigid bodies supply a position interpolated between physics ticks.
The offset stays in world axes, and
`fbl.ent/get-pos` on the mesh entity returns the stored offset. If the
source is removed, rendering uses the stored position alone.

### `(fbl.ent/destroy! id)`

Destroy one entity.

### `(fbl.ent/remove-by-origin! origin)`

Remove all entities with the given origin, for example when unloading a
level.

### `(fbl.ent/set-pos! id [x y z])` / `(fbl.ent/get-pos id)`

Set or read an entity's position.

### `(fbl.ent/set-rot! id [x y z w])` / `(fbl.ent/get-rot id)`

Set or read an entity's rotation quaternion.

### `(fbl.ent/set-scale! id [x y z])` / `(fbl.ent/get-scale id)`

Set or read an entity's scale.

### `(fbl.ent/data id)`

Return the engine-owned mutable table for one entity. It can hold state,
timers, or counters. Store immutable values and replace them as needed.
Event hooks are intentionally open until gameplay proves the need.

### `(fbl.ent/set-tint! id color)` / `(fbl.ent/get-tint id)`

Multiply an entity's material albedo by `color`, a `[r g b]` or
`[r g b a]` tuple with float values from 0 to 1. An alpha below 1 enables
alpha blending. `get-tint` returns `[r g b a]` (default `[1 1 1 1]`).

### `(fbl.ent/set-material! id props)` / `(fbl.ent/clear-material! id)`

Override an entity's material per draw without touching the shared mesh
asset. `props` maps these keys:

- `:tint [r g b a]` — albedo multiplier.
- `:alpha n` — opacity from 0 to 1; values below 1 draw in the
  transparent pass with depth writes off.
- `:emissive [r g b]` — emissive color added after lighting.
- `:roughness n` — specular sharpness from 0 (shiny) to 1 (matte).
- `:albedo-map`, `:normal-map`, `:emissive-map`, `:roughness-map` —
  image paths or texture handles for the material maps.
- `:shader handle` — a custom shader from `fbl.render/load-shader!`.

Keys merge; a `false` value clears that key. `clear-material!` drops all
overrides and returns the entity to its base material.

### `(fbl.ent/anim-play! entity clip opts?)`

Start a clip on one entity's mesh. Options are a map:

- `:loop` — boolean, default `false`. A one-shot clip holds its final pose.
- `:speed` — playback speed factor, default keeps the current speed
  (starts at `1`). `0` freezes the clip.
- `:fade` — crossfade seconds from the current clip to the new one,
  default `0` (instant switch).
- `:start` — start time in seconds, default `0`.

Entities sharing one mesh handle keep independent playback state. Two
active clips blend during a crossfade; the outgoing clip keeps its own
time. Playback advances with the engine's scaled delta.

### `(fbl.ent/anim-stop! entity)`

Stop playback on the entity. Morph weights stay set.

### `(fbl.ent/anim-speed! entity speed)`

Set the entity's playback speed factor. Must be a finite number `>= 0`.

### `(fbl.ent/anim-clip entity)` / `(fbl.ent/anim-time entity)`

Return the active clip index and playback time in seconds, or `nil` when
the entity is not playing.

### `(fbl.ent/anim-events entity)`

Return an array of keywords for the animation events fired since the last
call, then clear the queue. Markers are registered with
`fbl.render/anim-events!`. Fading-out clips do not fire events.

### `(fbl.ent/anim-weights! entity weights)` / `(fbl.ent/anim-weights entity)`

Set or read the entity's morph target weights. `weights` is a sequence of
numbers with one entry per morph target (`fbl.render/morph-count`). The
default read returns zeros. Weights can be updated every frame and apply
to the entity's mesh without touching other entities sharing the handle.

## Input actions (`fbl.input/`)

Game code queries actions defined by the input configuration.

### `(fbl.input/configure! config)`

Pass a map of bindings. Use `:key->action` for keys and
`:button->action` for mouse buttons. Gamepad bindings require both
`:button->action` and `:axis-index->action`. Invalid configurations
throw. The older `fbl.input/configure` name is a compatibility alias.

`:button->action` uses raylib mouse button codes as-is and gamepad
button codes plus 256. For example, gamepad button 7 uses code 263.

### `(fbl.input/pressed? action)` / `(fbl.input/just-pressed? action)`

Check whether an action is held or was just pressed. The engine clears
`just-pressed?` flags at the end of the frame after update callbacks.

### `(fbl.input/axis action)`

Read the signed gamepad value from -1 to 1. If several axes bind the
action, the value with the largest magnitude wins. The result is zero
without input from a bound axis.

### `(fbl.input/pointer-pos)`

Return `[x y]` in viewport pixels, or `nil` outside the viewport or
while the pointer is captured.

### `(fbl.input/pointer-delta)`

Return `[dx dy]` in pixels since the previous update. Positive values
move right and down. Read the delta once per update for mouse look.

### `(fbl.input/set-pointer-capture! enabled?)` / `(fbl.input/pointer-captured?)`

Request or release relative pointer capture. The query reports whether
the pointer is currently captured. In a browser, click the canvas to
capture the pointer. Escape releases it and another click captures it
again while the request is enabled.

### `(fbl.input/chars)`

Return a UTF-8 string of the characters typed this frame, for menus and
text fields. It is empty when nothing was typed. The buffer clears at the
end of the frame like `just-pressed?`. Bind Backspace and Enter as input
actions to edit and submit text.

## Input constants (`fbl.keys/`)

Raylib 6.2 keyboard and mouse button codes as module constants. Use them
in `fbl.input/configure!` instead of raw numbers:

```janet
(import fbl/input :as fbl.input)
(import fbl/keys :as fbl.keys)

(fbl.input/configure!
  {:key->action {fbl.keys/w :forward fbl.keys/space :jump}
   :button->action {fbl.keys/mouse-left :punch}})
```

Keyboard names follow the raylib keys in kebab case: `fbl.keys/a` to
`fbl.keys/z`, `fbl.keys/zero` to `fbl.keys/nine`, `fbl.keys/f1` to
`fbl.keys/f12`, `fbl.keys/kp-0` to `fbl.keys/kp-9`, and names such as
`fbl.keys/space`, `fbl.keys/escape`, `fbl.keys/enter`,
`fbl.keys/backspace`, `fbl.keys/tab`, `fbl.keys/left`, `fbl.keys/right`,
`fbl.keys/up`, `fbl.keys/down`, `fbl.keys/left-shift`,
`fbl.keys/right-shift`, `fbl.keys/minus`, and `fbl.keys/equal`. Mouse
buttons are `fbl.keys/mouse-left`, `fbl.keys/mouse-right`,
`fbl.keys/mouse-middle`, `fbl.keys/mouse-side`, `fbl.keys/mouse-extra`,
`fbl.keys/mouse-forward`, and `fbl.keys/mouse-back`. The generated
`scripts/lib/fbl/keys.janet` stub lists every constant and its value.

## Audio (`fbl.audio/`)

Sound handles play short files loaded into memory. Music handles stream
from disk and refill every frame while playing. Handles are integers;
unload! releases the device resources. Files load from the game root on
native and the virtual file system on web (WAV, OGG, MP3, QOA). Browser
audio starts after the first click, tap, or key press (gesture unlock).

### `(fbl.audio/load-sound! path)` → handle
### `(fbl.audio/load-music! path)` → handle

Load a sound or open a streaming music file. Both throw on a missing
file or an unavailable audio device.

### `(fbl.audio/unload! handle)`

Stop and release a sound or music handle.

### `(fbl.audio/play-sound! handle props?)`

Start a sound. Optional `props` update its playback settings first:
`:volume` (default 1), `:pitch` (default 1), `:pan` from -1 to 1,
`:pos [x y z]` for positional playback (`false` clears it), and `:range`
(default 20). Positional playback attenuates linearly to zero at
`:range` and pans on the camera's right vector. While it plays, the mix
follows the active camera.

### `(fbl.audio/stop-sound! handle)` / `(fbl.audio/pause-sound! handle)` / `(fbl.audio/resume-sound! handle)`

Stop, pause, or resume a sound. Stop rewinds it.

### `(fbl.audio/sound-playing? handle)`

Return true while the sound is playing. Paused sounds report false.

### `(fbl.audio/set-sound! handle props)`

Update a sound's playback settings without starting it. Accepts the same
props as `play-sound!`; `:pos false` clears positional playback.

### `(fbl.audio/play-music! handle)` / `(fbl.audio/stop-music! handle)` / `(fbl.audio/pause-music! handle)` / `(fbl.audio/resume-music! handle)`

Control a streaming music handle. Music loops by default.

### `(fbl.audio/music-playing? handle)`

Return true while a music stream is playing.

### `(fbl.audio/set-music! handle props)`

Update a music stream: `:volume`, `:pitch`, `:pan`, and `:loop`
(boolean, default true).

### `(fbl.audio/seek-music! handle seconds)`

Seek a music stream to a non-negative time in seconds.

### `(fbl.audio/music-time handle)`

Return `{:played seconds :length seconds}` for a music stream.

### `(fbl.audio/set-master-volume! volume)` / `(fbl.audio/master-volume)`

Set or read the master volume from 0 to 1.

### `(fbl.audio/ready?)`

Return true when the audio device is initialized.

## Save storage (`fbl.storage/`)

Persistent key/value storage for save data on native and web builds.
Keys are strings of 1 to 128 bytes without `/`, `\`, or control
characters. Values are byte strings. Use Janet's `marshal` and
`unmarshal` to store structured data, for example
`(fbl.storage/write! "slot-1" (string (marshal state)))`.

Native builds write one file per key under the save directory
(`FABULA_SAVE_DIR`, default `save/`). Web builds store values in browser
`localStorage` behind a per-game prefix. Browser storage is small and
synchronous; keep save data compact.

### `(fbl.storage/write! key value)`

Store a byte string under a key. Throws when the key is invalid or the
storage backend cannot write.

### `(fbl.storage/read key)` → string or nil

Read a stored value. Returns `nil` when the key is missing.

### `(fbl.storage/delete! key)` → bool

Delete a key. Returns true when a value existed.

### `(fbl.storage/has? key)` → bool

Return true when a value exists for the key.

## Jolt physics (`fbl.phys/`)

One props table per component kind, builder style. Invalid props throw.
`:origin` is required on spawn props. The engine steps bodies and
characters once per fixed timestep (1/60, catch-up capped); scripts
never step physics.

### `(fbl.phys/body-add! props)` → id

Set `:shape` to one of these maps.

- `{:kind :box :size [hx hy hz]}`
- `{:kind :sphere :size [r]}`
- `{:kind :capsule :size [half-height r]}`
- `{:kind :tapered-capsule :size [half-height top-radius bottom-radius]}`
- `{:kind :cylinder :size [half-height r]}`
- `{:kind :hull :points [[x y z] ...]}` — 4 to 256 points, convex hull
- `{:kind :mesh :mesh source}` requires `:motion :static`. Pass a
  loaded mesh handle or a glTF geometry reference. The source includes
  glTF node transforms. Body `:pos` and `:rot` apply on top.

Other props include `:pos`, `:rot [x y z w]`, `:mass`, `:friction`,
`:restitution`, `:angular-damping`, `:sensor` (boolean, default
`false`), `:layer` (0 to 7, default 0), and `:mask` (an 8-bit layer mask
or a sequence of layer numbers, default all layers). Set `:motion` to
`:dynamic` (the default), `:static`, or `:kinematic`.

A body collides with another body only when both masks include the
other's layer. Static bodies never collide with each other. Sensor
bodies detect overlaps but do not block bodies or characters. Sensors
report their contacts through `fbl.phys/contact-events`.

### `(fbl.phys/body-remove! id)`

Remove a physics body.

### `(fbl.phys/body-pos id)` / `(fbl.phys/body-rot id)`

Read a body's position or rotation.

### `(fbl.phys/set-pos! id [x y z])` / `(fbl.phys/set-velocity! id [x y z])`

Set a body's position or velocity.

### `(fbl.phys/set-rot! id [x y z w])`

Set a body's rotation quaternion. The quaternion is normalized and the
body is activated.

### `(fbl.phys/set-layer! id layer mask?)`

Change a body's collision layer (0 to 7) and optional mask. Omit
`mask` to keep the current mask. A mask of `[0]` or `0` disables body
collisions for that body while queries can still see it.

### `(fbl.phys/apply-impulse! id [x y z])`

Apply an impulse to a body.

### `(fbl.phys/set-gravity! [x y z])`

Set the physics world's gravity vector.

### `(fbl.phys/raycast from to opts?)`

Query the physics world between steps. Returns a hit table with
`:body`, `:pos`, `:normal`, and `:dist`, or `nil`. Optional `opts`
map:

- `:mask` — 8-bit layer mask or sequence of layers the ray can hit.
- `:ignore` — entity id of one body to skip.
- `:sensors` — boolean, default `true`. Pass `false` to skip sensor
  bodies.

### `(fbl.phys/shape-cast props)`

Sweep a convex shape from `:from` to `:to` without rotating. Returns a
hit table with `:body`, `:pos`, `:normal`, `:dist`, and `:fraction`, or
`nil`. The shape uses the same map forms as `body-add!` except `:mesh`.
`:pos` is the contact point on the hit body and `:normal` points out of
it. Optional props are `:rot [x y z w]`, `:mask`, `:ignore`, and
`:sensors`, matching `raycast`.

### `(fbl.phys/contact-events)`

Drain contact events since the last call and return an array of maps:

- `:type` — `:added` when two bodies begin touching, `:removed` when
  they separate.
- `:a` / `:b` — entity ids of the two bodies, or `nil` when unlinked.
- `:sensor` — true when at least one body is a sensor.
- `:pos` / `:normal` — contact point and normal. Removed events keep
  the last contact pose when known, otherwise `nil`.

Persistent contacts are not queued.

### `(fbl.phys/joint-add! props)` → id

Add a joint between body `:a` and optional body `:b`. Without `:b`
the joint attaches body `:a` to the world. `:kind` is `:fixed`,
`:point`, `:hinge`, `:slider`, `:distance`, or `:cone`. Destroying
either body removes its joints.

- `:space` — `:world` (default) or `:local`.
- `:point [x y z]` or `:point-a` / `:point-b` — attachment point. In
  world space it defaults to body `:a`'s position; in local space it
  defaults to the body origin.
- `:auto-detect` — boolean. Fixed joints default to `true`; slider
  joints default to `true` when no point is passed.
- Hinge and slider: `:axis [x y z]`, `:normal [x y z]` (a
  perpendicular is picked when omitted), `:limits [min max]`, and
  `:friction` (maximum friction torque or force).
- Hinge limits use radians and must stay within `[-pi, 0]` and
  `[0, pi]`; slider limits use meters.
- Distance: `:min` / `:max` distances (negative keeps the automatic
  current distance).
- Cone: `:axis [x y z]` twist axis and `:half-angle` radians.

### `(fbl.phys/joint-remove! id)` → bool

Remove a joint. Returns true when it existed.

### `(fbl.phys/character-new! props)` → id

Create a Jolt `CharacterVirtual` controller. Props include `:origin`,
`:pos`, `:half-height`, `:radius`, `:max-slope-deg`, `:mass`,
`:max-strength`, `:layer`, and `:mask`. The engine steps the
controller. Characters respect collision masks and pass through sensor
bodies.

### `(fbl.phys/character-set-velocity! id [x y z])`

Set the controller's velocity.

### `(fbl.phys/character-velocity id)` / `(fbl.phys/character-on-ground? id)`

Read the controller's velocity or check whether it is on the ground.

### `(fbl.phys/character-remove! id)`

Remove a character controller.

## Recast and Detour pathfinding (`fbl.nav/`)

### `(fbl.nav/bake! meshes opts)`

Accepts a loaded mesh handle, a glTF geometry reference, a table
`{:verts [...] :tris [...]}`, or a sequence of these. The table uses
flat XYZ coordinates with local triangle indices. Walkable faces wind
upward. The agent `:radius` controls cell size. A successful bake
replaces the active navmesh. Pass `nil` and an empty options map to
clear it during scene teardown.

### `(fbl.nav/find-path from to)`

Returns an array of `[x y z]` waypoints or `nil`. An unreachable goal
can return a partial path when one exists.

### `(fbl.nav/random-point)`

Returns `[x y z]` on the navmesh or `nil`.

## Render assets, lights, and stats (`fbl.render/`)

### `(fbl.render/load-gltf path)` → handle

Load a glTF or GLB asset. The path is relative to the game root on
native and to the virtual file system on web. Textures and other files
referenced by the model load from the same folder. The engine frees GPU
resources when the last entity referencing the mesh is destroyed. Any
remaining resources are released on shutdown. See the
[scripting guide](scripting.md#assets).

### `(fbl.render/load-font! path size)` → handle

Load a TTF font at a base pixel size from 1 to 512 and return a font
handle. Use the handle with `fbl.draw/text!` and `fbl.draw/text-size`.
The default font stays available without a handle.

### `(fbl.render/unload-font! handle)`

Release a font handle.

### `(fbl.render/load-texture! path)` → handle

Load an image file as a texture and return a texture handle. Use it with
`fbl.draw/texture!`, `fbl.draw/sprite!`, material maps, and skybox
textures.

### `(fbl.render/unload-texture! handle)`

Release a texture handle.

### `(fbl.render/texture-size handle)`

Return a texture or render texture handle's pixel size as `[w h]`.

### Image handles

Image handles keep pixels in CPU memory as RGBA8. Use them to inspect or
edit pixel data, or upload them as textures.

- `(fbl.render/load-image! path)` → handle loads an image file.
- `(fbl.render/unload-image! handle)` releases an image handle.
- `(fbl.render/image-size handle)` returns `[w h]`.
- `(fbl.render/image-pixel handle [x y])` returns `[r g b a]` with
  values from 0 to 255.
- `(fbl.render/set-image-pixel! handle [x y] color)` writes one pixel.
  `color` is `[r g b]` or `[r g b a]` with values from 0 to 255.

### `(fbl.render/gen-image! spec)` → image handle

Generate a procedural image. `spec` is a map with `:size [w h]` from 1
to 2048 per side and `:kind`. Colors are `[r g b]` or `[r g b a]` from 0
to 255.

- `{:kind :color :color color}` — one solid color.
- `{:kind :checkered :cells [cx cy] :color-a a :color-b b}` — cell
  counts are positive integers.
- `{:kind :gradient-linear :start a :end b :direction degrees}` —
  direction is 0 to 360.
- `{:kind :gradient-radial :inner a :outer b :density n}` — density is
  from 0 to below 1.
- `{:kind :white-noise :factor n}` — factor is 0 to 1.
- `{:kind :perlin-noise :offset [x y] :scale n}` — offset is integer
  pixels, scale is positive.
- `{:kind :cellular :tile-size n}` — tile size must fit the image.
- `{:kind :pixels :data bytes}` — an RGBA byte string of exactly
  `width * height * 4` bytes in row order.

### `(fbl.render/image->texture! image opts?)` → texture handle

Upload an image handle as a texture. `opts` accepts `:filter`
(`:point`, `:bilinear`, `:trilinear`), `:wrap` (`:repeat`, `:clamp`,
`:mirror-repeat`, `:mirror-clamp`), and `:mipmaps` (boolean). The source
image stays owned by the caller.

### `(fbl.render/update-texture! texture image)`

Replace a texture's pixels from an image handle of the same size. The
texture handle stays valid, so materials and draw calls see the new
pixels.

### Render textures

Render texture handles are offscreen targets. They also work anywhere a
texture handle is accepted: `fbl.draw/texture!`, material maps, and
skybox textures.

- `(fbl.render/create-render-texture! [w h])` → handle creates a target
  from 1 to 4096 pixels per side.
- `(fbl.render/unload-render-texture! handle)` releases it.
- `(fbl.render/set-scene-target! handle)` renders the 3D scene into the
  render texture until cleared with `(fbl.render/set-scene-target! nil)`.
  The overlay stays on the viewport, so draw the target with
  `fbl.draw/texture!` to show it. Internal resolution and
  post-processing are bypassed while a scene target is set.

### `(fbl.render/load-cubicmap! image atlas [w h d])`

Build a textured mesh from an image with up to 65,536 pixels. Opaque
white pixels are walls. Opaque black pixels are cells with a floor and
ceiling. Column and row advance along positive X and Z, with the first
cell centered at X/Z zero. The atlas uses Raylib's cubicmap UV layout.

Returns `{:mesh handle :width n :height n :cells bytes}`. `:cells` is a
byte string in row order with `1` for walls and `0` for open cells. Use
the returned handle as an entity's `:mesh` for automatic resource cleanup.

### `(fbl.render/gltf-nodes handle)`

Returns node tables in file order. `:pos`, `:rot`, and `:scale` are local.
`:parent` and `:children` hold zero-based node indices. `:active` marks
nodes in the default scene. `:world-pos`, `:world-rot`, and `:world-scale`
describe the decomposed world transform. Use the column-major
`:world-matrix` when the transform includes shear.

A node's `:mesh` is a geometry reference `{:mesh handle :node index}`.
Its `:bounds` are local `[min max]` coordinates when the asset provides
bounds. `:extras` carries custom properties. `:light` carries the
referenced `KHR_lights_punctual` definition.

### `(fbl.render/anim-count handle)`

Returns the number of skinned animations on the asset, or `0` when it
has none.

### `(fbl.render/anim-frame! handle anim frame)`

Apply an animation pose each frame. The animation index is an integer.
The host wraps the non-negative `frame` at the animation's keyframe
count. Fractional frames blend adjacent poses.

### `(fbl.render/anim-play! handle anim loop?)`

Start a GLB or glTF clip from its first pose. Pass a clip index and a boolean.
Playback uses elapsed render time and the clip's authored duration. A one-shot
clip holds its final pose. A loop returns to its first pose at the end, so
author matching poses for a seamless loop. Entities sharing one handle also
share its playback state. Calling `anim-frame!` returns that handle to manual
playback. For per-entity playback, crossfades, events, and speed control, use
`fbl.ent/anim-play!`.

### `(fbl.render/anim-events! handle anim events)`

Register event markers for a clip on an asset. Pass an array or tuple of
maps `{:time seconds :name keyword}`. Playback from `fbl.ent/anim-play!`
fires an event when the active clip reaches or passes its time, including
loops. Pass an empty sequence to clear the markers. Entity queues are read
with `fbl.ent/anim-events`.

### `(fbl.render/morph-count handle)`

Return the number of glTF morph targets on the asset (0 when none). Morph
weights are per vertex-delta targets and are driven from scripts with
`fbl.ent/anim-weights!`. The count is the number of weights expected by
that function.

### `(fbl.render/gen-mesh! spec color?)` → mesh handle

Generate a primitive mesh from a spec map.

- `{:kind :cube :size [w h d]}`
- `{:kind :plane :size [w len res-x res-z]}`
- `{:kind :sphere :size [radius rings slices]}`
- `{:kind :cylinder :size [radius height slices]}`

Resolutions are whole numbers. Plane resolution starts at one. Sphere
and cylinder resolutions start at three. Tessellation must fit in the
renderer’s 16-bit vertex index space. Optional `:texture` is an image
path, such as `"assets/cube.png"`, applied to the albedo and freed with
the mesh. The optional `color` is an albedo tint with values from 0 to
1 and defaults to white. The returned handle works as an entity's
`:mesh` and supports lighting and shadows.

### `(fbl.render/bake! instances)` → mesh handle

Batch static geometry at import time. Pass an array or tuple of
`{:mesh handle :node index :pos [x y z]}` entries. The optional `:node`
selects a glTF node. The optional `:pos` translates the source. Pass
loaded or generated meshes as sources.

The result contains one mesh per material, with groups split at the
16-bit vertex index limit. Source meshes stay referenced until the
baked handle is released.

### `(fbl.render/mesh-bounds handle)`

Returns `{:min [x y z] :max [x y z]}` in scene space, or `nil`. Use the
bounds for instance layouts or camera framing.

### `(fbl.render/mesh-new! props)` → mesh handle

Create a runtime mesh from script data. The handle works as an entity
`:mesh`, with `fbl.render/mesh-bounds`, and as a `fbl.render/bake!`
source. `props` is a map:

- `:verts` — required flat XYZ numbers. The length is a multiple of 3,
  with at most 65,535 vertices.
- `:tris` — flat triangle indices. When omitted, vertices form
  consecutive triangles and their count is a multiple of 3.
- `:normals` — flat XYZ numbers. Smooth per-vertex normals are computed
  when omitted.
- `:uvs` — flat UV numbers, two per vertex.
- `:colors` — flat RGBA bytes from 0 to 255, four per vertex.
- `:color [r g b]` — albedo tint from 0 to 1 (default white).
- `:texture path` — optional albedo image path.

### `(fbl.render/mesh-update! handle props)`

Replace a runtime mesh's geometry. `props` accepts the geometry keys of
`mesh-new!` (`:verts` required, `:tris`, `:normals`, `:uvs`, `:colors`)
plus optional `:color`. Vertices and triangle counts may change. The
handle stays valid for entities using it, and an existing albedo texture
stays attached.

### `(fbl.render/light-add! props)` → id

Set `:kind` to `:directional`, `:point`, or `:spot`. `:cast-shadows`
defaults to `false` and `:enabled` defaults to `true`.

The shader supports one shadow map, four point lights, and eight
spotlights. The light rig accepts lights up to its capacity and warns
once when a scene exceeds the default budget. A point-light caster uses
a single downward-facing shadow map approximation; spots use a cone
caster and directional lights frame the scene bounds. All casters accept
`:shadow-bias` and `:shadow-strength`.

### `(fbl.render/light-remove! id)` / `(fbl.render/light-set! id props)`

Remove a light or update its properties.

### `(fbl.render/load-shader! spec)` → handle

Load a custom GLSL shader for entity materials. Pass two paths,
`(fbl.render/load-shader! vertex-path fragment-path)`, or a map
`{:vertex path :fragment path :vertex-es2 path :fragment-es2 path}`;
the ES2 entries are optional and used on web builds. Custom shaders use
raylib material conventions (`vertexPosition`, `vertexTexCoord`,
`vertexNormal`, `vertexColor`, `mvp`, `matModel`, `matNormal`,
`texture0`, `colDiffuse`). Assign the handle with
`fbl.ent/set-material!` `:shader`.

### `(fbl.render/unload-shader! handle)`

Release a custom shader handle.

### `(fbl.render/shader-set! handle props)`

Set custom shader uniforms. `props` maps uniform names (keywords,
symbols, or strings) to a number or a 1 to 4 number tuple. Values stay
set until changed.

### `(fbl.render/set-fog! props)` / `(fbl.render/set-fog! nil)`

Enable distance fog in the lit shader. `props` accepts `:color [r g b]`,
`:density n` (`0` disables), `:start n` (clear distance in front of the
camera before fog begins, default `0`), and `:enabled bool`. `nil`
disables fog and resets the start distance.

### `(fbl.render/set-skybox! props)` / `(fbl.render/set-skybox! nil)`

Draw a full-screen skybox behind the 3D scene. `props` accepts
`:texture` (an equirectangular image path), `:top`, `:horizon`, and
`:bottom` gradient colors, and `:enabled bool` (default `true`). `nil`
disables the skybox.

### `(fbl.render/set-post! props)` / `(fbl.render/set-post! nil)`

Apply post-processing to the 3D scene while the overlay stays crisp.
`props` accepts `:tonemap` (`:none`, `:reinhard`, `:aces`), `:bloom n`
(`0` disables), `:aa` (`:none`, `:fxaa`), and `:shader handle` for a
custom post shader from `fbl.render/load-shader!` (`false` clears it).
A custom post shader replaces the built-in post shader and receives
`texture0` plus `texelSize` and `aspect` uniforms. `nil` resets all post
effects.

### `(fbl.render/stats)`

Returns `{:fps n :draw-calls n :triangles n :meshes n}`.

### `(fbl.render/set-pixel-ratio ratio)`

Reserved for an explicit pixel ratio setting.

### `(fbl.render/set-resolution! [w h])`

Set the internal 3D render resolution. The host adjusts the height to
match the viewport's aspect ratio and scales the image to fit the
viewport. Input, drawing, and camera coordinates stay in viewport
pixels. By default the engine renders directly at viewport size.

### `(fbl.render/set-fps-cap! n)`

Set the target frame rate. Use `0` to remove the engine cap. Native
builds use raylib's frame delay. Web builds pace frames using
`requestAnimationFrame` timestamps.

### `(fbl.render/set-ui-scale! scale)`

Set the manual overlay UI scale, from `0.25` to `8`. The default is `1`.
2D `fbl.draw/*` calls queued after this call use UI units multiplied by
the scale. Positions, sizes, radii, line widths, font sizes, spacing,
wrap widths, texture destination sizes, and rotation origins all scale.
3D draws, camera projection, pointer input, and render resolution stay
in viewport pixels. Use `(fbl.render/ui-scale)` to convert pointer and
world-to-screen coordinates when drawing UI in scaled units. Texture
source rectangles and sprite cell sizes stay in texture pixels.

### `(fbl.render/ui-scale)`

Return the current overlay UI scale, default `1`.

### `(fbl.render/settings)`

Returns a read-only snapshot of the current viewport, render
resolution, frame rate cap, and overlay UI scale as
`{:viewport [w h] :resolution [w h] :fps-cap n :ui-scale n}`.

## Asset preload manifest (`fbl.assets/`)

Queue asset loads by key and poll their progress. The engine loads one
pending job per frame, so heavy assets do not block startup. On web the
files still travel inside the bundle; the manifest defers their
initialization and upload.

Manifest keys are keywords, symbols, or strings of 1 to 128 bytes. A
descriptor map selects the asset kind:

- `{:kind :gltf :path p}`
- `{:kind :image :path p}`
- `{:kind :texture :path p}`
- `{:kind :font :path p :size n}` — size is optional and defaults to 16.
- `{:kind :shader :vertex v :fragment f :vertex-es2 v :fragment-es2 f}`
  — the ES2 paths are optional and used on web builds.
- `{:kind :sound :path p}` / `{:kind :music :path p}`

### `(fbl.assets/preload! manifest)`

Queue a map of asset keys to descriptors. Duplicate keys or invalid
descriptors throw before any job is added, so a failed call adds
nothing.

### `(fbl.assets/request! key descriptor)`

Queue one lazy load job under a new key.

### `(fbl.assets/ready? key)` → bool

Return true when a queued asset has loaded. Unknown keys throw.

### `(fbl.assets/status key)`

Return `:pending`, `:ready`, `:failed`, or `nil` for an unknown key.

### `(fbl.assets/get key)` → handle or nil

Return the loaded handle when ready, `nil` while pending, and throw when
the load failed. Unknown keys throw.

### `(fbl.assets/progress)`

Return `{:total n :pending n :ready n :failed n}`.

### `(fbl.assets/release! key)` → bool

Unload a ready asset handle and remove its job. Returns true when the
key existed. Pending and failed jobs are removed without unloading.

### `(fbl.assets/clear!)`

Unload every ready asset and clear the queue.

## Cameras (`fbl.camera/`)

Several engine-implemented modes; scripts pick one and drive it. The
published pose (`pos`/`target`) feeds the harness rl.Camera, so mode
switches move the actual view.

### `(fbl.camera/set-mode! mode props)`

- `:orbit` takes `:center` and `:distance`.
- `:follow` takes a `:target` entity ID, `:offset`, and `:lerp`. The
  camera sits at the followed point plus `:offset`. The followed point
  moves toward the entity at `:lerp` per second.
- `:first-person` takes `:pos`, `:yaw`, `:pitch`, and `:roll`. The angles
  use radians. A yaw of `0` faces positive Z.

All modes accept `:fov` for the vertical field of view in degrees, from
1 to 179. It starts at 50 degrees and stays set across mode changes.

### `(fbl.camera/update! props)`

Update properties for the active mode. Uses the same keys as
`set-mode!`. For example, set an orbit camera's `:center` each frame to
follow a moving point.

### `(fbl.camera/orbit-rotate! dx dy)` / `(fbl.camera/orbit-zoom! d)`

Rotate or zoom an orbit camera from a script. The host also sends drag
and wheel input to the orbit camera.

### `(fbl.camera/pos)` / `(fbl.camera/target)`

Returns the camera's position or target as `[x y z]`.

### `(fbl.camera/screen-ray)` / `(fbl.camera/screen-ray x y)`

Returns `{:pos [x y z] :dir [x y z]}` for a ray through a viewport pixel.
With no coordinates, it uses the current pointer position. The ray
matches raylib's `GetScreenToWorldRay` for the host's field of view and
viewport. Scripts can intersect it with a ground plane for picking.

### `(fbl.camera/aim-direction entity normal)`

Project the pointer ray onto the plane through the entity's displayed
position with the given world-space normal. Return a unit direction
from the entity toward the intersection, or `nil` for a parallel ray,
an intersection behind the camera, or a point at the entity.

### `(fbl.camera/world-to-screen pos)`

Project a world point to viewport pixels. Returns
`{:pos [x y] :visible bool}`, or `nil` when the point is behind the
camera. `:visible` is true while the projected point is inside the
viewport. It is the inverse of `fbl.camera/screen-ray` for the active
camera pose, field of view, and viewport.

## Drawing from scripts (`fbl.draw/`)

Janet draw calls queue primitives for the current frame. Call them
from `:update` or `:create`. The host draws the overlay in call order
alongside entities with a `:mesh`. Colors are `[r g b]` or `[r g b a]`
with values from 0 to 255. Coordinates and text sizes for 2D calls are
UI units, multiplied by `(fbl.render/ui-scale)` (default `1`, which
equals viewport pixels). They are not internal render resolution. Scale
a layout from `(fbl.render/settings)` `:viewport` when the window size
can change, or set a manual scale with `fbl.render/set-ui-scale!`.
3D draw calls, `fbl.camera/world-to-screen`, and pointer coordinates
stay in viewport pixels.

### `(fbl.draw/cube! pos he color)` / `(fbl.draw/cube! pos he color rot)`

Draw a solid cube. The optional `rot` is a quaternion `[x y z w]`.

### `(fbl.draw/cube-wires! pos he color rot?)`

Draw a cube outline. It also accepts an optional rotation quaternion.

### `(fbl.draw/sphere! pos radius color &opt position-source)` / `(fbl.draw/sphere-wires! pos radius color)`

Draw a solid sphere or a wireframe sphere. With a `position-source` entity id,
a solid sphere uses `pos` as a world-axis
offset from that entity's displayed position. The sphere is skipped if the
entity is removed before drawing.

### `(fbl.draw/capsule! pos half-height radius color)`

Draw a capsule.

### `(fbl.draw/cylinder! pos half-height radius color)`

Draw a cylinder.

### `(fbl.draw/line! from to color)`

Draw a 3D line segment, for example to show a path.

### `(fbl.draw/plane! pos [hx hz] color)` / `(fbl.draw/grid! rows spacing)`

Draw a plane or a debug grid.

### `(fbl.draw/text! string x y size color opts?)`

Draw text in UI units. The optional `opts` map accepts:

- `:font` — a handle from `fbl.render/load-font!` (the built-in font is
  the default).
- `:align` — `:left`, `:center`, or `:right`.
- `:valign` — `:top`, `:middle`, or `:bottom`.
- `:width` — wrap width in UI units. Words wrap at spaces; long words
  split by character.
- `:line-height` — line step multiplier (default `1.2`).
- `:spacing` — letter spacing in pixels (default `1`).

Without `opts`, the five-argument form draws the built-in font at integer
size.

### `(fbl.draw/text-size string size opts?)`

Measure text using the same size and layout options as
`fbl.draw/text!` and return `{:width n :height n :lines n}` in UI
units, so the result composes with other draw calls at the current UI
scale. Alignment and vertical alignment do not affect the size.

### `(fbl.draw/circle! [x y] radius color)` / `(fbl.draw/circle-wires! [x y] radius color)`

Draw a filled 2D circle or its outline in UI units. The radius
must be positive.

### `(fbl.draw/ellipse! [x y] [rx ry] color)` / `(fbl.draw/ellipse-wires! [x y] [rx ry] color)`

Draw a filled 2D ellipse or its outline in UI units. Both radii
must be positive.

### `(fbl.draw/line-2d! from to color thickness?)`

Draw a 2D line segment in UI units. The optional thickness
defaults to `1` and must be positive.

### `(fbl.draw/triangle! a b c color)` / `(fbl.draw/triangle-wires! a b c color)`

Draw a filled 2D triangle or its outline from three `[x y]` points.

### `(fbl.draw/polygon! points color)` / `(fbl.draw/polygon-wires! points color)`

Draw a filled convex polygon or a closed outline. `points` is a sequence
of at least three `[x y]` points.

### `(fbl.draw/spline! points color opts?)`

Draw a 2D spline through `points`. `opts` accepts `:kind`
(`:catmull-rom` default, `:linear`, `:basis`, `:bezier-quadratic`, or
`:bezier-cubic`) and `:thickness` (default `2`). Catmull-rom and basis
need four points, quadratic needs three, and linear needs two.

### `(fbl.draw/rectangle! [x y width height] color)` / `(fbl.draw/rectangle-wires! [x y width height] color)`

Draw a filled rectangle or an outline in UI units. X and Y locate
the top-left corner. Width and height must be positive. The outline
stroke scales with the UI scale.

### `(fbl.draw/texture! handle pos opts?)`

Draw a textured quad from a `fbl.render/load-texture!` handle. `pos` is
the top-left corner in UI units. `opts` accepts `:size [w h]` (default
texture size, both scaled from UI units), `:src [x y w h]` source
rectangle in texture pixels, `:color` tint, `:rotation` in degrees, and
`:origin [ox oy]` rotation offset from the top-left in UI units.

### `(fbl.draw/sprite! handle frame cell pos opts?)`

Draw one frame of a sprite sheet laid out left to right, top to bottom.
`cell` is the `[w h]` size of one frame in texture pixels. `pos`,
`:origin`, and `:scale` (default `1`) use UI units. `opts` also accepts
`:color` tint and `:rotation` in degrees. Out-of-range frames throw.

### `(fbl.draw/begin-target! handle clear?)` / `(fbl.draw/end-target!)`

Redirect the 2D draw calls queued between them into a render texture
handle. `clear` is an optional `[r g b]` or `[r g b a]` 0 to 255 color;
the default is transparent black. Coordinates inside a target use raw
target pixels and ignore the overlay UI scale. Draw targets do not
nest.

## Game loop and lifecycle (`fbl.game/`)

The engine steps physics at a fixed rate. It accumulates time between
frames, caps catch-up steps, and skips stepping while hidden.

### `(fbl.game/quit)`

Request that the game stop.

### `(fbl.game/set-update! fn)`

Register a callback that runs every frame with `{:frame n :delta dt}`.
The callback gets the global time-scaled frame delta. Scene-specific
delta factors do not apply to this hook.

### `(fbl.game/set-time-scale! factor)`

Set the global time scale for the next frame. Use `0` to pause, `0.5`
for slow motion, `1` for normal speed, and values above `1` to speed
up. The same scaled delta reaches the game hook, scene updates, physics
steps, camera damping, and animation playback. Input, drawing, and the
frame counter keep running, so paused scenes can still draw HUD and
read input. The factor must be a finite number greater than or equal to
`0`.

### `(fbl.game/time-scale)`

Return the current global time scale, default `1`.

### `(fbl.game/frame)`

Returns the current frame counter. The counter advances every rendered
frame even while time is paused.

### `(fbl.game/reload!)`

Schedule a script reload for the start of the next frame. The engine
drops cached game modules under the scripts root, runs `:destroy` on
active scenes, and clears scene registrations and the game update hook.
It then evaluates the entry script again in the same Janet environment.
The entry script registers the new scene functions and reinstalls the
game update hook if it uses one. Recreated scenes can spawn their
entities again. Top-level definitions from other sources, dynamic
bindings, and engine state survive.

Native builds with netrepl enabled watch the entry script and imported
modules under the game's scripts root. Web development builds mirror
saved files into the virtual file system. A successful reload logs
`fabula: hot reload applied`. A failed reload keeps the window open and
shows the error until a reload succeeds. See the [hot reload guide](scripting.md#hot-reload).

## glTF scene pipeline

Levels are glTF/GLB scenes with custom properties, authored in Blender
or any glTF exporter carrying node extras. Fabula imports its output;
it does not author levels. Engine guarantees: teardown removes by
origin and frees GPU resources.

Games load a glTF and read its active nodes from `fbl.render/gltf-nodes`.
They choose the geometry to batch, bake for navigation, or use for
static physics. Each game defines how custom properties become
entities, lights, and triggers. The Feles Tales example keeps its
mapping in `examples/feles-level/scripts/level.janet`.
