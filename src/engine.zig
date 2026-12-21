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
pub const keys_api = @import("keys_api.zig");
pub const audio = @import("audio.zig");
pub const audio_api = @import("audio_api.zig");
pub const storage = @import("storage.zig");
pub const storage_api = @import("storage_api.zig");
pub const render_stats = @import("render_stats.zig");
pub const render_stats_api = @import("render_stats_api.zig");
pub const render_settings = @import("render_settings.zig");
pub const render_settings_api = @import("render_settings_api.zig");
pub const scene_graph = @import("scene_graph.zig");
pub const scene_api = @import("scene_api.zig");
pub const render_assets = @import("render_assets.zig");
pub const gltf_nodes = @import("gltf_nodes.zig");
pub const render_assets_api = @import("render_assets_api.zig");
pub const ent_api = @import("ent_api.zig");
pub const animation = @import("animation.zig");
pub const phys_api = @import("phys_api.zig");
pub const nav_api = @import("nav_api.zig");
pub const draw = @import("draw.zig");
pub const draw_api = @import("draw_api.zig");
pub const ui = @import("ui.zig");
pub const ui_api = @import("ui_api.zig");
pub const texture_api = @import("texture_api.zig");
pub const preload = @import("preload.zig");
pub const preload_api = @import("preload_api.zig");
pub const game_api = @import("game_api.zig");
pub const camera_api = @import("camera_api.zig");
pub const light_api = @import("light_api.zig");
pub const lighting = @import("lighting.zig");
pub const effects = @import("effects.zig");
pub const effects_api = @import("effects_api.zig");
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

pub const Error = error{ JanetInitFailed, EvalFailed, OutOfMemory, PhysicsInitFailed, StartupInvalid };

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

const PreloadSources = struct {
    assets: *render_assets.State,
    ui: *ui.State,
    effects: *effects.State,
    audio: *audio.State,
};

fn preloadLoadError(err: anyerror) preload.LoadError {
    return if (err == error.OutOfMemory) error.OutOfMemory else error.LoadFailed;
}

fn preloadLoad(ctx: *anyopaque, job: *const preload.Job) preload.LoadError!u32 {
    const src: *PreloadSources = @ptrCast(@alignCast(ctx));
    return switch (job.kind) {
        .gltf => blk: {
            const handle = src.assets.load(job.path) catch |err| return preloadLoadError(err);
            src.assets.retain(handle);
            break :blk handle;
        },
        .image => src.ui.loadImage(job.path) catch |err| return preloadLoadError(err),
        .texture => src.ui.loadTexture(job.path) catch |err| return preloadLoadError(err),
        .font => src.ui.loadFont(job.path, job.size) catch |err| return preloadLoadError(err),
        .shader => blk: {
            var vs: []const u8 = job.path;
            var fs: []const u8 = job.aux_path;
            if (comptime @import("builtin").cpu.arch.isWasm()) {
                if (job.path_es2.len > 0) vs = job.path_es2;
                if (job.aux_es2.len > 0) fs = job.aux_es2;
            }
            break :blk src.effects.loadShader(vs, fs) catch |err| return preloadLoadError(err);
        },
        .sound => src.audio.loadSound(job.path) catch |err| return preloadLoadError(err),
        .music => src.audio.loadMusic(job.path) catch |err| return preloadLoadError(err),
    };
}

fn preloadUnload(ctx: *anyopaque, kind: preload.Kind, handle: u32) void {
    const src: *PreloadSources = @ptrCast(@alignCast(ctx));
    switch (kind) {
        .gltf => src.assets.release(handle),
        .image => src.ui.unloadImage(handle) catch {},
        .texture => src.ui.unloadTexture(handle) catch {},
        .font => src.ui.unloadFont(handle) catch {},
        .shader => {
            _ = src.effects.unloadShader(handle);
        },
        .sound, .music => src.audio.unload(handle) catch {},
    }
}

