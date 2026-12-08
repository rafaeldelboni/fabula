const std = @import("std");
// Generated with `zig translate-c vendor/janet/janet.h` (pinned janet 1.43.1).
const j = @import("janet_h.zig");
const c = j;

pub const ecs = @import("ecs.zig");
pub const fbl = @import("fbl.zig");
pub const janet = @import("janet_h.zig");
pub const jz = @import("jz.zig");
pub const input = @import("input.zig");
pub const input_api = @import("input_api.zig");
pub const render_stats = @import("render_stats.zig");
pub const render_stats_api = @import("render_stats_api.zig");
pub const scene_graph = @import("scene_graph.zig");
pub const scene_api = @import("scene_api.zig");
pub const render_assets = @import("render_assets.zig");
pub const render_assets_api = @import("render_assets_api.zig");
pub const ent_api = @import("ent_api.zig");
pub const phys_api = @import("phys_api.zig");
pub const nav_api = @import("nav_api.zig");
pub const draw = @import("draw.zig");
pub const draw_api = @import("draw_api.zig");
pub const game_api = @import("game_api.zig");
pub const camera_api = @import("camera_api.zig");
pub const light_api = @import("light_api.zig");
pub const lighting = @import("lighting.zig");
pub const lit_shader = @import("lit_shader.zig");
pub const camera = @import("camera.zig");
pub const systems = @import("systems.zig");
pub const render_batch = @import("render_batch.zig");
pub const render_shadow = @import("render_shadow.zig");
pub const physics = @import("physics.zig");
pub const nav = @import("nav.zig");
pub const netrepl = @import("netrepl.zig");
pub const reload = @import("reload.zig");
// Build feature switches (native build.zig sets both on; the wasm
// script compiles script-only bundles with phys/nav off so those
// bundles stay jolt/zrecast archive-free).
const features = @import("features");

// Keep all engine-module decls (and their tests) compiled into the test
// build even when unreferenced.
test {
    std.testing.refAllDecls(@This());
}

pub const Error = error{ JanetInitFailed, EvalFailed, OutOfMemory, PhysicsInitFailed };

// Last eval failure message, captured for the netrepl's error replies
// (one environment at a time; the engine is single-threaded).
var last_error_buf: [256]u8 = undefined;
var last_error_len: usize = 0;

pub fn lastError() ?[]const u8 {
    return if (last_error_len == 0) null else last_error_buf[0..last_error_len];
}

fn captureEvalError(what: []const u8, out: c.Janet) void {
    fbl.logError(what, out);
    const s = c.janet_to_string(out);
    const head = c.janet_string_head(s);
    const slice = s[0..@intCast(head.*.length)];
    // Copy before the next eval: janet_to_string's buffer is GC-managed.
    const n = @min(slice.len, last_error_buf.len);
    last_error_len = n;
    @memcpy(last_error_buf[0..n], slice[0..n]);
}

pub const BootOpts = struct {
    // Engine-owned editor stubs for the fbl.<ns> tree (vendored engine
    // files, not game scripts); overridable so games control the layout.
    fbl_lib: []const u8 = "scripts/lib",
    // NetREPL: builds carry the server code only behind -Dnetrepl
    // (features.netrepl, the phys/nav pattern); at runtime the host
    // harness knobs FABULA_REPL=0 / FABULA_REPL_PORT turn it off or
    // rebind it per run.
    repl: bool = true,
    repl_port: u16 = netrepl.default_port,
    // Game script root passed by hosts that want hot-reload: the
    // fbl.game/reload! cfun binds, and (native) an mtime watch covers
    // the engine-loaded scripts under this root. main defaults to
    // <root>/main.janet, the same rule the host harness applies.
    scripts: ?[]const u8 = null,
    main: ?[]const u8 = null,
};

