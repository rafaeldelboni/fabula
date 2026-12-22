---
title: Scripting guide
slug: scripting
---

# Fabula scripting conventions

This guide covers the conventions used by Fabula's Janet examples.
Start a new game with the [template](../template/README.md) and write
its entry script in `scripts/main.janet`. Look up engine functions in
the [Janet API reference](protocol.md).

## Naming

- Side-effecting functions end in `!` (`fbl.ent/new!`, `fbl.scene/switch!`).
  Everything else is pure and returns values.
- Keep functions small and pure where possible: pure logic is unit-testable
  and REPL-tunable. Side effects live at the edges.
- Give every `def` and `defn` a name a reader can pronounce on first
  pass, such as `forward-x` or `planar-len`. Name each function after
  the job it does. A four-phase frame might read
  `(move-player) (draw-arena) (draw-bodies) (draw-hud …)`.
- Docstring what deserves it: module-level fns and anything exported to
  other scripts carry a one-line `(defn f "what it does" [args] …)`. The
  editor shows them on hover and the `fbl.` stubs already do this. Inside
  a small pure fn, well-named locals beat comments.

## Dependency injection

Pass dependencies such as entity stores as arguments or in a
`components` map. This lets you call the function with test data from
the REPL or a unit test.

## FSM pattern

Use a small finite-state machine (FSM) for entities with state, such as
the player or enemies.

- Each state declares `:enter-fn`, `:process-fn`, `:exit-fn`.
- `next!` records the pending state. Apply the transition **at the end
  of the frame**, after `:process-fn`, to avoid order-dependent bugs.
- Keep FSM state in the entity data map, previous state included (useful
  for enter logic).

## Levels as data + markers

- One game scene can run several levels. The [Feles Tales example](../examples/feles-level/scripts/main.janet)
  queues the next GLB with `fbl.assets/preload!` when the player covers
  75% of the distance along the Z axis from spawn to exit. At the exit,
  it waits for `ready?` and passes the handle from `get` to the builder.
- Give level entities one origin tag. When leaving a level, call
  `fbl.ent/remove-by-origin!` to release its entities and physics bodies.
  Remove script-owned lights, clear the navmesh and release the old
  asset key. Keep the next level's key and any shared assets.
- Read only active glTF nodes for the level. Use world transforms for
  spawn markers and pass each node's mesh reference to render, physics,
  or navigation as needed. See the [Feles Tales level loader](../examples/feles-level/scripts/level.janet).

## Scenes

- The game, HUD, menus, and debug views are scenes. Keep scene state in
  its own table and clean it up in `:destroy` when switching scenes.
- Use `fbl.scene/set-delta-factor!` for slow motion or pause in one scene.
  Use `fbl.game/set-time-scale!` to slow or pause the whole game: the
  same scaled delta reaches scripts, physics, camera damping, and GLB
  animation playback. Input and drawing keep running while paused.
- Drawing and text coordinates use viewport pixels by default. Set
  `(fbl.render/set-ui-scale! scale)` to draw 2D overlays in manually
  scaled UI units: positions, sizes, font sizes, and line widths
  multiply while the 3D scene and pointer coordinates keep viewport
  pixels. Read `(fbl.render/ui-scale)` to convert world-anchored or
  pointer positions when needed. The
  [Robot Arena](../examples/robot-arena/scripts/ui.janet) example uses
  this for its HUD and settings menu with a runtime scale control. For
  an automatic layout that keeps its proportions when the window or
  canvas size changes, read `(fbl.render/settings)` `:viewport` and
  scale from a design size. The
  [UI demo](../examples/ui-demo/scripts/main.janet) uses a 1100x720
  design frame centered in the viewport.

## Input

Query actions only. Key/gamepad mappings are data in one place. Use the
imported `fbl.keys/*` constants instead of raw key numbers:

```janet
(import fbl/keys :as fbl.keys)

(fbl.input/configure! {:key->action {fbl.keys/w :forward
                                     fbl.keys/space :jump}})
```

If you find key codes in gameplay code, move them to the input config.
Menus read typed text with `fbl.input/chars` and bind edit keys such as
`fbl.keys/backspace` and `fbl.keys/enter` as actions.

## Live tuning (netrepl)