pub const Engine = struct {
    env: [*c]c.JanetTable,
    // Owned by the engine; cfuns reach them through *_api.
    input: *input.State,
    render: *render_stats.State,
    settings: *render_settings.State,
    scene: *scene_api.State,
    audio: *audio.State,
    storage: *storage.State,
    draw: *draw.Queue,
    ui: *ui.State,
    game: *game_api.State,
    cam: *camera_api.State,
    ent: *ent_api.State,
    assets: *render_assets.State,
    lights: *light_api.State,
    effects: *effects.State,
    preload: *preload.State,
    preload_ctx: *PreloadSources,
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
        const startup = systems.resolve(fbl.allocator, &systems.default_defs) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return error.StartupInvalid,
        };
        fbl.allocator.free(startup);
        if (c.janet_init() != 0) return error.JanetInitFailed;
        errdefer c.janet_deinit();
        const env = c.janet_core_env(null) orelse return error.JanetInitFailed;
        const st = try fbl.allocator.create(input.State);
        st.* = input.State.init(fbl.allocator);
        errdefer {
            input_api.clearRegistered(st);
            st.deinit();
            fbl.allocator.destroy(st);
        }
        const rs = try fbl.allocator.create(render_stats.State);
        rs.* = .{};
        errdefer {
            render_stats_api.clearRegistered(rs);
            fbl.allocator.destroy(rs);
        }
        const rst = try fbl.allocator.create(render_settings.State);
        rst.* = .{};
        errdefer {
            render_settings_api.clearRegistered(rst);
            fbl.allocator.destroy(rst);
        }
        const sc = try fbl.allocator.create(scene_api.State);
        sc.* = scene_api.State.init(fbl.allocator);
        errdefer {
            scene_api.clearRegistered(sc);
            sc.deinit();
            fbl.allocator.destroy(sc);
        }
        const au = try fbl.allocator.create(audio.State);
        au.* = audio.State.init(fbl.allocator);
        errdefer {
            audio_api.clearRegistered(au);
            au.deinit();
            fbl.allocator.destroy(au);
        }
        const ss = try fbl.allocator.create(storage.State);
        ss.* = storage.State.init(fbl.allocator) catch return error.OutOfMemory;
        errdefer {
            storage_api.clearRegistered(ss);
            ss.deinit();
            fbl.allocator.destroy(ss);
        }
        const dq = try fbl.allocator.create(draw.Queue);
        dq.* = draw.Queue.init(fbl.allocator);
        errdefer {
            draw_api.clearRegistered(dq);
            dq.deinit();
            fbl.allocator.destroy(dq);
        }
        const uis = try fbl.allocator.create(ui.State);
        uis.* = ui.State.init(fbl.allocator);
        errdefer {
            ui_api.clearRegistered(uis);
            uis.deinit();
            fbl.allocator.destroy(uis);
        }
        const gm = try fbl.allocator.create(game_api.State);
        gm.* = game_api.State.init(fbl.allocator);
        errdefer {
            game_api.clearRegistered(gm);
            gm.deinit();
            fbl.allocator.destroy(gm);
        }
        const ra = try fbl.allocator.create(render_assets.State);
        ra.* = render_assets.State.init(fbl.allocator);
        errdefer {
            render_assets_api.clearRegistered(ra);
            ra.deinit();
            fbl.allocator.destroy(ra);
        }
        const fx = try fbl.allocator.create(effects.State);
        fx.* = effects.State.init(fbl.allocator);
        errdefer {
            effects_api.clearRegistered(fx);
            fx.deinit();
            fbl.allocator.destroy(fx);
        }
        const pre = try fbl.allocator.create(preload.State);
        pre.* = preload.State.init(fbl.allocator);
        errdefer {
            preload_api.clearRegistered(pre);
            pre.deinit();
            fbl.allocator.destroy(pre);
        }
        const pre_ctx = try fbl.allocator.create(PreloadSources);
        pre_ctx.* = .{ .assets = ra, .ui = uis, .effects = fx, .audio = au };
        errdefer fbl.allocator.destroy(pre_ctx);
        pre.setLoader(.{ .ctx = pre_ctx, .load = preloadLoad, .unload = preloadUnload });
        const en = try fbl.allocator.create(ent_api.State);
        en.* = ent_api.State.init(fbl.allocator, ra, fx, uis);
        errdefer {
            ent_api.clearRegistered(en);
            en.deinit();
            fbl.allocator.destroy(en);
        }
        const cm = try fbl.allocator.create(camera_api.State);
        cm.* = .{ .ent = en };
        errdefer {
            camera_api.clearRegistered(cm);
            cm.deinit();
            fbl.allocator.destroy(cm);
        }
        // The fbl.<ns> stubs must be importable before the api modules
        // bind the real cfuns into them.
        try fbl.importAll(env, opts.fbl_lib);
        try keys_api.register(env);
        try input_api.register(env, st);
        try render_stats_api.register(env, rs);
        try render_settings_api.register(env, rst, uis);
        try scene_api.register(env, sc);
        try audio_api.register(env, au);
        try storage_api.register(env, ss);
        try draw_api.register(env, dq, uis);
        try game_api.register(env, gm);
        try ent_api.register(env, en);
        try camera_api.register(env, cm);
        const lg = try fbl.allocator.create(light_api.State);
        lg.* = .{ .allocator = fbl.allocator };
        errdefer {
            light_api.clearRegistered(lg);
            lg.deinit();
            fbl.allocator.destroy(lg);
        }
        try light_api.register(env, lg);

        var out_phys: ?*phys_api.State = null;
        errdefer if (comptime features.phys) {
            if (out_phys) |ph| {
                phys_api.clearRegistered(ph);
                ph.deinit();
                fbl.allocator.destroy(ph);
            }
        };
        if (comptime features.phys) {
            const ph = try fbl.allocator.create(phys_api.State);
            ph.* = phys_api.State.init(fbl.allocator, en) catch |err| {
                fbl.allocator.destroy(ph);
                return err;
            };
            out_phys = ph;
            try phys_api.register(env, ph);
        }

        var out_nav: ?*nav_api.State = null;
        errdefer if (comptime features.nav) {
            if (out_nav) |nv| {
                nav_api.clearRegistered(nv);
                nv.deinit();
                fbl.allocator.destroy(nv);
            }
        };
        if (comptime features.nav) {
            const nv = try fbl.allocator.create(nav_api.State);
            nv.* = nav_api.State.init(fbl.allocator, ra);
            nv.seedRng();
            out_nav = nv;
            try nav_api.register(env, nv);
        }
        try render_assets_api.register(env, ra);
        try effects_api.register(env, fx, uis);
        try ui_api.register(env, uis);
        try texture_api.register(env, uis);
        try preload_api.register(env, pre);
        var out_reload: ?*reload.State = null;
        errdefer if (out_reload) |rld| {
            reload.clearRegistered(rld);
            rld.deinit();
            fbl.allocator.destroy(rld);
        };
        if (opts.scripts) |root| {
            try fbl.addModulePath(env, root);
            const rld = try fbl.allocator.create(reload.State);
            errdefer fbl.allocator.destroy(rld);
            var default_main_buf: [1024]u8 = undefined;
            const main_path = opts.main orelse std.fmt.bufPrint(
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
                    const msg = std.mem.printSentinel(&rbuf, "fabula: netrepl unavailable: {} (port {d})\n", .{ err, opts.repl_port }, 0) catch
                        "fabula: netrepl unavailable\n";
                    fbl.logLine(msg);
                }
            }
        }
        const out = Engine{ .env = env, .input = st, .render = rs, .settings = rst, .scene = sc, .audio = au, .storage = ss, .draw = dq, .ui = uis, .game = gm, .cam = cm, .ent = en, .assets = ra, .lights = lg, .effects = fx, .preload = pre, .preload_ctx = pre_ctx, .phys = out_phys, .nav = out_nav, .repl = out_repl, .reload = out_reload };
        return out;
    }

    pub fn shutdown(self: Engine) void {
        preload_api.clearRegistered(self.preload);
        self.preload.clear();
        self.preload.deinit();
        fbl.allocator.destroy(self.preload);
        fbl.allocator.destroy(self.preload_ctx);
        input_api.clearRegistered(self.input);
        self.input.deinit();
        fbl.allocator.destroy(self.input);
        render_stats_api.clearRegistered(self.render);
        fbl.allocator.destroy(self.render);
        render_settings_api.clearRegistered(self.settings);
        fbl.allocator.destroy(self.settings);
        scene_api.clearRegistered(self.scene);
        self.scene.deinit();
        fbl.allocator.destroy(self.scene);
        audio_api.clearRegistered(self.audio);
        self.audio.deinit();
        fbl.allocator.destroy(self.audio);
        storage_api.clearRegistered(self.storage);
        self.storage.deinit();
        fbl.allocator.destroy(self.storage);
        draw_api.clearRegistered(self.draw);
        self.draw.deinit();
        fbl.allocator.destroy(self.draw);
        ui_api.clearRegistered(self.ui);
        texture_api.clearRegistered(self.ui);
        self.ui.deinit();
        fbl.allocator.destroy(self.ui);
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
        effects_api.clearRegistered(self.effects);
        self.effects.deinit();
        fbl.allocator.destroy(self.effects);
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
        if (self.reload) |rld| {
            last_error_len = 0;
            try rld.tick(self);
        }
        _ = self.preload.step();
        self.audio.setListener(.{ .pos = self.cam.pos, .target = self.cam.target, .up = self.cam.up });
        const dt = self.game.scaleDelta(dt_raw);
        const game_result = self.game.tick(self.game.frame, dt);
        const scene_result = self.scene.step(self.game.frame, dt);
        if (comptime features.phys) {
            if (self.phys) |p| p.stepFrame(dt);
        }
        self.ent.stepAnimations(dt);
        self.audio.tick();
        try game_result;
        try scene_result;
    }

    pub fn shouldQuit(self: Engine) bool {
        return self.game.shouldQuit();
    }

    pub fn scaleDelta(self: Engine, raw: f64) f64 {
        return self.game.scaleDeltaRaw(raw);
    }

    pub fn lastDelta(self: Engine) f64 {
        return self.game.last_delta;
    }

    pub fn eval(self: Engine, source: [:0]const u8) Error!c.Janet {
        var out: c.Janet = undefined;
        if (c.janet_dostring(self.env, source.ptr, "eval", &out) != 0) {
            captureEvalError(source, out);
            return error.EvalFailed;
        }
        return out;
    }

    pub fn evalFile(self: Engine, path: []const u8) Error!c.Janet {
        const text = fbl.readFile(fbl.allocator, path) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.FileOpenFailed => {
                captureEvalError(path, c.janet_cstringv("could not read script file"));
                return error.EvalFailed;
            },
        };
        defer fbl.allocator.free(text);
        const len = std.math.cast(i32, text.len) orelse return error.OutOfMemory;
        var pbuf: [1024]u8 = undefined;
        const zpath = std.mem.printSentinel(&pbuf, "{s}", .{path}, 0) catch return error.OutOfMemory;
        var out: c.Janet = undefined;
        if (c.janet_dobytes(self.env, text.ptr, len, zpath.ptr, &out) != 0) {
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
        "(fbl.input/configure! {:key->action {87 :forward 71 :toggle} :button->action {1 :fire} :axis-index->action {5 :fire}})",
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

    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.input/configure! {:key->action {71 :new} :button->action {257 :fire}})"));
    try std.testing.expect(engine.input.lookup("new") == null);
    engine.input.poll(.{ .keys = &.{87} });
    try std.testing.expect(try engine.evalBoolean("(fbl.input/pressed? :forward)"));

    engine.input.endFrame();
    const after = try engine.eval("(fbl.input/just-pressed? :forward)");
    try std.testing.expectEqual(@as(c_int, 0), c.janet_truthy(after));
    _ = try engine.eval("(fbl.input/configure @{:key->action @{71 :forward}})");
    engine.input.poll(.{ .keys = &.{87} });
    try std.testing.expect(!try engine.evalBoolean("(fbl.input/pressed? :forward)"));
    engine.input.poll(.{ .keys = &.{71} });
    try std.testing.expect(try engine.evalBoolean("(fbl.input/just-pressed? :forward)"));

    _ = try engine.eval("(fbl.input/configure! {:button->action {0 :fire}})");
    engine.input.poll(.{ .keys = &.{}, .buttons = &.{0} });
    try std.testing.expect(try engine.evalBoolean("(fbl.input/just-pressed? :fire)"));
}

