# Fabula — Scripting conventions

Patterns for Janet game scripts (`scripts/`). These are adapted from
feles-tales (ClojureScript/Three.js), where they held up over a full game:
the engine does not enforce them, but every Fabula example should follow
them.

## Naming

- Side-effecting functions end in `!` (`ent/spawn!`, `scene/switch!`).
  Everything else is pure and returns values.
- Keep functions small and pure where possible: pure logic is unit-testable
  and REPL-tunable. Side effects live at the edges.
- Give every `def`/`defn` a name a reader can pronounce on first pass
  (`forward-x`, not `fx`; `planar-len`, not `cl`). If a helper does a
  describable job, it becomes its own named fn — a 4-phase frame reads
  `(move-player) (draw-arena) (draw-bodies) (draw-hud …)`.
- Docstring what deserves it: module-level fns and anything exported to
  other scripts carry a one-line `(defn f "what it does" [args] …)`. The
  editor shows them on hover and the `fbl.` stubs already do this. Inside
  a small pure fn, well-named locals beat comments.

## Dependency injection, not globals

Pass what a function needs (system handles, entity stores, audio ctx) as
arguments or a `components` map — never reach globals. This is what makes
scripts mockable and REPL-friendlier: you can call a behavior with fake
components.

## FSM pattern

Game entities with state (player, enemies, HUD flows) use a small FSM:

- Each state declares `:enter-fn`, `:process-fn`, `:exit-fn`.
- `next!` only records the pending state; the actual transition happens
  **at the end of the frame**, after `:process-fn`. Never transition
  mid-frame — it causes order-dependent bugs.
- Keep FSM state in the entity data map, previous state included (useful
  for enter logic).

A reference Janet implementation ships with the engine (`scripts/lib/fsm.janet`).

## Levels as data + markers

- A level file is thin: paths, level key, load call. Geometry comes from
  Crocotile (glTF/GLB); behavior comes from the marker mapping table.
- Spawn everything from a level with one origin tag (e.g. `:level-2`);
  teardown is `ent/remove-by-origin!` plus explicit disposal of GPU
  resources handled by the engine.

## Scenes

- Game, HUD, menus, debug views are scenes. A scene holds localized state
  in its own table and cleans it in `:destroy` — nothing leaks across
  scene switches.
- Time-scaling (slow-mo, pause) goes through `scene/set-delta-factor`,
  not through ad-hoc delta math in scripts.

## Input

Query actions only. Key/gamepad mappings are data in one place. If you
find raw key codes in gameplay code, move them to the input config.

## Entity lists (stale ids)

Scripts keep entity ids in their own lists (mobs, projectiles, pickups).
Teardowns are immediate: `fbl.phys/body-remove!`, `fbl.ent/destroy!` and
origin cleanup free the entity during the frame, and a netrepl client
can remove entities from the running game at any time. Filter lists with
`(fbl.ent/alive? id)` before loops that read ent state
(`fbl.ent/get-pos`, `fbl.ent/data`, ...) — a stale id throws mid-frame.
Filter right after the code that removes things (attacks, pickups),
before the body-driven step loops; membership sets alone are not
enough because any teardown source can hit a listed id.

## Live tuning (netrepl)

Values the game reads every frame can be retuned live from a
connected netrepl client (the server speaks the spork netrepl
protocol; engine dev builds start it inside the running game on
127.0.0.1:9365, `FABULA_REPL_PORT` rebinds, `FABULA_REPL=0` or
`-Dnetrepl=false` ships without it — netcat's line protocol works
too). One Janet rule to respect:

- Declare tunables as `(var speed 10)` in the script and retune with
  `(set speed 8)` — `set` mutates the cell already-compiled code reads.
- `(def speed 8)` and `(var speed 8)` from the REPL on an
  already-var-bound symbol also retune: the netrepl rewrites them to
  `(set sym v)` (a raw def would fork a new binding the game cannot
  see — that is plain Janet, and the rule for any other client).
  Defs of new symbols and `defn` redefs keep normal behavior.
- Grouped tunables often read better as one mutable table:
  `(def cfg @{:speed 10 :range 20})`, read `(:speed cfg)`, retune with
  `(put cfg :speed 8)`. Tables mutate in place.