pub const Engine = struct {
    env: [*c]c.JanetTable,
    // Owned by the engine; cfuns reach them through *_api.
    input: *input.State,
    render: *render_stats.State,
    scene: *scene_api.State,
    draw: *draw.Queue,
    game: *game_api.State,
    cam: *camera_api.State,
    ent: *ent_api.State,
    assets: *render_assets.State,
    lights: *light_api.State,
    // Set when the build's features module enables phys/nav; script-only
    // wasm bundles compile with them off and stay jolt/zrecast-free.
    phys: ?*phys_api.State = null,
    nav: ?*nav_api.State = null,
    // NetREPL server (native only, dev builds). Null unless the build
    // carries the feature and
    // the boot opts enable it.
    repl: ?*netrepl.Server = null,
    // Hot-reload state; null when the host passes no scripts root.
    reload: ?*reload.State = null,

    pub fn boot(opts: BootOpts) Error!Engine {
        if (c.janet_init() != 0) return error.JanetInitFailed;
        errdefer c.janet_deinit();
        var out_phys: ?*phys_api.State = null;
        var out_nav: ?*nav_api.State = null;
        const env = c.janet_core_env(null) orelse return error.JanetInitFailed;
        const st = fbl.allocator.create(input.State) catch return error.OutOfMemory;
        st.* = input.State.init(fbl.allocator);
        const rs = fbl.allocator.create(render_stats.State) catch return error.OutOfMemory;
        rs.* = .{};
        const sc = fbl.allocator.create(scene_api.State) catch return error.OutOfMemory;
        sc.* = scene_api.State.init(fbl.allocator);
        const dq = fbl.allocator.create(draw.Queue) catch return error.OutOfMemory;
        dq.* = draw.Queue.init(fbl.allocator);
        const gm = fbl.allocator.create(game_api.State) catch return error.OutOfMemory;
        gm.* = game_api.State.init(fbl.allocator);
        // Camera state: harness-published pos/target (camera cfuns).
        const cm = fbl.allocator.create(camera_api.State) catch return error.OutOfMemory;
        cm.* = .{};
        // Assets before entities: new! wires mesh handles into the store.
        const ra = fbl.allocator.create(render_assets.State) catch return error.OutOfMemory;
        ra.* = render_assets.State.init(fbl.allocator);
        const en = fbl.allocator.create(ent_api.State) catch return error.OutOfMemory;
        en.* = ent_api.State.init(fbl.allocator, ra);
        // Camera follow resolves entity poses through the store.
        cm.ent = en;
        // The fbl.<ns> stubs must be importable before the api modules
        // bind the real cfuns into them.
        try fbl.importAll(env, opts.fbl_lib);
        try input_api.register(env, st);
        try render_stats_api.register(env, rs);
        try scene_api.register(env, sc);
        try draw_api.register(env, dq);
        try game_api.register(env, gm);
        try ent_api.register(env, en);
        try camera_api.register(env, cm);
        const lg = fbl.allocator.create(light_api.State) catch return error.OutOfMemory;
        lg.* = .{ .allocator = fbl.allocator };
        try light_api.register(env, lg);
        if (comptime features.phys) {
            const ph = fbl.allocator.create(phys_api.State) catch return error.OutOfMemory;
            ph.* = phys_api.State.init(fbl.allocator, en) catch |err| {
                fbl.allocator.destroy(ph);
                return err;
            };
            try phys_api.register(env, ph);
            out_phys = ph;
        } else {
            out_phys = null;
        }
        if (comptime features.nav) {
            const nv = fbl.allocator.create(nav_api.State) catch return error.OutOfMemory;
            nv.* = nav_api.State.init(fbl.allocator);
            nv.seedRng();
            try nav_api.register(env, nv);
            out_nav = nv;
        } else {
            out_nav = null;
        }
        try render_assets_api.register(env, ra);
        var out_reload: ?*reload.State = null;
        if (opts.scripts) |root| {
            const rld = fbl.allocator.create(reload.State) catch return error.OutOfMemory;
            errdefer fbl.allocator.destroy(rld);
            var default_main_buf: [1024]u8 = undefined;
            const main_path = std.fmt.bufPrint(
                &default_main_buf,
                "{s}/main.janet",
                .{root},
            ) catch return error.OutOfMemory;
            try rld.init(fbl.allocator, root, main_path);
            out_reload = rld;
        }
        // Binds with or without a state (null state: reload! panics at
        // call time), so the editor stubs advertise the surface.
        try reload.register(env, out_reload);
        var out_repl: ?*netrepl.Server = null;
        if (comptime features.netrepl) {
            if (opts.repl) {
                const sp = fbl.allocator.create(netrepl.Server) catch return error.OutOfMemory;
                if (netrepl.Server.start(fbl.allocator, opts.repl_port)) |started| {
                    sp.* = started;
                    out_repl = sp;
                } else |err| {
                    fbl.allocator.destroy(sp);
                    var rbuf: [192]u8 = undefined;
                    const msg = std.fmt.bufPrintZ(&rbuf, "fabula: netrepl unavailable: {} (port {d})\n", .{ err, opts.repl_port }) catch
                        "fabula: netrepl unavailable\n";
                    fbl.logLine(msg);
                }
            }
        }
        const out = Engine{ .env = env, .input = st, .render = rs, .scene = sc, .draw = dq, .game = gm, .cam = cm, .ent = en, .assets = ra, .lights = lg, .phys = out_phys, .nav = out_nav, .repl = out_repl, .reload = out_reload };
        return out;
    }

    pub fn shutdown(self: Engine) void {
        input_api.clearRegistered(self.input);
        self.input.deinit();
        fbl.allocator.destroy(self.input);
        render_stats_api.clearRegistered(self.render);
        fbl.allocator.destroy(self.render);
        scene_api.clearRegistered(self.scene);
        self.scene.deinit();
        fbl.allocator.destroy(self.scene);
        draw_api.clearRegistered(self.draw);
        self.draw.deinit();
        fbl.allocator.destroy(self.draw);
        game_api.clearRegistered(self.game);
        self.game.deinit();
        fbl.allocator.destroy(self.game);
        camera_api.clearRegistered(self.cam);
        self.cam.deinit();
        fbl.allocator.destroy(self.cam);
        light_api.clearRegistered(self.lights);
        self.lights.deinit();
        fbl.allocator.destroy(self.lights);
        // Physics teardown before entities: the destroy hook is
        // detached, and bodies/characters free without touching the
        // (still-alive) entity store.
        if (comptime features.phys) {
            if (self.phys) |p| {
                phys_api.clearRegistered(p);
                p.deinit();
                fbl.allocator.destroy(p);
            }
        }
        if (comptime features.nav) {
            if (self.nav) |nv| {
                nav_api.clearRegistered(nv);
                nv.deinit();
                fbl.allocator.destroy(nv);
            }
        }
        // Entities release mesh handles first; remaining assets free via
        // the loader's unload hook (host-side raylib models).
        ent_api.clearRegistered(self.ent);
        self.ent.deinit();
        fbl.allocator.destroy(self.ent);
        render_assets_api.clearRegistered(self.assets);
        self.assets.deinit();
        fbl.allocator.destroy(self.assets);
        if (comptime features.netrepl) {
            if (self.repl) |srv| {
                srv.deinit();
                fbl.allocator.destroy(srv);
            }
        }
        // Hot-reload state; freed after the scene teardown that may
        // still read its paths.
        if (self.reload) |rld| {
            reload.clearRegistered(rld);
            rld.deinit();
            fbl.allocator.destroy(rld);
        }
        c.janet_deinit();
    }

    // Engine loop step: the game hook ticks with the raw delta, then
    // active scenes update with their delta factors and the deferred
    // scene transition applies, then physics steps on its fixed
    // timestep (catch-up capped, transforms synced into the entity
    // store). Script errors surface as eval errors.
    pub fn runFrame(self: Engine, dt_raw: f64) Error!void {
        self.game.frame += 1;
        // NetREPL polls before the frame's script work, so erroring
        // frames still feed it and eval'd lines affect this frame.
        if (comptime features.netrepl) {
            if (self.repl) |srv| srv.poll(self);
        }
        // Hot reload applies at the same boundary (a reload! from a
        // script update schedules it for the next frame; the mtime
        // watcher applies its detections here too).
        if (self.reload) |rld| try rld.tick(self);
        try self.game.tick(self.game.frame, dt_raw);
        try self.scene.step(self.game.frame, dt_raw);
        if (comptime features.phys) {
            if (self.phys) |p| p.stepFrame(dt_raw);
        }
    }

    pub fn shouldQuit(self: Engine) bool {
        return self.game.shouldQuit();
    }

    pub fn eval(self: Engine, source: [:0]const u8) Error!c.Janet {
        var out: c.Janet = undefined;
        if (c.janet_dostring(self.env, source.ptr, "eval", &out) != 0) {
            captureEvalError(source, out);
            return error.EvalFailed;
        }
        return out;
    }

    // Thin main contract: hosts evaluate scripts/<main>.janet at boot.
    // Janet's slurp reads the file so the same call works on the web
    // build (emscripten virtual FS) and native.
    pub fn evalFile(self: Engine, path: []const u8) Error!c.Janet {
        var buf: [1024]u8 = undefined;
        const src = std.fmt.bufPrintZ(&buf, "(slurp \"{s}\")", .{path}) catch return error.OutOfMemory;
        const raw = try self.eval(src);
        // janet's slurp gives a mutable buffer; convert once.
        const text = c.janet_to_string(raw);
        var pbuf: [1024]u8 = undefined;
        const zpath = std.fmt.bufPrintZ(&pbuf, "{s}", .{path}) catch return error.OutOfMemory;
        var out: c.Janet = undefined;
        if (c.janet_dostring(self.env, text, zpath.ptr, &out) != 0) {
            // captureEvalError logs AND keeps the message: the harness
            // draws the last reload failure on screen (hot-reload hint).
            captureEvalError(path, out);
            return error.EvalFailed;
        }
        return out;
    }

    pub fn evalBoolean(self: Engine, source: [:0]const u8) Error!bool {
        return c.janet_truthy(try self.eval(source)) != 0;
    }

    // Hosts extend the env with game cfuns in their setup hook; members
    // of a dotted name bind as one symbol (the game's own tree, no fbl.*).
    // func is a plain Zig fn marshaled via jz.cfun; engine internals bind
    // raw cfuns with janet_def directly.
    //
    // jz.cfun limits (see src/jz.zig):
    //   params:  []const u8 (any value as bytes), f64, i32, bool;
    //            compound data ([x y z], tables) needs j.Janet passthrough
    //   returns: void (nil), bool, i32, f64; structs/strings need j.Janet
    //   arity:   fixed to the param count (no optional/variadic/kwargs)
    //   errors:  no error returns — panic with janet_panic or return data;
    //            janet_panic longjmps past pending defers
    //   slices:  extracted bytes are janet-GC-owned; copy if kept past
    //            the call
    pub fn define(self: Engine, comptime name: [:0]const u8, comptime func: anytype, doc: [:0]const u8) void {
        j.janet_def(self.env, name, j.janet_wrap_cfunction(jz.cfun(name, func)), doc);
    }
};