const HookCtx = struct { resolution: [2]u32 = .{ 0, 0 }, fps_cap: i32 = -1 };
var hook_ctx: HookCtx = .{};

fn hookSetResolution(ctx: *anyopaque, w: u32, h: u32) ?[2]u32 {
    const r: *HookCtx = @ptrCast(@alignCast(ctx));
    r.resolution = .{ w, h };
    return .{ w, h };
}

fn hookSetFpsCap(ctx: *anyopaque, fps: i32) void {
    const r: *HookCtx = @ptrCast(@alignCast(ctx));
    r.fps_cap = fps;
}

test "render settings cfuns read back through settings" {
    const engine = try Engine.boot(.{});
    defer engine.shutdown();

    const cap = try engine.eval("((fbl.render/settings) :fps-cap)");
    try std.testing.expectEqual(@as(c_int, 60), c.janet_unwrap_integer(cap));

    engine.settings.setViewport(1280, 720);
    const res = try engine.eval("((fbl.render/settings) :resolution)");
    try std.testing.expectEqual(@as(c_int, 1280), c.janet_unwrap_integer(c.janet_unwrap_tuple(res)[0]));
    try std.testing.expectEqual(@as(c_int, 720), c.janet_unwrap_integer(c.janet_unwrap_tuple(res)[1]));

    engine.settings.hooks = .{
        .ctx = @ptrCast(&hook_ctx),
        .setResolution = hookSetResolution,
        .setFpsCap = hookSetFpsCap,
    };
    _ = try engine.eval("(fbl.render/set-resolution! [320 180])");
    try std.testing.expectEqual([2]u32{ 320, 180 }, hook_ctx.resolution);
    const locked = try engine.eval("((fbl.render/settings) :resolution)");
    try std.testing.expectEqual(@as(c_int, 320), c.janet_unwrap_integer(c.janet_unwrap_tuple(locked)[0]));

    _ = try engine.eval("(fbl.render/set-fps-cap! 30)");
    try std.testing.expectEqual(@as(i32, 30), hook_ctx.fps_cap);
    try std.testing.expectEqual(@as(i32, 30), engine.settings.snapshot().fps_cap);
    const cap_after = try engine.eval("((fbl.render/settings) :fps-cap)");
    try std.testing.expectEqual(@as(c_int, 30), c.janet_unwrap_integer(cap_after));

    // Validation panics eval-fail.
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/set-resolution! [0 100])"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/set-resolution! [100])"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/set-resolution! :big)"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/set-fps-cap! -5)"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/set-fps-cap! 2000)"));
    try std.testing.expectError(error.EvalFailed, engine.eval("((fn [x] (fbl.render/set-fps-cap! (/ x x))) 0)"));
    try std.testing.expectEqual(@as(i32, 30), hook_ctx.fps_cap);
    try std.testing.expectEqual(@as(i32, 30), engine.settings.snapshot().fps_cap);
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
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.input/configure! {:button->action {257 :fire}})"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.input/configure! {:key->action {87 :fire :a 87}})"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.input/configure! {:key->action {87 1}})"));
    _ = try engine.eval("(fbl.input/configure! {:key->action {87 :forward}})");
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

test "physics-hooks example exercises contacts, layers, joints and queries" {
    const engine = try Engine.boot(.{ .repl = false });
    defer engine.shutdown();
    _ = try engine.evalFile("examples/physics-hooks/scripts/main.janet");
    var i: usize = 0;
    while (i < 90) : (i += 1) try engine.runFrame(1.0 / 60.0);
    try std.testing.expect(engine.phys.?.world.linkCount() >= 10);
    try std.testing.expectEqual(@as(usize, 2), engine.phys.?.world.jointCount());
    try std.testing.expect(engine.draw.items.items.len > 40);
    const enters = try engine.eval("(get state :enters)");
    try std.testing.expect(c.janet_unwrap_number(enters) >= 1);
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

test "Feles swaps queued maps in one scene and releases the old world" {
    const engine = try Engine.boot(.{ .repl = false, .scripts = "examples/feles-level/scripts" });
    defer engine.shutdown();
    const Hooks = struct {
        fn load(_: *anyopaque, _: u32, _: [:0]const u8) bool {
            return true;
        }
        fn unload(_: *anyopaque, _: u32) void {}
        fn gen(_: *anyopaque, _: u32, _: render_assets.GenSpec) bool {
            return true;
        }
        fn bake(_: *anyopaque, _: u32, _: []const render_assets.BakeEntry) bool {
            return true;
        }
        fn geometry(_: *anyopaque, _: u32, _: ?render_assets.PrimitiveRange, allocator: std.mem.Allocator, out: *render_assets.Geometry) render_assets.GeometryError!void {
            const base: u32 = @intCast(out.verts.items.len / 3);
            try out.verts.appendSlice(allocator, &.{ -5, 0, 5, 5, 0, 5, 5, 0, -5, -5, 0, -5 });
            try out.tris.appendSlice(allocator, &.{ base, base + 1, base + 2, base, base + 2, base + 3 });
        }
    };
    const assets = engine.assets;
    assets.setLoader(.{ .ctx = assets, .load = Hooks.load, .unload = Hooks.unload, .geometry = Hooks.geometry });
    assets.setGenHooks(.{ .ctx = assets, .gen = Hooks.gen });
    assets.setBakeHooks(.{ .ctx = assets, .bake = Hooks.bake });
    _ = try engine.evalFile("examples/feles-level/scripts/main.janet");
    const dt = 1.0 / 60.0;
    try engine.runFrame(dt);
    try std.testing.expect(try engine.evalBoolean("(and (nil? current) (= :pending (fbl.assets/status :level-1)))"));
    try engine.runFrame(dt);
    try std.testing.expect(try engine.evalBoolean("(and (= current :level-1) (nil? pending))"));
    const first_entities = engine.ent.store.count();
    const first_lights = engine.lights.entries.items.len;
    const first_bodies = engine.phys.?.world.links.items.len;

    _ = try engine.eval(
        \\(def exit-pos (fn [] ((first (level-state :areas)) :pos)))
        \\(def exit! (fn [] (put level-state :collected 1) (update-markers! level-state (exit-pos))))
        \\(update-markers! level-state [0 2 50])
    );
    try engine.runFrame(dt);
    try std.testing.expect(try engine.evalBoolean("(and (= current :level-1) (fbl.assets/ready? :level-2))"));
    try std.testing.expectEqual(first_entities, engine.ent.store.count());
    _ = try engine.eval("(exit!)");
    try engine.runFrame(dt);
    try std.testing.expect(try engine.evalBoolean("(and (= current :level-2) (nil? (fbl.assets/status :level-1)) (zero? (level-state :collected)))"));
    try std.testing.expectEqual(3, engine.phys.?.world.characters.items.len);
    try std.testing.expectEqual(6, engine.lights.entries.items.len);

    _ = try engine.eval("(fbl.assets/request! :level-1 {:kind :gltf :path \"missing.glb\"}) (exit!)");
    try engine.runFrame(dt);
    try std.testing.expect(try engine.evalBoolean("(and (= current :level-2) (= :failed (fbl.assets/status :level-1)))"));
    engine.input.poll(.{ .keys = &.{82} });
    try engine.runFrame(dt);
    engine.input.endFrame();
    try engine.runFrame(dt);
    try std.testing.expect(try engine.evalBoolean("(and (= current :level-1) (nil? pending))"));
    try std.testing.expectEqual(first_entities, engine.ent.store.count());
    try std.testing.expectEqual(first_lights, engine.lights.entries.items.len);
    try std.testing.expectEqual(first_bodies, engine.phys.?.world.links.items.len);
    try std.testing.expectEqual(1, engine.preload.progress().total);

    _ = try engine.eval("(fbl.scene/pop!)");
    try engine.runFrame(dt);
    try std.testing.expectEqual(0, engine.ent.store.count());
    try std.testing.expectEqual(0, engine.lights.entries.items.len);
    try std.testing.expectEqual(0, engine.phys.?.world.links.items.len);
    try std.testing.expectEqual(0, engine.phys.?.world.characters.items.len);
    try std.testing.expect(engine.nav.?.navmesh == null);
    try std.testing.expectEqual(0, engine.preload.progress().total);
    try std.testing.expectEqual(0, assets.entries.count());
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
        fn frame(_: *anyopaque, _: u32, _: c_int, _: f64) callconv(.c) void {}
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

test "reload uses the configured main and treats script paths as data" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDir(std.testing.io, "game \"scripts\"/", .default_dir);
    var root_buf: [128]u8 = undefined;
    const root = try std.fmt.bufPrint(&root_buf, ".zig-cache/tmp/{s}/game \"scripts\"/", .{tmp.sub_path});
    var main_buf: [128]u8 = undefined;
    const main = try std.fmt.bufPrint(&main_buf, "{s}custom \"main\".janet", .{root});
    const custom_main = "game \"scripts\"/custom \"main\".janet";
    const dep = "game \"scripts\"/dep.janet";
    const main_source = "(import dep)\n(def value (dep/value))";
    try tmp.dir.writeFile(std.testing.io, .{
        .sub_path = custom_main,
        .data = main_source ++ "\n(fbl.game/set-update! (fn [_] (error \"replace this hook\")))",
    });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = dep, .data = "(defn value [] 1)" });

    const engine = try Engine.boot(.{ .repl = false, .scripts = root, .main = main });
    defer engine.shutdown();
    _ = try engine.evalFile(main);
    try std.testing.expect(try engine.evalBoolean("(= value 1)"));

    _ = try engine.eval("(fbl.scene/register! {:safe {}}) (fbl.scene/switch! :safe)");
    try std.testing.expectError(error.EvalFailed, engine.runFrame(0));
    try std.testing.expectEqual(@as(usize, 1), engine.scene.active.items.len);
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = custom_main, .data = main_source });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = dep, .data = "(defn value [] 2)" });
    _ = try engine.eval("(fbl.game/reload!)");
    try engine.runFrame(0);
    try std.testing.expect(try engine.evalBoolean("(= value 2)"));
}