## Testing

- Pure functions get tests (Janet test runner via `jpm`); scripts and
  cfuns get exercised in the REPL against the running engine instead.
- Injected dependencies make fake components trivial — the feles-tales
  mock strategy (module aliases) has no Janet equivalent, so design
  functions to take data in rather than import engine modules.


## Modules — organizing game scripts

Game scripts import the fbl namespaces for the editor even though the
engine binds them at boot (`(import fbl/input :as fbl.input)` resolves
to scripts/lib/fbl/input.janet with the generated docstrings; the
module cache makes it free at runtime).

`scripts/main.janet` is the only file the engine evaluates by default;
it imports everything else. Imported scripts are plain Janet modules
(the game's script root is `host.run(.{ .scripts = ... })` data, not a
magic path — modules resolve under that root and main defaults to
`<scripts>/main.janet`):

- `(import ai/goblin)` loads `<scripts>/ai/goblin.janet` — the module
  path template `<scripts>/:all:.janet` is installed from the host's
  `.scripts` root (relative to the process cwd).
- One scripts root per game: keep every `import` under it. Modules
  resolving outside the root run fine but sit outside the reload
  boundary (not file-watched, not dropped by a reload) — that class
  is for engine-owned and vendor-installed scripts, not for sharing
  game code across projects. Don't reach outside with `../` paths.
- A module evaluates once per run — later imports hit the cache. A
  module-level `(var state @())` is a singleton shared game-wide; its
  top-level defs are its surface, reached as `goblin/update!`.
- One module evaluates once; keep side effects (engine calls) out of
  module load except for the main's scene registration, or the reload
  story gets murky.

## Hot reload

The engine re-evaluates the engine-loaded scripts without restarting
the game (docs/protocol.md game/):

- `(fbl.game/reload!)` schedules a reload, applied at the start of
  the next frame. Dev builds also reload automatically (every
  ~0.5 s) when a script file changes — native via the mtime watch,
  web via the shell's script poller (below) — and the watcher covers
  main and every module imported under the scripts root at boot or
  after the last reload.
- A reload drops the game script modules from Janet's module cache
  (the `fbl/<ns>` stubs and system modules stay cached), tears the
  scene graph down (active scenes run `:destroy`, entities clean up
  through the origin/destroy conventions), then re-evaluates main in
  the same environment. The fresh `register!`/`switch!` calls bind
  the new closures, so edited behavior is live immediately.
- The environment survives: top-level defs from other sources, dyn
  bindings (netrepl `(setdyn ...)` values) and engine states (netrepl
  server, asset store, live-tuned fbl cfuns) all stay.
- Script-module state resets: main re-creating `(var speed 8)`
  replaces the binding, so netrepl-tuned var values are lost — reload
  re-evaluation is a restart of the data main owns. Engine states
  (entities, physics bodies, mesh handles) survive unless the script's
  own `:destroy` cleans them.
- Keep side effects out of module load (nothing re-runs module bodies
  except after a cache drop; make each behavior a named defn instead).
- A broken edit fails the reload with the error logged and a sticky
  red `hot-reload failed: <message>` line on the window (the harness
  draws it until the next successful reload clears it); the game
  keeps running on the old definitions. Fixing the file reloads
  cleanly.
- The watcher is dev-bundle tooling: game-release native builds
  (`-Dnetrepl=false`) carry neither the netrepl server nor the
  watcher; web dev bundles carry the poller (below). The
  `(fbl.game/reload!)` cfun stays everywhere (a game can bind it to
  an in-game reload button); on web its re-evaluation reads the
  baked script FS unless the poller has refreshed it.

Workflow (native, netrepl client connected): save the file — the
watcher applies it within about half a second; over the wire call
`(fbl.game/reload!)` instead. Tune the reloaded behavior with
var/set or `(setdyn ...)` values from the client.

Workflow (web): serve the repo root (`python3 -m http.server 8000`)
and open `/zig-out/web/<bundle>.html`; the page polls the served
script files every second and mirrors any save into its virtual FS,
where the same watcher reloads it — save a script, the running wasm
re-evaluates it. Every applied reload logs `fabula: hot reload
applied`; a changed source logs `fabula: hot reload source changed:<path>`.