pub const janet_version = c.JANET_VERSION;

test "hosts define game cfuns through the setup hook surface" {
    const engine = try Engine.boot(.{});
    defer engine.shutdown();
    engine.define("hello/double", double, "(hello/double n)\n\nDoubles a number.");
    const r = try engine.eval("(hello/double 21)");
    try std.testing.expectEqual(@as(c_int, 42), c.janet_unwrap_integer(r));
}

fn double(n: i32) i32 {
    return n * 2;
}

fn silent(v: []const u8) void {
    _ = v;
}

test "boot evaluates expressions" {
    const engine = try Engine.boot(.{});
    defer engine.shutdown();
    const result = try engine.eval("(+ 40 2)");
    try std.testing.expectEqual(@as(c_int, 42), c.janet_unwrap_integer(result));
}

test "input cfuns configure bindings and query actions" {
    const engine = try Engine.boot(.{});
    defer engine.shutdown();
    _ = try engine.eval(
        "(fbl.input/configure {:key->action {87 :forward 71 :toggle} :button->action {1 :fire} :axis-index->action {5 :fire}})",
    );

    const none = try engine.eval("(tuple (fbl.input/pressed? :forward) (fbl.input/just-pressed? :forward))");
    try std.testing.expectEqual(@as(c_int, 0), c.janet_truthy(c.janet_unwrap_tuple(none)[0]));
    try std.testing.expectEqual(@as(c_int, 0), c.janet_truthy(c.janet_unwrap_tuple(none)[1]));

    // The device feed is engine-internal (the renderer adapter); games
    // only see the action queries from the repl-side, plus configure
    // invalid-state errors below.
    engine.input.poll(.{ .keys = &.{87} });
    const on = try engine.eval("(tuple (fbl.input/pressed? :forward) (fbl.input/just-pressed? :forward))");
    try std.testing.expectEqual(@as(c_int, 1), c.janet_truthy(c.janet_unwrap_tuple(on)[0]));
    try std.testing.expectEqual(@as(c_int, 1), c.janet_truthy(c.janet_unwrap_tuple(on)[1]));
    engine.input.endFrame();
    const after = try engine.eval("(fbl.input/just-pressed? :forward)");
    try std.testing.expectEqual(@as(c_int, 0), c.janet_truthy(after));
}