test "reload! without a scripts root fails as an eval error" {
    const engine = try Engine.boot(.{});
    defer engine.shutdown();
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.game/reload!)"));
}

test "the reload failure message is sticky and heals" {
    const engine = try Engine.boot(.{ .repl = false, .scripts = "assets/test/reload/scripts" });
    defer engine.shutdown();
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

test "ui-demo script uses fonts, layout, sprites, 2D shapes, world-to-screen, and char input" {
    var stub = ui.TestHooks{};
    const engine = try Engine.boot(.{});
    defer engine.shutdown();
    engine.ui.setHooks(stub.hooks());
    const st = engine.assets;
    const G = struct {
        fn gen(_: *anyopaque, _: u32, _: render_assets.GenSpec) bool {
            return true;
        }
    };
    st.setGenHooks(.{ .ctx = @ptrCast(st), .gen = G.gen });

    _ = try engine.evalFile("examples/ui-demo/scripts/main.janet");
    try engine.runFrame(1.0 / 60.0);
    engine.cam.tick(0.016);
    engine.input.poll(.{ .keys = &.{}, .chars = &.{ 'H', 'i' } });
    try engine.runFrame(1.0 / 60.0);

    var saw_texture = false;
    var saw_spline = false;
    var saw_polygon = false;
    var saw_circle = false;
    var saw_marker_text = false;
    var saw_typed = false;
    for (engine.draw.items.items) |item| {
        switch (item.kind) {
            .texture => saw_texture = true,
            .spline => saw_spline = true,
            .polygon => saw_polygon = true,
            .circle => saw_circle = true,
            .text_ex => {
                if (std.mem.eql(u8, item.text, "crate")) saw_marker_text = true;
                if (std.mem.indexOf(u8, item.text, "Name: Hi_") != null) saw_typed = true;
            },
            else => {},
        }
    }
    try std.testing.expect(saw_texture);
    try std.testing.expect(saw_spline);
    try std.testing.expect(saw_polygon);
    try std.testing.expect(saw_circle);
    try std.testing.expect(saw_marker_text);
    try std.testing.expect(saw_typed);
    try std.testing.expectEqual(@as(usize, 1), engine.ui.fonts.count());
    try std.testing.expectEqual(@as(usize, 1), engine.ui.textures.count());

    // Backspace action and Enter submit update the displayed text.
    engine.input.poll(.{ .keys = &.{259} });
    try engine.runFrame(1.0 / 60.0);
    engine.input.poll(.{ .keys = &.{} });
    try engine.runFrame(1.0 / 60.0);
    var saw_after_backspace = false;
    for (engine.draw.items.items) |item| {
        if (item.kind == .text_ex and std.mem.indexOf(u8, item.text, "Name: H_") != null)
            saw_after_backspace = true;
    }
    try std.testing.expect(saw_after_backspace);

    _ = try engine.eval("(fbl.scene/pop!)");
    try engine.runFrame(1.0 / 60.0);
    try std.testing.expectEqual(@as(usize, 0), engine.ui.fonts.count());
    try std.testing.expectEqual(@as(usize, 0), engine.ui.textures.count());
    try std.testing.expectEqual(@as(usize, 0), engine.ent.store.entries.items.len);
}

test "ui-demo scales its layout with the viewport" {
    var stub = ui.TestHooks{};
    const engine = try Engine.boot(.{});
    defer engine.shutdown();
    engine.ui.setHooks(stub.hooks());
    const st = engine.assets;
    const G = struct {
        fn gen(_: *anyopaque, _: u32, _: render_assets.GenSpec) bool {
            return true;
        }
    };
    st.setGenHooks(.{ .ctx = @ptrCast(st), .gen = G.gen });
    engine.settings.setViewport(2200, 1440);

    _ = try engine.evalFile("examples/ui-demo/scripts/main.janet");
    try engine.runFrame(1.0 / 60.0);
    engine.cam.tick(0.016);
    try engine.runFrame(1.0 / 60.0);

    var saw_title = false;
    for (engine.draw.items.items) |item| {
        if (item.kind == .text_ex and std.mem.eql(u8, item.text, "Fabula UI Demo")) {
            saw_title = true;
            try std.testing.expectApproxEqAbs(@as(f32, 60), item.pos[0], 0.01);
            try std.testing.expectApproxEqAbs(@as(f32, 52), item.pos[1], 0.01);
            try std.testing.expectApproxEqAbs(@as(f32, 60), item.params[0], 0.01);
        }
    }
    try std.testing.expect(saw_title);
}

test "robot-arena HUD and settings use the UI font and runtime UI scale" {
    var stub = ui.TestHooks{};
    const engine = try Engine.boot(.{ .repl = false, .scripts = "examples/robot-arena/scripts" });
    defer engine.shutdown();
    engine.ui.setHooks(stub.hooks());
    const st = engine.assets;
    const G = struct {
        fn gen(_: *anyopaque, _: u32, _: render_assets.GenSpec) bool {
            return true;
        }
    };
    st.setGenHooks(.{ .ctx = @ptrCast(st), .gen = G.gen });
    const L = struct {
        fn load(_: *anyopaque, _: u32, _: [:0]const u8) bool {
            return true;
        }
        fn unload(_: *anyopaque, _: u32) void {}
        fn bounds(_: *anyopaque, _: u32) ?[2][3]f32 {
            return .{ .{ -0.5, 0, -0.5 }, .{ 0.5, 1.8, 0.5 } };
        }
    };
    st.setLoader(.{ .ctx = @ptrCast(st), .load = L.load, .unload = L.unload, .bounds = L.bounds });
    const B = struct {
        fn bake(_: *anyopaque, _: u32, _: []const render_assets.BakeEntry) bool {
            return true;
        }
    };
    st.setBakeHooks(.{ .ctx = @ptrCast(st), .bake = B.bake });
    const M = struct {
        fn create(_: *anyopaque, _: u32, _: render_assets.MeshData) bool {
            return true;
        }
        fn update(_: *anyopaque, _: u32, _: render_assets.MeshData) bool {
            return true;
        }
    };
    st.setMeshHooks(.{ .ctx = @ptrCast(st), .create = M.create, .update = M.update });
    const S = struct {
        fn load(_: *anyopaque, _: u32, _: [:0]const u8, _: [:0]const u8) bool {
            return true;
        }
        fn unload(_: *anyopaque, _: u32) void {}
        fn uniform(_: *anyopaque, _: u32, _: []const u8, _: effects.UniformKind, _: [4]f32) void {}
    };
    engine.effects.setHooks(.{ .ctx = @ptrCast(@constCast(&engine)), .load = S.load, .unload = S.unload, .set_uniform = S.uniform });
    const A = struct {
        fn count(_: *anyopaque, _: u32) callconv(.c) c_int {
            return 14;
        }
        fn frame(_: *anyopaque, _: u32, _: c_int, _: f64) callconv(.c) void {}
        fn play(_: *anyopaque, _: u32, _: c_int, _: bool) bool {
            return true;
        }
        fn info(_: *anyopaque, _: u32, anim: c_int, out: *render_assets.ClipInfo) bool {
            if (anim < 0 or anim >= 14) return false;
            out.* = .{ .duration = 1.0, .pose_duration = 1.0 };
            return true;
        }
    };
    st.setAnimHooks(.{ .ctx = @ptrCast(st), .count = A.count, .frame = A.frame, .play = A.play, .info = A.info });

    _ = try engine.evalFile("examples/robot-arena/scripts/main.janet");
    try engine.runFrame(1.0 / 60.0);
    engine.input.endFrame();
    try engine.runFrame(1.0 / 60.0);
    engine.input.endFrame();
    try std.testing.expectEqual(@as(usize, 1), engine.ui.fonts.count());
    var font_handle: u32 = 0;
    var font_it = engine.ui.fonts.keyIterator();
    if (font_it.next()) |key| font_handle = key.*;
    try std.testing.expect(font_handle != 0);
    var saw_health = false;
    for (engine.draw.items.items) |item| {
        if (item.kind == .text_ex and std.mem.indexOf(u8, item.text, "Health") != null) {
            saw_health = true;
            try std.testing.expectEqual(font_handle, item.handle);
        }
    }
    try std.testing.expect(saw_health);
    try std.testing.expect(engine.effects.fog.enabled);
    try std.testing.expectApproxEqAbs(@as(f32, 0.075), engine.effects.fog.density, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 11), engine.effects.fog.start, 0.0001);
    try std.testing.expect(engine.effects.post.enabled());
    try std.testing.expect(engine.effects.post.shader != null);
    try std.testing.expectEqual(@as(usize, 1), engine.effects.shaders.count());

    // G opens settings; ']' moves the overlay UI scale from 1.0 to 1.25.
    engine.input.poll(.{ .keys = &.{71} });
    try engine.runFrame(1.0 / 60.0);
    engine.input.endFrame();
    engine.input.poll(.{ .keys = &.{} });
    try engine.runFrame(1.0 / 60.0);
    engine.input.endFrame();
    engine.input.poll(.{ .keys = &.{93} });
    try engine.runFrame(1.0 / 60.0);
    engine.input.endFrame();
    engine.input.poll(.{ .keys = &.{} });
    try engine.runFrame(1.0 / 60.0);
    engine.input.endFrame();
    try std.testing.expect(try engine.evalBoolean("(= 1.25 (fbl.render/ui-scale))"));
    var saw_scale = false;
    for (engine.draw.items.items) |item| {
        if (item.kind == .text_ex and std.mem.indexOf(u8, item.text, "UI scale 125%") != null) {
            saw_scale = true;
            // The settings panel is drawn in UI units scaled by 1.25.
            try std.testing.expectApproxEqAbs(@as(f32, 45), item.pos[0], 0.01);
            try std.testing.expectApproxEqAbs(@as(f32, 295), item.pos[1], 0.01);
        }
    }
    try std.testing.expect(saw_scale);

    // F toggles fog off, L toggles the fisheye post off.
    engine.input.poll(.{ .keys = &.{70} });
    try engine.runFrame(1.0 / 60.0);
    engine.input.endFrame();
    engine.input.poll(.{ .keys = &.{} });
    try engine.runFrame(1.0 / 60.0);
    engine.input.endFrame();
    try std.testing.expect(!engine.effects.fog.enabled);
    engine.input.poll(.{ .keys = &.{76} });
    try engine.runFrame(1.0 / 60.0);
    engine.input.endFrame();
    engine.input.poll(.{ .keys = &.{} });
    try engine.runFrame(1.0 / 60.0);
    engine.input.endFrame();
    try std.testing.expect(!engine.effects.post.enabled());
    // Turn fog back on and step its density with the arrow keys.
    engine.input.poll(.{ .keys = &.{70} });
    try engine.runFrame(1.0 / 60.0);
    engine.input.endFrame();
    engine.input.poll(.{ .keys = &.{} });
    try engine.runFrame(1.0 / 60.0);
    engine.input.endFrame();
    try std.testing.expect(engine.effects.fog.enabled);
    engine.input.poll(.{ .keys = &.{265} });
    try engine.runFrame(1.0 / 60.0);
    engine.input.endFrame();
    try std.testing.expectApproxEqAbs(@as(f32, 0.083), engine.effects.fog.density, 0.0001);
    engine.input.poll(.{ .keys = &.{} });
    try engine.runFrame(1.0 / 60.0);
    engine.input.endFrame();
    engine.input.poll(.{ .keys = &.{264} });
    try engine.runFrame(1.0 / 60.0);
    engine.input.endFrame();
    try std.testing.expectApproxEqAbs(@as(f32, 0.075), engine.effects.fog.density, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 11), engine.effects.fog.start, 0.0001);
    engine.input.poll(.{ .keys = &.{} });
    try engine.runFrame(1.0 / 60.0);
    engine.input.endFrame();
    // Turn fog back off before teardown; post is still off.
    engine.input.poll(.{ .keys = &.{70} });
    try engine.runFrame(1.0 / 60.0);
    engine.input.endFrame();
    engine.input.poll(.{ .keys = &.{} });
    try engine.runFrame(1.0 / 60.0);
    engine.input.endFrame();
    try std.testing.expect(!engine.effects.fog.enabled);

    // Close settings and pop the remaining scenes; the HUD destroy hook
    // releases the font and restores the default UI scale.
    engine.input.poll(.{ .keys = &.{71} });
    try engine.runFrame(1.0 / 60.0);
    engine.input.endFrame();
    var pop_index: usize = 0;
    while (pop_index < 3) : (pop_index += 1) {
        _ = try engine.eval("(fbl.scene/pop!)");
        try engine.runFrame(1.0 / 60.0);
        engine.input.endFrame();
    }
    try std.testing.expectEqual(@as(usize, 0), engine.ui.fonts.count());
    try std.testing.expectEqual(@as(f32, 1), engine.ui.scale());
    try std.testing.expect(!engine.effects.fog.enabled);
    try std.testing.expect(!engine.effects.post.enabled());
    try std.testing.expectEqual(@as(usize, 0), engine.effects.shaders.count());
}