Native development builds start a network REPL at `127.0.0.1:9365`.
Use a spork-compatible Janet client or connect with netcat for the
line protocol. Set `FABULA_REPL_PORT` to change the port. Use
`FABULA_REPL=0` to disable the REPL at runtime or build with
`-Dnetrepl=false` to leave it out of a release.

- Declare tunables as `(var speed 10)` in the script and retune with
  `(set speed 8)`. `set` changes the binding that compiled code reads.
- `(def speed 8)` and `(var speed 8)` from the REPL on an
  existing `var` binding also retune it. The netrepl rewrites both to
  `(set sym v)`. In plain Janet, a raw `def` makes a new binding while
  the game keeps reading the original one. New definitions and `defn`
  redefinitions follow Janet's usual rules.
- Grouped tunables often read better as one mutable table:
  `(def cfg @{:speed 10 :range 20})`, read `(:speed cfg)`, retune with
  `(put cfg :speed 8)`. Tables mutate in place.

## Testing

- Use the Janet test runner via `jpm` for pure functions. Exercise
  engine calls and game scripts from the REPL while the game runs.
- Pass dependencies as arguments so tests can supply their own data.

## Organizing game scripts into modules

Game scripts import the fbl namespaces for the editor even though the
engine binds them at boot (`(import fbl/input :as fbl.input)` resolves
to scripts/lib/fbl/input.janet with the generated docstrings; the
module cache makes it free at runtime).

The `.scripts` option of `host.run` sets the game script directory. The
engine evaluates `<scripts>/main.janet` by default. That file imports
the rest of the game as Janet modules.

- `(import ai/goblin)` loads `<scripts>/ai/goblin.janet`. The module
  path template is `<scripts>/:all:.janet`, with `.scripts` relative to
  the process working directory.
- Keep game imports inside one scripts directory. Engine and vendor
  modules can live outside it and stay loaded across reloads.
- A module evaluates once and later imports reuse it from the cache.
  A module-level `(var state @())` is shared across the game. Other
  scripts can call top-level definitions such as `goblin/update!`.
- Put engine calls in functions that run after import. Scene
  registration in the entry script can run when the module loads.

## Assets

Put game files in `assets/` at the game root and load them with a
relative path:

```janet
(def cube (fbl.render/gen-mesh! {:kind :cube :size [1 1 1]
                                 :texture "assets/cube.png"}))
(def model (fbl.render/load-gltf "assets/model.glb"))
```

- Native builds read `assets/` from disk. Web builds (`zig build wasm`)
  preload the folder at `/assets`, so the same path works on both
  targets. Rebuild the bundle after changing an asset; hot reload only
  watches scripts.
- `gen-mesh!` takes an optional `:texture` image for its albedo.
  `load-gltf` loads textures from the model's material; keep files the
  model points to next to it in `assets/`.
- `fbl.render/load-cubicmap!` takes a map image and an atlas image.
- `fbl.render/load-font!` reads a TTF font for UI text. Use the handle with
  `fbl.draw/text!` or `fbl.draw/text-size`, and unload it in `:destroy`.
  The examples share `assets/ui/font.ttf` (license in `assets/ui/`).
- `fbl.render/load-texture!` reads an image for `fbl.draw/texture!` and
  `fbl.draw/sprite!` sprite sheets.
- `fbl.render/load-image!` keeps an image in CPU memory for pixel edits
  and `fbl.render/image->texture!`. `fbl.render/gen-image!` builds
  procedural images (solid, gradients, noise, cellular, and raw pixels).
  `fbl.render/update-texture!` refreshes a texture from an edited image.
- `fbl.render/mesh-new!` and `mesh-update!` build runtime mesh buffers
  from script data. They work anywhere a mesh handle does, including
  entity `:mesh` and `fbl.render/bake!`.
- `fbl.render/create-render-texture!` creates an offscreen target. Draw
  into it with `fbl.draw/begin-target!`/`end-target!`, or render the 3D
  scene into it with `fbl.render/set-scene-target!`, then show it with
  `fbl.draw/texture!` or use it in a material map.
- `fbl.assets/preload!` queues a manifest keyed by name. The engine loads
  one job per frame; poll `progress`, `ready?`, and `status`, then take
  handles with `fbl.assets/get`. Use `fbl.assets/request!` for lazy
  loads and `release!`/`clear!` in scene teardown.