test "render cfun returns the last published frame snapshot" {
    const engine = try Engine.boot(.{});
    defer engine.shutdown();

    const empty = try engine.eval("(length (fbl.render/stats))");
    try std.testing.expectEqual(@as(c_int, 4), c.janet_unwrap_integer(empty));

    engine.render.setMeshes(2);
    engine.render.beginFrame();
    engine.render.recordMesh(85152);
    // Pre-publication queries see the previous (empty) snapshot.
    const before = try engine.eval("((fbl.render/stats) :draw-calls)");
    try std.testing.expectEqual(@as(c_int, 0), c.janet_unwrap_integer(before));
    engine.render.endFrame(1239);

    const stats = try engine.eval("(fbl.render/stats)");
    try std.testing.expectEqual(@as(c_int, 1239), c.janet_unwrap_integer(c.janet_get(stats, c.janet_ckeywordv("fps"))));
    try std.testing.expectEqual(@as(c_int, 1), c.janet_unwrap_integer(c.janet_get(stats, c.janet_ckeywordv("draw-calls"))));
    try std.testing.expectEqual(@as(c_int, 85152), c.janet_unwrap_integer(c.janet_get(stats, c.janet_ckeywordv("triangles"))));
    try std.testing.expectEqual(@as(c_int, 2), c.janet_unwrap_integer(c.janet_get(stats, c.janet_ckeywordv("meshes"))));
}

test "input cfuns reject invalid configs and unknown actions" {
    const engine = try Engine.boot(.{});
    defer engine.shutdown();
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.input/configure {:button->action {1 :fire}})"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.input/configure {:key->action {87 :fire :a 87}})"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.input/configure {:key->action {87 1}})"));
    _ = try engine.eval("(fbl.input/configure {:key->action {87 :forward}})");
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.input/pressed? :missing)"));
    // Unknown module: the fbl module tree does not leak bare aliases.
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.config :bad :key->action)"));
}