test "animation-demo script exercises per-entity clips, events, crossfades, speed, and morph targets" {
    const engine = try Engine.boot(.{ .repl = false, .scripts = "examples/animation-demo/scripts" });
    defer engine.shutdown();
    const st = engine.assets;
    const G = struct {
        fn gen(_: *anyopaque, _: u32, _: render_assets.GenSpec) bool {
            return true;
        }
    };
    st.setGenHooks(.{ .ctx = @ptrCast(st), .gen = G.gen });
    const L = struct {
        fn load(_: *anyopaque, _: u32, _: [:0]const u8) bool {
            return true;
        }
        fn unload(_: *anyopaque, _: u32) void {}
    };
    st.setLoader(.{ .ctx = @ptrCast(st), .load = L.load, .unload = L.unload });
    const A = struct {
        fn count(_: *anyopaque, handle: u32) callconv(.c) c_int {
            return if (handle == 2) 14 else 0;
        }
        fn frame(_: *anyopaque, _: u32, _: c_int, _: f64) callconv(.c) void {}
        fn info(_: *anyopaque, handle: u32, anim: c_int, out: *render_assets.ClipInfo) bool {
            if (handle != 2 or anim < 0 or anim >= 14) return false;
            out.* = switch (anim) {
                0 => .{ .duration = 3.333, .pose_duration = 3.333 },
                2 => .{ .duration = 3.333, .pose_duration = 3.333 },
                5 => .{ .duration = 0.833, .pose_duration = 0.833 },
                10 => .{ .duration = 0.958, .pose_duration = 0.958 },
                else => .{ .duration = 1.0, .pose_duration = 1.0 },
            };
            return true;
        }
    };
    st.setAnimHooks(.{ .ctx = @ptrCast(st), .count = A.count, .frame = A.frame, .info = A.info });

    _ = try engine.evalFile("examples/animation-demo/scripts/main.janet");
    var i: usize = 0;
    while (i < 9) : (i += 1) {
        try engine.runFrame(1.0 / 60.0);
        engine.input.endFrame();
    }
    // Floor, walker, dancer, hero, blob.
    try std.testing.expectEqual(@as(usize, 5), engine.ent.store.entries.items.len);
    try std.testing.expectEqual(@as(usize, 2), st.morphCount(3));
    // Per-entity clips: hero idle (2), walker walking (10), dancer dance (0).
    try std.testing.expectEqual(@as(?usize, 2), engine.ent.animations.clipOf(4));
    try std.testing.expectEqual(@as(?usize, 10), engine.ent.animations.clipOf(2));
    try std.testing.expectEqual(@as(?usize, 0), engine.ent.animations.clipOf(3));
    // Morph weights are driven each frame.
    const weights = engine.ent.animMorph(5).?;
    try std.testing.expectEqual(@as(usize, 2), weights.len);
    try std.testing.expect(weights[0] > 0 or weights[1] > 0);

    // Walker footstep events fire during the loop.
    i = 0;
    while (i < 60) : (i += 1) {
        try engine.runFrame(1.0 / 60.0);
        engine.input.endFrame();
    }
    const steps = try engine.eval("walker-steps");
    try std.testing.expect(j.janet_unwrap_integer(steps) >= 1);

    // Space starts the punch one-shot with a fade; the recover marker returns to idle.
    engine.input.poll(.{ .keys = &.{32} });
    try engine.runFrame(1.0 / 60.0);
    engine.input.endFrame();
    try std.testing.expectEqual(@as(?usize, 5), engine.ent.animations.clipOf(4));
    engine.input.poll(.{ .keys = &.{} });
    i = 0;
    while (i < 60) : (i += 1) {
        try engine.runFrame(1.0 / 60.0);
        engine.input.endFrame();
    }
    try std.testing.expectEqual(@as(?usize, 2), engine.ent.animations.clipOf(4));
    const hits = try engine.eval("punch-hits");
    try std.testing.expectEqual(@as(c_int, 1), j.janet_unwrap_integer(hits));

    // Speed keys step the hero playback speed (press, release, press).
    engine.input.poll(.{ .keys = &.{61} });
    try engine.runFrame(1.0 / 60.0);
    engine.input.endFrame();
    engine.input.poll(.{ .keys = &.{} });
    try engine.runFrame(1.0 / 60.0);
    engine.input.endFrame();
    engine.input.poll(.{ .keys = &.{61} });
    try engine.runFrame(1.0 / 60.0);
    engine.input.endFrame();
    engine.input.poll(.{ .keys = &.{} });
    try std.testing.expectApproxEqAbs(@as(f64, 1.5), engine.ent.animations.speedOf(4).?, 1e-9);

    // Scene teardown frees animation state with the entities.
    _ = try engine.eval("(fbl.scene/pop!)");
    try engine.runFrame(1.0 / 60.0);
    engine.input.endFrame();
    try std.testing.expectEqual(@as(usize, 0), engine.ent.store.entries.items.len);
    try std.testing.expect(engine.ent.animations.clipOf(4) == null);
}

