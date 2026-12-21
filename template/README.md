# My Fabula Game

Use Zig 0.17.1. Start writing your game in `scripts/main.janet`. The
Fabula version is pinned in `build.zig.zon`.

## Native

```sh
zig build run
```

The game reloads scripts on save. Connect a Janet REPL client to
`127.0.0.1:9365` to evaluate code while the game runs.

## Web

Run these commands with Zig 0.17.1 on your `PATH`. `zig build
install-tools` downloads the pinned Emscripten into
`~/.cache/fabula/tools`; `zig build wasm` uses your `PATH` Zig and the
cached emsdk to build the bundle.

```sh
zig build install-tools
zig build wasm
npx http-server zig-out/web
```

Open `my-game.html` from the local server. Physics and navigation are
enabled by default. Remove unused features from `--features` in
`build.zig` to reduce the `.wasm` binary size. The 20 MiB limit applies
only to this binary. Game assets in `.data` are separate.

The wasm bundle uses a 1 MB stack. Raise it with `zig build wasm -Dwasm-stack-size=2097152` if needed.

If the wasm page traps with `RuntimeError: index out of bounds`,
`memory access out of bounds`, or `unreachable` at startup or on a deep
call while the native build runs, the stack is probably too small. Raise
`-Dwasm-stack-size` and rebuild.

## Assets

Put game files in `assets/` and load them with a path from the game
root:

```janet
(fbl.render/gen-mesh! {:kind :cube :size [1 1 1]
                       :texture "assets/cube.png"})
```

Native builds read the folder from disk. `zig build wasm` preloads it
into the web bundle, so the same path works on both targets. Rebuild
the bundle after changing an asset. glTF models load the same way with
`fbl.render/load-gltf`.

The starter cube uses the CC0 texture `assets/cube.png`.

## Save data

Use `fbl.storage` to save data. Native builds write files under `save/`
(or `FABULA_SAVE_DIR`). Web builds use browser storage. Marshal Janet
data to a string before saving:

```janet
(fbl.storage/write! "slot-1" (string (marshal {:score 12})))
```

## Release

Use `-Dnetrepl=false` to disable hot reload and the native REPL.

### Linux and macOS

Install the [native build requirements](https://github.com/rafaeldelboni/fabula#setup)
for your platform and run:

```sh
zig build -Doptimize=safe -Dnetrepl=false
```

The executable is `zig-out/bin/my-game`. Run it from the game directory
so it can find `scripts/` and `assets/`.

Zig's `-Dtarget` selects the OS and CPU. Use `x86_64-linux-gnu` or
`aarch64-linux-gnu` for Linux, and `aarch64-macos` (Apple Silicon) or
`x86_64-macos` (Intel) for macOS. For example, on a Mac with the Apple SDK:

```sh
zig build -Dtarget=x86_64-macos -Doptimize=safe -Dnetrepl=false --prefix zig-out/macos-intel
```

The native build still needs the target's system libraries: OpenGL and
X11 for Linux, and the Apple SDK for macOS. Use a Linux machine or a
Linux VM or container for Linux builds, and a Mac for macOS builds.

### WebAssembly

On Linux or macOS, build the web bundle with Emscripten:

```sh
zig build install-tools
zig build -Dnetrepl=false wasm
```

Serve the files in `zig-out/web` together. Web builds default to `safe`.
Use `zig build -Doptimize=small -Dnetrepl=false wasm` for a smaller bundle.