test "script errors propagate without crashing the engine" {
    const engine = try Engine.boot(.{});
    defer engine.shutdown();
    try std.testing.expectError(error.EvalFailed, engine.eval("(error \"boom\")"));
    // Compile errors and stub calls fail as eval errors too...
    try std.testing.expectError(error.EvalFailed, engine.eval("(missing-fn)"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.scene/register! :stub)"));
    // ...and the engine stays alive and evaluates afterwards.
    const alive = try engine.eval("(+ 40 2)");
    try std.testing.expectEqual(@as(c_int, 42), c.janet_unwrap_integer(alive));
}

test "evalFile runs the hello-main script through the fbl bridge" {
    const engine = try Engine.boot(.{});
    defer engine.shutdown();
    // Game cfuns come from the host setup hook; mirror it so the script
    // under test sees the same env the real host provides.
    engine.define("hello/log", silent, "(hello/log v)\n\nTest no-op.");
    _ = try engine.evalFile("examples/hello-main/scripts/main.janet");
    // The configured action resolves through fbl.input; no device feed
    // ran, so the action just reads false.
    const quit = try engine.eval("(fbl.input/pressed? :quit)");
    try std.testing.expect(c.janet_truthy(quit) == 0);
    try std.testing.expectError(error.EvalFailed, engine.evalFile("scripts/missing.janet"));
}

test "physics-shapes port runs over fbl.phys" {
    const engine = try Engine.boot(.{});
    defer engine.shutdown();

    // Spawn is deferred to the :create callback on the first step.
    _ = try engine.evalFile("examples/physics-shapes/scripts/main.janet");
    var i: usize = 0;
    while (i < 60) : (i += 1) try engine.runFrame(1.0 / 60.0);
    const w = engine.phys.?.world;
    // floor + wall + 2 ramps + 91 pyramid boxes + 3 drops + player; balls none yet.
    try std.testing.expect(w.linkCount() > 6);
    try std.testing.expectEqual(@as(usize, 1), w.characterCount());
    // Whole input chain: hold W (key 87) -> :west -> script sets the
    // walk velocity; the engine's step moves the character at walk speed.
    var keys87 = [_]u32{87};
    engine.input.poll(.{ .keys = &keys87 });
    try engine.runFrame(1.0 / 60.0);
    const vel = try engine.eval("(fbl.phys/character-velocity 99)");
    const vt = c.janet_unwrap_tuple(vel);
    // Camera-relative W: the unbuilt test camera falls back to fwd -z,
    // so the walk velocity is -4 along z at walk speed 4.
    try std.testing.expectApproxEqAbs(@as(f64, -4), c.janet_unwrap_number(vt[2]), 0.01);

    // Space -> :jump: just-pressed on the ground launches the character
    // (vy 6.5 -> gravity-integrated after one step), airborne.
    var keys87s = [_]u32{ 87, 32 };
    engine.input.poll(.{ .keys = &keys87s });
    try engine.runFrame(1.0 / 60.0);
    try std.testing.expect(try engine.evalBoolean("(not (fbl.phys/character-on-ground? 99))"));
    const vy = try engine.eval("(get (fbl.phys/character-velocity 99) 1)");
    try std.testing.expectApproxEqAbs(@as(f64, 6.3), c.janet_unwrap_number(vy), 0.3);

    // Release the key: the character coasts down as friction settles it
    // (velocity no longer refreshed) but keeps walking for a while.
    engine.input.poll(.{ .keys = &.{} });
    try engine.runFrame(1.0 / 60.0);
    // The floor is entity 1 at its authored pose.
    const floor_pos = try engine.eval("(fbl.phys/body-pos 1)");
    const ft = c.janet_unwrap_tuple(floor_pos);
    try std.testing.expectApproxEqAbs(@as(f64, -1), c.janet_unwrap_number(ft[1]), 0.001);
    // A pyramid base box (id 7) rests on the floor at its authored height.
    const box_y = try engine.eval("(get (fbl.phys/body-pos 7) 1)");
    try std.testing.expectApproxEqAbs(@as(f64, 0.5), c.janet_unwrap_number(box_y), 0.3);
    // Script drew primitives for this frame (grid + ~190 items per frame).
    try std.testing.expect(engine.draw.items.items.len > 30);
    try std.testing.expect(engine.draw.items.items[0].kind == .grid);
}

test "nav-agents port runs over fbl.nav" {
    const engine = try Engine.boot(.{});
    defer engine.shutdown();

    _ = try engine.evalFile("examples/nav-agents/scripts/main.janet");
    var i: usize = 0;
    while (i < 10) : (i += 1) try engine.runFrame(1.0 / 60.0);
    try std.testing.expect(engine.nav.?.navmesh != null);
    try std.testing.expect(try engine.evalBoolean(
        "(> (length (fbl.nav/find-path [-6 0 -6] [6 0 -6])) 2)",
    ));
    try std.testing.expect(engine.draw.items.items.len > 10);
}

fn probeOn() bool {
    return true;
}

fn dbgOff() bool {
    // The port's log cfuns are host-side; the engine-suite eval keeps
    // them silent (the native gate runs the same script with them on).
    return false;
}

fn dbgSilent(v: []const u8) void {
    _ = v;
}

test "nav-physics port walks the probe lane and shoves the crate" {
    const engine = try Engine.boot(.{});
    defer engine.shutdown();
    // The port's scripted gate lane (FABULA_PROBE): agent 0 spawns at
    // (-3,0.9,0) with the fixed goal (-9,0.1,0) through a crate at
    // (-6,0.4,0).
    engine.define("navphysics/probe", probeOn, "(navphysics/probe)\n\nTrue when the scripted lane is requested.");
    engine.define("navphysics/debug", dbgOff, "(navphysics/debug)\n\nFalse in the engine suite.");
    engine.define("navphysics/log", dbgSilent, "(navphysics/log v)\n\nSilent in the engine suite.");
    _ = try engine.evalFile("examples/nav-physics/scripts/main.janet");
    var i: usize = 0;
    while (i < 10) : (i += 1) try engine.runFrame(1.0 / 60.0);

    // 5 agents + 6 crates + floor + 5 obstacles.
    try std.testing.expectEqual(@as(usize, 17), engine.ent.store.entries.items.len);
    // The camera mode is script-driven (set-mode! + per-frame update!).
    try std.testing.expect(engine.cam.script_driven);
    try std.testing.expect(engine.cam.mode == .orbit);
    // Script drew primitives: line! (path polylines) among them.
    var has_line = false;
    var drawn: usize = 0;
    for (engine.draw.items.items) |item| {
        drawn += 1;
        if (item.kind == .line) has_line = true;
    }
    try std.testing.expect(drawn > 15);
    try std.testing.expect(has_line);

    // The crate push: walk agent 0's lane (~2.8 s sim to shove past -7).
    i = 0;
    while (i < 240) : (i += 1) try engine.runFrame(1.0 / 60.0);
    const agent_x = try engine.eval("(get (fbl.ent/get-pos (get (get agents 0) :id)) 0)");
    try std.testing.expect(c.janet_unwrap_number(agent_x) < -8.0);
    const crate_x = try engine.eval("(get (fbl.phys/body-pos (get crate-ids 0)) 0)");
    try std.testing.expect(c.janet_unwrap_number(crate_x) < -7.0);
    // The orbit center damped toward the agents' centroid (camera follow).
    const cty = try engine.eval("(get (fbl.camera/target) 1)");
    try std.testing.expectEqual(@as(f64, 0), c.janet_unwrap_number(cty));
}

// --- gen-mesh! + bake! port gates ---

test "batch-view port bakes the 528-object level" {
    const engine = try Engine.boot(.{});
    defer engine.shutdown();
    engine.define("batchview/lights", zero, "(batchview/lights)\n\nEngine-suite stub: no moving point lights.");
    // Stub loader with read-only bounds: the script sizes the instance
    // grid from fbl.render/mesh-bounds; in this build there is no GPU.
    const s = engine.assets;
    const L = struct {
        fn load(_: *anyopaque, _: u32, _: [:0]const u8) bool {
            return true;
        }
        fn unload(_: *anyopaque, _: u32) void {}
        fn bounds(_: *anyopaque, _: u32) ?[2][3]f32 {
            return .{ .{ 0, 0, 0 }, .{ 1, 1, 1 } };
        }
    };
    s.setLoader(.{ .ctx = @ptrCast(s), .load = L.load, .unload = L.unload, .bounds = L.bounds });
    const B = struct {
        fn bake(_: *anyopaque, _: u32, _: []const render_assets.BakeEntry) bool {
            return true; // GPU bake skipped in this build; entries validated by the cfuns
        }
    };
    s.setBakeHooks(.{ .ctx = @ptrCast(s), .bake = B.bake });
    _ = try engine.evalFile("examples/batch-view/scripts/main.janet");
    var i: usize = 0;
    while (i < 5) : (i += 1) try engine.runFrame(1.0 / 60.0);

    // Fixture entry + the baked batch entry; one level entity.
    try std.testing.expectEqual(@as(usize, 2), engine.assets.entries.count());
    try std.testing.expectEqual(@as(usize, 1), engine.ent.store.entries.items.len);
    // The script built a 16-instance bake through the cfuns (engine-
    // side data; the host hook count in the api test covered entries).
    try std.testing.expect(engine.ent.meshes.count() == 1);
    // The HUD + grid draw items queued.
    try std.testing.expect(engine.draw.items.items.len >= 2);
}

test "shadowmap port spawns gen-mesh geometry" {
    const engine = try Engine.boot(.{});
    defer engine.shutdown();
    const st = engine.assets;
    const G = struct {
        fn gen(_: *anyopaque, _: u32, _: render_assets.GenSpec) bool {
            return true;
        }
    };
    st.setGenHooks(.{ .ctx = @ptrCast(st), .gen = G.gen });
    const A = struct {
        fn count(_: *anyopaque, _: u32) callconv(.c) c_int {
            return 0; // anim-count 0 while a frame call is the demo's host duty
        }
        fn frame(_: *anyopaque, _: u32, _: c_int, _: c_int) callconv(.c) void {}
    };
    st.setAnimHooks(.{ .ctx = @ptrCast(st), .count = A.count, .frame = A.frame });

    _ = try engine.evalFile("examples/shadowmap/scripts/main.janet");
    var i: usize = 0;
    while (i < 3) : (i += 1) try engine.runFrame(1.0 / 60.0);
    // Platform + cube gen handles + robot.glb: three mesh entities.
    try std.testing.expectEqual(@as(usize, 3), engine.ent.store.entries.items.len);
    try std.testing.expectEqual(@as(usize, 3), engine.ent.meshes.count());
}

test "shadow-boxes port spawns gen-mesh geometry" {
    const engine = try Engine.boot(.{});
    defer engine.shutdown();
    const st = engine.assets;
    const G = struct {
        fn gen(_: *anyopaque, _: u32, _: render_assets.GenSpec) bool {
            return true;
        }
    };
    st.setGenHooks(.{ .ctx = @ptrCast(st), .gen = G.gen });

    _ = try engine.evalFile("examples/shadow-boxes/scripts/main.janet");
    var i: usize = 0;
    while (i < 3) : (i += 1) try engine.runFrame(1.0 / 60.0);
    // Ground + 12 yaw boxes: 13 entities over two gen handles.
    try std.testing.expectEqual(@as(usize, 13), engine.ent.store.entries.items.len);
}

test "combat port runs the sensor/trigger proof lane" {
    const engine = try Engine.boot(.{});
    // The example's module root (combat/* imports resolve under it) —
    // the same insert the host harness applies from .scripts.
    const modpath = try engine.eval(
        "(array/insert module/paths 0 [\"examples/combat/scripts/:all:.janet\" :source nil])",
    );
    _ = modpath;
    defer engine.shutdown();
    // Stub GPU hooks, as the other port gates: gen + bake true, the
    // robot's animation present (the frame call is the host duty).
    const st = engine.assets;
    const G = struct {
        fn gen(_: *anyopaque, _: u32, _: render_assets.GenSpec) bool {
            return true;
        }
    };
    st.setGenHooks(.{ .ctx = @ptrCast(st), .gen = G.gen });
    const A = struct {
        fn count(_: *anyopaque, _: u32) callconv(.c) c_int {
            return 1;
        }
        fn frame(_: *anyopaque, _: u32, _: c_int, _: c_int) callconv(.c) void {}
    };
    st.setAnimHooks(.{ .ctx = @ptrCast(st), .count = A.count, .frame = A.frame });
    const B = struct {
        fn bake(_: *anyopaque, _: u32, _: []const render_assets.BakeEntry) bool {
            return true;
        }
    };
    st.setBakeHooks(.{ .ctx = @ptrCast(st), .bake = B.bake });

    _ = try engine.evalFile("examples/combat/scripts/main.janet");
    var i: usize = 0;
    while (i < 60) : (i += 1) try engine.runFrame(1.0 / 60.0);
    const w = engine.phys.?.world;
    // floor + 4 walls + 4 pillars + 2 crates + turret + wave 1
    try std.testing.expect(w.linkCount() >= 15);
    try std.testing.expectEqual(@as(usize, 1), w.characterCount());
    try std.testing.expect(engine.nav.?.navmesh != null);
    // Mesh-carrying entities: floor plane, baked pillar batch, robot
    // (bodies and characters live in the store without meshes).
    try std.testing.expectEqual(@as(usize, 3), engine.ent.meshes.count());

    // Wave 1 spawned around the player; overlap query counts links +
    // the player character.
    const wave1 = try engine.eval("(length (fbl.phys/overlap-sphere [0 1 0] 30))");
    try std.testing.expect(c.janet_unwrap_number(wave1) >= 10);

    // Melee lane: E (key 69) on the beat while the player walks a slow
    // octagon (the four direction key phases sweep the facing through
    // all eight headings). Wave-1 mobs chase via find-path, and the
    // pulses hit whatever sits in the robot's front cone until the
    // field is clear; impulses show as live velocities.
    const octagon = [8][]const u32{
        &.{65}, &.{ 65, 87 }, &.{87}, &.{ 87, 68 },
        &.{68}, &.{ 68, 83 }, &.{83}, &.{ 83, 65 },
    };
    var lane: usize = 0;
    while (lane < 440) : (lane += 1) {
        var held: [3]u32 = undefined;
        var n: usize = 0;
        // walk 12 frames to rotate the facing, then stand so the mobs
        // catch up while a pulse can meet them in the front cone
        if (lane % 55 < 12) {
            for (octagon[(lane / 55) % 8]) |k| {
                held[n] = k;
                n += 1;
            }
        }
        if (lane % 25 == 0) {
            held[n] = 69;
            n += 1;
        }
        engine.input.poll(.{ .keys = held[0..n] });
        try engine.runFrame(1.0 / 60.0);
    }

    // The player entity survived with its ent/data hp (any contact
    // ticks kept it in range; the knockback path runs on every kill).
    // Character id 15: floor mesh (13) + pillar bake (14) precede it,
    // the player robot-mesh entity follows (16).
    const hp = try engine.eval("(get (fbl.ent/data 15) :hp)");
    const hpv = c.janet_unwrap_number(hp);
    try std.testing.expect(hpv >= 0 and hpv <= 100);

    // The kill path ran: the HUD's kills text counted at least one.
    var kills: i64 = -1;
    for (engine.draw.items.items) |item| {
        if (item.kind == .text and std.mem.startsWith(u8, item.text, "kills: ")) {
            kills = std.fmt.parseInt(i64, item.text["kills: ".len..], 10) catch -1;
        }
    }
    try std.testing.expect(kills > 0);
    try std.testing.expect(engine.draw.items.items.len > 20);
}

fn zero() i32 {
    return 0;
}
// --- hot reload ---

// Test-only wall-clock breather (netrepl's pattern: two file states
// must differ in st_mtim); std.Thread.sleep is gone in this Zig.
const SleepTimespec = extern struct { sec: i64, nsec: i64 };
extern "c" fn nanosleep(req: *const SleepTimespec, rem: ?*SleepTimespec) c_int;
fn testSleep(ms: u64) void {
    _ = nanosleep(&.{ .sec = @intCast(ms / 1000), .nsec = @intCast((ms % 1000) * std.time.ns_per_ms) }, null);
}
const reload_sleep_ms = 40;

test "reload! drops the module cache and re-registers scenes" {
    const engine = try Engine.boot(.{ .repl = false, .scripts = "assets/test/reload/scripts" });
    defer engine.shutdown();
    // The host harness's module path insert, mirrored for the suite.
    _ = try engine.eval("(array/insert module/paths 0 [\"assets/test/reload/scripts/:all:.janet\" :source nil])");
    _ = try engine.eval("(spit \"assets/test/reload/scripts/dep.janet\" \"(defn value [] 1)\")");
    _ = try engine.evalFile("assets/test/reload/scripts/main.janet");
    var i: usize = 0;
    while (i < 2) : (i += 1) try engine.runFrame(1.0 / 60.0);
    // Scene :world is registered and drew its text through dep/value 1.
    try std.testing.expectEqual(@as(usize, 1), engine.scene.active.items.len);
    try std.testing.expect(engine.draw.items.items.len >= 1);
    try std.testing.expectEqual(true, try engine.evalBoolean("(= (dep/value) 1)"));

    // A def from a separate eval survives the reload (env survives).
    _ = try engine.eval("(def outside 7)");

    // Script edits the module and asks for the reload mid-frame.
    _ = try engine.eval(
        "(spit \"assets/test/reload/scripts/dep.janet\" \"(defn value [] 2)\")",
    );
    _ = try engine.eval("(fbl.game/reload!)");
    // Deferred: nothing moved until the next frame applies it.
    try std.testing.expectEqual(true, try engine.evalBoolean("(= (dep/value) 1)"));
    try engine.runFrame(1.0 / 60.0);

    // The module cache dropped: a fresh import re-evaluated file.
    try std.testing.expectEqual(true, try engine.evalBoolean("(= (dep/value) 2)"));
    // The scene rebound: :world re-registered + re-created, drawing
    // through the new module value.
    try std.testing.expectEqual(@as(usize, 1), engine.scene.active.items.len);
    try std.testing.expect(engine.draw.items.items.len >= 1);
    // The environment survived.
    try std.testing.expectEqual(@as(c_int, 7), c.janet_unwrap_integer(try engine.eval("outside")));
    // And the engine keeps running frames afterwards.
    try engine.runFrame(1.0 / 60.0);
    // Leave the fixture file at its committed content.
    _ = try engine.eval("(spit \"assets/test/reload/scripts/dep.janet\" \"(defn value [] 1)\")");
}

test "the mtime watch re-evaluates changed scripts" {
    const engine = try Engine.boot(.{ .repl = false, .scripts = "assets/test/reload/scripts" });
    defer engine.shutdown();
    const rld = engine.reload.?;
    rld.poll_every = 1;
    _ = try engine.eval("(array/insert module/paths 0 [\"assets/test/reload/scripts/:all:.janet\" :source nil])");
    _ = try engine.eval("(spit \"assets/test/reload/scripts/dep.janet\" \"(defn value [] 1)\")");
    _ = try engine.evalFile("assets/test/reload/scripts/main.janet");
    // First poll builds the watch list (main + the dep module).
    try engine.runFrame(1.0 / 60.0);
    try std.testing.expect(rld.watch_built);
    try std.testing.expect(rld.watched.items.len == 2);

    // File change on disk, no reload! call: the watcher schedules it.
    testSleep(reload_sleep_ms);
    _ = try engine.eval("(spit \"assets/test/reload/scripts/dep.janet\" \"(defn value [] 3)\")");
    try engine.runFrame(1.0 / 60.0);
    try std.testing.expectEqual(true, try engine.evalBoolean("(= (dep/value) 3)"));

    // A second frame with no further change does not reload again
    // (module values and scene registration stay stable).
    try engine.runFrame(1.0 / 60.0);
    try std.testing.expectEqual(true, try engine.evalBoolean("(= (dep/value) 3)"));
    // Leave the fixture file at its committed content.
    _ = try engine.eval("(spit \"assets/test/reload/scripts/dep.janet\" \"(defn value [] 1)\")");
}

test "reload! without a scripts root fails as an eval error" {
    const engine = try Engine.boot(.{});
    defer engine.shutdown();
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.game/reload!)"));
}