test "effects-demo script exercises materials, skybox, fog, post, and custom shaders" {
    const engine = try Engine.boot(.{ .repl = false, .scripts = "examples/effects-demo/scripts" });
    defer engine.shutdown();
    const st = engine.assets;
    const G = struct {
        fn gen(_: *anyopaque, _: u32, _: render_assets.GenSpec) bool {
            return true;
        }
    };
    st.setGenHooks(.{ .ctx = @ptrCast(st), .gen = G.gen });
    const S = struct {
        var last_name: [32]u8 = undefined;
        var last_len: usize = 0;
        fn load(_: *anyopaque, _: u32, _: [:0]const u8, _: [:0]const u8) bool {
            return true;
        }
        fn unload(_: *anyopaque, _: u32) void {}
        fn uniform(_: *anyopaque, _: u32, name: []const u8, _: effects.UniformKind, _: [4]f32) void {
            last_len = name.len;
            @memcpy(last_name[0..name.len], name);
        }
    };
    engine.effects.setHooks(.{ .ctx = @ptrCast(@constCast(&engine)), .load = S.load, .unload = S.unload, .set_uniform = S.uniform });

    _ = try engine.evalFile("examples/effects-demo/scripts/main.janet");
    try engine.runFrame(1.0 / 60.0);
    engine.input.endFrame();
    try engine.runFrame(1.0 / 60.0);
    engine.input.endFrame();

    try std.testing.expect(engine.effects.fog.enabled);
    try std.testing.expect(engine.effects.skybox.enabled);
    try std.testing.expectEqualStrings("examples/effects-demo/assets/sky.png", engine.effects.skybox.texture.?);
    try std.testing.expectEqual(effects.Tonemap.aces, engine.effects.post.tonemap);
    try std.testing.expect(engine.effects.post.fxaa);
    try std.testing.expectApproxEqAbs(@as(f32, 0.9), engine.effects.post.bloom, 0.0001);
    try std.testing.expectEqual(@as(usize, 2), engine.effects.shaders.count());
    try std.testing.expectEqual(@as(usize, 6), engine.ent.store.entries.items.len);
    try std.testing.expectApproxEqAbs(@as(f32, 0.35), engine.ent.materialOf(3).?.alpha.?, 0.0001);
    try std.testing.expectEqualStrings("examples/effects-demo/assets/normal.png", engine.ent.materialOf(4).?.normal_map.?);
    try std.testing.expectEqualStrings("examples/effects-demo/assets/emissive.png", engine.ent.materialOf(4).?.emissive_map.?);
    try std.testing.expectEqualStrings("examples/effects-demo/assets/roughness.png", engine.ent.materialOf(4).?.roughness_map.?);
    try std.testing.expectEqual(@as(u32, 1), engine.ent.materialOf(6).?.shader.?);
    try std.testing.expect(engine.ent.materialOf(5).?.emissive != null);
    try std.testing.expect(S.last_len == 5 and std.mem.eql(u8, S.last_name[0..S.last_len], "pulse"));

    // L toggles the custom fisheye lens post shader (handle 2) on and off.
    engine.input.poll(.{ .keys = &.{76} });
    try engine.runFrame(1.0 / 60.0);
    engine.input.endFrame();
    try std.testing.expectEqual(@as(?u32, 2), engine.effects.post.shader);
    try std.testing.expect(engine.effects.post.enabled());
    engine.input.poll(.{ .keys = &.{} });
    try engine.runFrame(1.0 / 60.0);
    engine.input.endFrame();
    engine.input.poll(.{ .keys = &.{76} });
    try engine.runFrame(1.0 / 60.0);
    engine.input.endFrame();
    try std.testing.expectEqual(@as(?u32, null), engine.effects.post.shader);
    engine.input.poll(.{ .keys = &.{} });
    try engine.runFrame(1.0 / 60.0);
    engine.input.endFrame();

    // Space starts the damage-flash demo: target entity 2 blinks via material override.
    engine.input.poll(.{ .keys = &.{32} });
    try engine.runFrame(1.0 / 60.0);
    engine.input.endFrame();
    try std.testing.expect(engine.ent.materialOf(2) != null);
    try std.testing.expect(engine.ent.materialOf(2).?.emissive != null);
    engine.input.poll(.{ .keys = &.{} });
    var i: usize = 0;
    while (i < 60) : (i += 1) {
        try engine.runFrame(1.0 / 60.0);
        engine.input.endFrame();
    }
    try std.testing.expect(engine.ent.materialOf(2) == null);

    // Scene teardown removes effects, shader, lights, and entities.
    _ = try engine.eval("(fbl.scene/pop!)");
    try engine.runFrame(1.0 / 60.0);
    engine.input.endFrame();
    try std.testing.expectEqual(@as(usize, 0), engine.ent.store.entries.items.len);
    try std.testing.expectEqual(@as(usize, 0), engine.effects.shaders.count());
    try std.testing.expect(!engine.effects.fog.enabled);
    try std.testing.expect(!engine.effects.skybox.enabled);
    try std.testing.expect(!engine.effects.post.enabled());
    try std.testing.expectEqual(@as(usize, 0), engine.lights.entries.items.len);
}