- `fbl.audio/load-sound!` and `fbl.audio/load-music!` read audio files
  with the same relative paths. Browser audio starts after the first
  click, tap, or key press; the web shell unlocks it automatically.
- The 20 MiB build limit applies to the `.wasm` binary. Game assets
  go into a separate `.data` file. The browser downloads it before the
  game starts, even for assets you request later with `fbl.assets`.

## Materials and effects

Entity materials are shared with their mesh asset, so visual changes per
entity go through `fbl.ent/set-material!` (or `fbl.ent/set-tint!`). The
host copies the material for each draw, which keeps other entities using
the same mesh unchanged. Use `:alpha` below 1 for transparency, and
`:normal-map`, `:emissive-map`, and `:roughness-map` with asset paths.
A `false` value clears one key; `fbl.ent/clear-material!` removes all
overrides. Damage flashes are a good use: set a bright `:tint` and
`:emissive` while a timer runs, then clear when it ends. The
[Robot Arena](../examples/robot-arena/scripts/entities/enemy/visual.janet)
enemies blink this way, and the
[effects demo](../examples/effects-demo/scripts/main.janet) shows the
full surface with skybox, fog, post-processing, and a custom shader.

Scene-wide looks live in `fbl.render`: `set-fog!`,
`set-skybox!`, `set-post!`, and custom shaders from `load-shader!`
(assign with `:shader` in the material map and update uniforms with
`shader-set!`). Post-processing renders the 3D scene offscreen and
leaves 2D overlay drawing untouched. `set-post!` also accepts `:shader`
for a custom post shader that receives the scene as `texture0` plus
`texelSize` and `aspect`, replacing the built-in post shader. The
[effects demo](../examples/effects-demo/scripts/main.janet) uses this
for its toggleable fisheye lens (`L`).

## Save data

`fbl.storage` stores byte strings by key. Native builds write files under
the save directory (`FABULA_SAVE_DIR`, default `save/`); web builds use
browser storage. Marshal Janet data to a string before saving:

```janet
(fbl.storage/write! "slot-1" (string (marshal {:score 12})))
(def save (if (fbl.storage/has? "slot-1")
            (unmarshal (fbl.storage/read "slot-1"))
            nil))
```

Check `fbl.storage/has?` before reading. Missing keys return `nil`, and
`delete!` is safe to call twice. See the
[save demo](../examples/save-demo/scripts/main.janet) and the
[asset demo](../examples/asset-demo/scripts/main.janet) for a complete
manifest, procedural texture, runtime mesh, and render target example.

## Hot reload

Save a Janet script and the development build reloads it in the running
game. This covers the entry script and modules imported under the game's
scripts directory.

### Reload during development

- **Native:** Save the file or evaluate `(fbl.game/reload!)` in the
  connected netrepl. Manual reload starts on the next frame.
- **Web:** Serve a development bundle with `npx http-server zig-out/web`.
  The page checks served scripts once per second and updates its virtual
  file system when they change. Rebuild the bundle after adding script
  files so the page can watch them.

Automatic reload is a development feature. Build native releases with
`-Dnetrepl=false` to disable the server and the watcher. Web releases
omit the browser poller. Games can still call `(fbl.game/reload!)`.
On web, that call reads the scripts currently in the virtual file system.

### What reload resets

On reload, Fabula removes cached game modules, calls `:destroy` on
active scenes, and clears scene registrations and the game update hook.
It runs the entry script again in the same Janet environment. Register
and start your scenes there, and reinstall the game update hook if you
use one. See [`fbl.game/reload!`](protocol.md#fblgamereload).

Script variables are initialized again. For example, if your script
declares `(var speed 8)`, a live adjustment to `speed` resets to `8`.
Separate REPL definitions and values set with `(setdyn ...)` survive.
Clean up scene-owned entities and resources in `:destroy` so a scene
can recreate them cleanly.

### Recover from a broken edit

Look for `hot-reload failed: <message>` in the game window and details
in the console. The window stays open. Fix the script and save again.
The next successful reload restores the scenes, clears the error, and
logs `fabula: hot reload applied`.