test "the reload failure message is sticky and heals" {
    const engine = try Engine.boot(.{ .repl = false, .scripts = "assets/test/reload/scripts" });
    defer engine.shutdown();
    _ = try engine.eval("(array/insert module/paths 0 [\"assets/test/reload/scripts/:all:.janet\" :source nil])");
    // Keep the committed main content for the heal step.
    _ = try engine.eval("(def orig-main (slurp \"assets/test/reload/scripts/main.janet\"))");
    _ = try engine.evalFile("assets/test/reload/scripts/main.janet");
    const rld = engine.reload.?;
    rld.poll_every = 1;
    try engine.runFrame(1.0 / 60.0); // watch list built, everything healthy
    try std.testing.expect(rld.failMsg() == null);

    // A broken save applies on the next frame and fails that frame.
    _ = try engine.eval(
        "(spit \"assets/test/reload/scripts/main.janet\" (string orig-main \"\\n(error \\\"reload-hint-probe\\\")\"))",
    );
    try std.testing.expectError(error.EvalFailed, engine.runFrame(1.0 / 60.0));
    const msg = rld.failMsg().?;
    try std.testing.expect(std.mem.indexOf(u8, msg, "reload-hint-probe") != null);
    // Sticky: later healthy frames keep showing it (a blank scene runs
    // no failing callbacks, so a per-frame hint would vanish).
    try engine.runFrame(1.0 / 60.0);
    try std.testing.expect(rld.failMsg() != null);

    // Fixing the file reloads cleanly and clears the message.
    _ = try engine.eval("(spit \"assets/test/reload/scripts/main.janet\" orig-main)");
    try engine.runFrame(1.0 / 60.0);
    try std.testing.expect(rld.failMsg() == null);
}