test "robot-arena enemies blink on damage through the entity material override" {
    var stub = ui.TestHooks{};
    const engine = try Engine.boot(.{ .repl = false, .scripts = "examples/robot-arena/scripts" });
    defer engine.shutdown();
    engine.ui.setHooks(stub.hooks());
    const st = engine.assets;
    const G = struct {
        fn gen(_: *anyopaque, _: u32, _: render_assets.GenSpec) bool {
            return true;
        }
    };
    st.setGenHooks(.{ .ctx = @ptrCast(st), .gen = G.gen });
    const L = struct {
        fn load(_: *anyopaque, _: u32, _: [:0]const u8) bool {
            return true;
        }
        fn unload(_: *anyopaque, _: u32) void {}
        fn bounds(_: *anyopaque, _: u32) ?[2][3]f32 {
            return .{ .{ -0.5, 0, -0.5 }, .{ 0.5, 1.8, 0.5 } };
        }
    };
    st.setLoader(.{ .ctx = @ptrCast(st), .load = L.load, .unload = L.unload, .bounds = L.bounds });
    const B = struct {
        fn bake(_: *anyopaque, _: u32, _: []const render_assets.BakeEntry) bool {
            return true;
        }
    };
    st.setBakeHooks(.{ .ctx = @ptrCast(st), .bake = B.bake });
    const M = struct {
        fn create(_: *anyopaque, _: u32, _: render_assets.MeshData) bool {
            return true;
        }
        fn update(_: *anyopaque, _: u32, _: render_assets.MeshData) bool {
            return true;
        }
    };
    st.setMeshHooks(.{ .ctx = @ptrCast(st), .create = M.create, .update = M.update });
    const S = struct {
        fn load(_: *anyopaque, _: u32, _: [:0]const u8, _: [:0]const u8) bool {
            return true;
        }
        fn unload(_: *anyopaque, _: u32) void {}
        fn uniform(_: *anyopaque, _: u32, _: []const u8, _: effects.UniformKind, _: [4]f32) void {}
    };
    engine.effects.setHooks(.{ .ctx = @ptrCast(@constCast(&engine)), .load = S.load, .unload = S.unload, .set_uniform = S.uniform });
    const A = struct {
        fn count(_: *anyopaque, _: u32) callconv(.c) c_int {
            return 14;
        }
        fn frame(_: *anyopaque, _: u32, _: c_int, _: f64) callconv(.c) void {}
        fn play(_: *anyopaque, _: u32, _: c_int, _: bool) bool {
            return true;
        }
        fn info(_: *anyopaque, _: u32, anim: c_int, out: *render_assets.ClipInfo) bool {
            if (anim < 0 or anim >= 14) return false;
            out.* = .{ .duration = 1.0, .pose_duration = 1.0 };
            return true;
        }
    };
    st.setAnimHooks(.{ .ctx = @ptrCast(st), .count = A.count, .frame = A.frame, .play = A.play, .info = A.info });

    _ = try engine.evalFile("examples/robot-arena/scripts/main.janet");
    try engine.runFrame(1.0 / 60.0);
    engine.input.endFrame();
    try engine.runFrame(1.0 / 60.0);
    engine.input.endFrame();

    // The player's idle clip crossfades into walk when moving.
    const model_id: u32 = @intFromFloat(c.janet_unwrap_number(try engine.eval("(get round-state :model)")));
    try std.testing.expectEqual(@as(?usize, 2), engine.ent.animations.clipOf(model_id));
    engine.input.poll(.{ .keys = &.{87} });
    try engine.runFrame(1.0 / 60.0);
    engine.input.endFrame();
    {
        const pose = engine.ent.animPose(model_id).?;
        try std.testing.expectEqual(@as(usize, 2), pose.a_anim);
        try std.testing.expectEqual(@as(?usize, 6), pose.b_anim);
    }
    engine.input.poll(.{ .keys = &.{87} });
    try engine.runFrame(0.20);
    engine.input.endFrame();
    try std.testing.expectEqual(@as(?usize, 6), engine.ent.animations.clipOf(model_id));
    try std.testing.expect(engine.ent.animPose(model_id).?.b_anim == null);
    try std.testing.expectApproxEqAbs(@as(f64, 1.25), engine.ent.animations.speedOf(model_id).?, 1e-4);
    engine.input.poll(.{ .keys = &.{} });
    try engine.runFrame(1.0 / 60.0);
    engine.input.endFrame();

    // P pauses the round: time scale drops to zero and animation freezes.
    engine.input.poll(.{ .keys = &.{80} });
    try engine.runFrame(1.0 / 60.0);
    engine.input.endFrame();
    try std.testing.expectApproxEqAbs(@as(f64, 0), engine.game.time_scale, 1e-9);
    try std.testing.expect(try engine.evalBoolean("(get round-state :paused)"));
    const paused_time = engine.ent.animations.timeOf(model_id).?;
    engine.input.poll(.{ .keys = &.{} });
    try engine.runFrame(0.5);
    engine.input.endFrame();
    try std.testing.expectApproxEqAbs(paused_time, engine.ent.animations.timeOf(model_id).?, 1e-9);
    // P again resumes; R during a paused round also restores normal time.
    engine.input.poll(.{ .keys = &.{80} });
    try engine.runFrame(1.0 / 60.0);
    engine.input.endFrame();
    try std.testing.expectApproxEqAbs(@as(f64, 1), engine.game.time_scale, 1e-9);
    try std.testing.expect(try engine.evalBoolean("(not (get round-state :paused))"));
    engine.input.poll(.{ .keys = &.{} });
    try engine.runFrame(1.0 / 60.0);
    engine.input.endFrame();

    // Punch the first enemy from point-blank: the hit sets the flash timer.
    _ = try engine.eval("(import combat :as combat)");
    _ = try engine.eval(
        \\(do (def enemy0 (first (round-state :enemies)))
        \\    (def player (round-state :player))
        \\    (def ppos [0 0.87 4])
        \\    (def epos [0 0.74 3])
        \\    (fbl.phys/set-pos! enemy0 epos)
        \\    (fbl.ent/set-pos! enemy0 epos)
        \\    (fbl.ent/set-pos! player ppos)
        \\    (put (fbl.ent/data player) :facing [0 -1])
        \\    (combat/punch! round-state ppos (fbl.ent/data player) tuning))
    );
    try std.testing.expect(try engine.evalBoolean(
        "(> (get (fbl.ent/data (first (round-state :enemies))) :flash) 0)",
    ));
    const visual_ids = try engine.eval(
        \\(let [v (get (fbl.ent/data (first (round-state :enemies))) :visual)]
        \\  [(v :body) (v :head)])
    );
    const ids = c.janet_unwrap_tuple(visual_ids);
    const body_id: u32 = @intFromFloat(c.janet_unwrap_number(ids[0]));
    const head_id: u32 = @intFromFloat(c.janet_unwrap_number(ids[1]));

    // First blink frame: material tint + emissive applied to body and head.
    try engine.runFrame(1.0 / 60.0);
    engine.input.endFrame();
    try std.testing.expect(engine.ent.materialOf(body_id) != null);
    try std.testing.expect(engine.ent.materialOf(body_id).?.emissive != null);
    try std.testing.expectEqual(@as(f32, 1), engine.ent.materialOf(body_id).?.effectiveAlpha());
    try std.testing.expect(engine.ent.materialOf(head_id) != null);
    try std.testing.expect(engine.ent.materialOf(head_id).?.tint != null);

    // Off phase of the blink clears the override.
    var i: usize = 0;
    while (i < 5) : (i += 1) {
        try engine.runFrame(1.0 / 60.0);
        engine.input.endFrame();
    }
    try std.testing.expect(engine.ent.materialOf(body_id) == null);

    // Second on phase lights up again, then the timer expires and clears.
    i = 0;
    while (i < 7) : (i += 1) {
        try engine.runFrame(1.0 / 60.0);
        engine.input.endFrame();
    }
    try std.testing.expect(engine.ent.materialOf(body_id) != null);
    i = 0;
    while (i < 20) : (i += 1) {
        try engine.runFrame(1.0 / 60.0);
        engine.input.endFrame();
    }
    try std.testing.expect(engine.ent.materialOf(body_id) == null);
    try std.testing.expect(engine.ent.materialOf(head_id) == null);

    // The shock pad is a sensor; an enemy standing on it loses health.
    const score_before = c.janet_unwrap_number(try engine.eval("(get round-state :score)"));
    _ = try engine.eval(
        \\(let [e (first (round-state :enemies))]
        \\  (put (fbl.ent/data e) :health 1)
        \\  (put (fbl.ent/data e) :stun 0)
        \\  (fbl.phys/set-pos! e [8 0.74 8]))
    );
    try engine.runFrame(1.0 / 60.0);
    engine.input.endFrame();
    try engine.runFrame(1.0 / 60.0);
    engine.input.endFrame();
    try std.testing.expect(try engine.evalBoolean("(= 0 (get (fbl.ent/data (first (round-state :enemies))) :health))"));
    const score_after = c.janet_unwrap_number(try engine.eval("(get round-state :score)"));
    try std.testing.expect(score_after > score_before);
}

test "time-demo script coordinates time scale across physics, nav, and input" {
    const engine = try Engine.boot(.{});
    defer engine.shutdown();
    const st = engine.assets;
    const L = struct {
        fn load(_: *anyopaque, _: u32, _: [:0]const u8) bool {
            return true;
        }
        fn unload(_: *anyopaque, _: u32) void {}
        fn bounds(_: *anyopaque, _: u32) ?[2][3]f32 {
            return .{ .{ -0.5, 0, -0.5 }, .{ 0.5, 1.8, 0.5 } };
        }
    };
    st.setLoader(.{ .ctx = @ptrCast(st), .load = L.load, .unload = L.unload, .bounds = L.bounds });
    const A = struct {
        fn count(_: *anyopaque, _: u32) callconv(.c) c_int {
            return 1;
        }
        fn frame(_: *anyopaque, _: u32, _: c_int, _: f64) callconv(.c) void {}
        fn play(_: *anyopaque, _: u32, _: c_int, _: bool) bool {
            return true;
        }
    };
    st.setAnimHooks(.{ .ctx = @ptrCast(st), .count = A.count, .frame = A.frame, .play = A.play });

    _ = try engine.evalFile("examples/time-demo/scripts/main.janet");
    try engine.runFrame(1.0 / 60.0);
    engine.input.endFrame();
    try engine.runFrame(1.0 / 60.0);
    engine.input.endFrame();
    try std.testing.expect(engine.nav.?.navmesh != null);
    try std.testing.expect(try engine.evalBoolean("(= 1 (fbl.game/time-scale))"));
    try std.testing.expect(engine.ent.store.entries.items.len >= 4);

    // Key 2 selects 0.5x.
    var key_scale = [_]u32{50};
    engine.input.poll(.{ .keys = &key_scale });
    try engine.runFrame(1.0 / 60.0);
    engine.input.endFrame();
    engine.input.poll(.{ .keys = &.{} });
    try engine.runFrame(1.0 / 60.0);
    engine.input.endFrame();
    try std.testing.expect(try engine.evalBoolean("(= 0.5 (fbl.game/time-scale))"));

    // Space pauses: physics and the nav agent stop while updates keep
    // running with a zero delta.
    var key_pause = [_]u32{32};
    engine.input.poll(.{ .keys = &key_pause });
    try engine.runFrame(1.0 / 60.0);
    engine.input.endFrame();
    engine.input.poll(.{ .keys = &.{} });
    try engine.runFrame(1.0 / 60.0);
    engine.input.endFrame();
    try std.testing.expect(try engine.evalBoolean("(= 0 (fbl.game/time-scale))"));
    const ball_before = try engine.eval("(fbl.phys/body-pos ball)");
    const agent_before_x = try engine.eval("(get (get agent :pos) 0)");
    const agent_before_z = try engine.eval("(get (get agent :pos) 2)");
    var i: usize = 0;
    while (i < 10) : (i += 1) {
        try engine.runFrame(1.0 / 60.0);
        engine.input.endFrame();
    }
    const ball_after = try engine.eval("(fbl.phys/body-pos ball)");
    const agent_after_x = try engine.eval("(get (get agent :pos) 0)");
    const agent_after_z = try engine.eval("(get (get agent :pos) 2)");
    try std.testing.expectEqual(
        c.janet_unwrap_number(c.janet_get(ball_before, c.janet_wrap_integer(1))),
        c.janet_unwrap_number(c.janet_get(ball_after, c.janet_wrap_integer(1))),
    );
    try std.testing.expectEqual(c.janet_unwrap_number(agent_before_x), c.janet_unwrap_number(agent_after_x));
    try std.testing.expectEqual(c.janet_unwrap_number(agent_before_z), c.janet_unwrap_number(agent_after_z));

    // Arriving with an empty path picks the next goal instead of
    // erroring on the previous goal index.
    _ = try engine.eval("(put agent :path @[]) (update-agent 0)");
    try std.testing.expect(try engine.evalBoolean("(> (length (get agent :path)) 0)"));

    // Space resumes to the previous 0.5x scale.
    engine.input.poll(.{ .keys = &key_pause });
    try engine.runFrame(1.0 / 60.0);
    engine.input.endFrame();
    engine.input.poll(.{ .keys = &.{} });
    try engine.runFrame(1.0 / 60.0);
    engine.input.endFrame();
    try std.testing.expect(try engine.evalBoolean("(= 0.5 (fbl.game/time-scale))"));
    try engine.runFrame(1.0 / 60.0);
    engine.input.endFrame();
    const agent_resumed_x = try engine.eval("(get (get agent :pos) 0)");
    const agent_resumed_z = try engine.eval("(get (get agent :pos) 2)");
    try std.testing.expect(
        c.janet_unwrap_number(agent_resumed_x) != c.janet_unwrap_number(agent_after_x) or
            c.janet_unwrap_number(agent_resumed_z) != c.janet_unwrap_number(agent_after_z),
    );
}
