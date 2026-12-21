const std = @import("std");
const fbl = @import("fbl.zig");
const j = @import("janet_h.zig");
const effects = @import("effects.zig");
const ui = @import("ui.zig");

// The fbl.render material/effect cfuns (docs/protocol.md render/):
// custom shaders, fog, skybox, and post-processing settings. The host
// hooks own the GPU side; the engine validates and stores the state.

var registered: ?*effects.State = null;
var registered_ui: ?*ui.State = null;

pub fn register(env: [*c]j.JanetTable, s: *effects.State, ui_state: *ui.State) fbl.Error!void {
    registered = s;
    registered_ui = ui_state;
    const mod = try fbl.module(env, "render");
    j.janet_def(mod, "load-shader!", j.janet_wrap_cfunction(&cfunLoadShader), "(fbl.render/load-shader! vertex-path fragment-path) -> handle\n(fbl.render/load-shader! {:vertex path :fragment path :vertex-es2 path? :fragment-es2 path?}) -> handle\n\nLoad a custom GLSL shader from source files (native or web virtual FS paths). The map form can carry separate ES2 sources for web builds; the 2-path form uses the same files on both targets. Custom shaders use raylib's material attribute/uniform names (vertexPosition, vertexTexCoord, vertexNormal, vertexColor, mvp, matModel, matNormal, texture0, colDiffuse). Use the handle with fbl.ent/set-material! :shader and set uniforms with fbl.render/shader-set!.");
    j.janet_def(mod, "unload-shader!", j.janet_wrap_cfunction(&cfunUnloadShader), "(fbl.render/unload-shader! handle)\n\nRelease a custom shader handle.");
    j.janet_def(mod, "shader-set!", j.janet_wrap_cfunction(&cfunShaderSet), "(fbl.render/shader-set! handle props)\n\nSet custom shader uniforms. props maps uniform names to a number or a 1-4 number tuple. Values stay set until changed.");
    j.janet_def(mod, "set-fog!", j.janet_wrap_cfunction(&cfunSetFog), "(fbl.render/set-fog! props) / (fbl.render/set-fog! nil)\n\nScene distance fog in the lit shader. props accepts :color [r g b] floats, :density n (0 disables), :start (clear distance before fog begins, default 0), and :enabled bool. nil turns fog off.");
    j.janet_def(mod, "set-skybox!", j.janet_wrap_cfunction(&cfunSetSkybox), "(fbl.render/set-skybox! props) / (fbl.render/set-skybox! nil)\n\nFull-screen skybox behind the 3D scene. props accepts :texture (equirectangular image path or texture handle), :top/:horizon/:bottom gradient colors [r g b], and :enabled bool (default true). nil turns the skybox off.");
    j.janet_def(mod, "set-post!", j.janet_wrap_cfunction(&cfunSetPost), "(fbl.render/set-post! props) / (fbl.render/set-post! nil)\n\n3D scene post-processing: :tonemap (:none, :reinhard, :aces), :bloom n (0 disables), :aa (:none, :fxaa), and :shader handle (a custom post shader from fbl.render/load-shader! that replaces the built-in post shader; false clears it). nil resets all post effects off. The 2D overlay stays crisp.");
    try fbl.merge(env, "render");
}

pub fn clearRegistered(s: *effects.State) void {
    if (registered == s) {
        registered = null;
        registered_ui = null;
    }
}

var msg_buf: [256]u8 = undefined;

fn state() *effects.State {
    return registered orelse j.janet_panic("effects state not initialized");
}

fn seqLen(v: j.Janet) ?i32 {
    if (j.janet_checktype(v, j.JANET_TUPLE) != 0 or j.janet_checktype(v, j.JANET_ARRAY) != 0)
        return j.janet_length(v);
    return null;
}

fn numberAt(v: j.Janet, i: i32, fname: []const u8, what: []const u8) f32 {
    const item = j.janet_get(v, j.janet_wrap_integer(i));
    const n = fbl.finiteFloat(item) orelse
        fbl.panicFmt(&msg_buf, "fbl.render/{s}: :{s} entries must be finite numbers", .{ fname, what });
    return n;
}

fn readVec3(v: j.Janet, fname: []const u8, what: []const u8) [3]f32 {
    const len = seqLen(v) orelse
        fbl.panicFmt(&msg_buf, "fbl.render/{s}: :{s} must be a number tuple", .{ fname, what });
    if (len != 3) fbl.panicFmt(&msg_buf, "fbl.render/{s}: :{s} must have 3 numbers", .{ fname, what });
    return .{ numberAt(v, 0, fname, what), numberAt(v, 1, fname, what), numberAt(v, 2, fname, what) };
}

fn readPath(v: j.Janet, fname: []const u8, what: []const u8) []const u8 {
    const name = fbl.valueName(v) orelse
        fbl.panicFmt(&msg_buf, "fbl.render/{s}: {s} must be a path string", .{ fname, what });
    if (name.len == 0 or std.mem.indexOfScalar(u8, name, 0) != null)
        fbl.panicFmt(&msg_buf, "fbl.render/{s}: {s} must be a nonempty path", .{ fname, what });
    return name;
}

fn readHandle(v: j.Janet, fname: []const u8) u32 {
    if (j.janet_checktype(v, j.JANET_NUMBER) == 0)
        fbl.panicFmt(&msg_buf, "fbl.render/{s} expects a shader handle", .{fname});
    const n = j.janet_unwrap_number(v);
    if (!(n >= 1 and @floor(n) == n and n <= std.math.maxInt(u32)))
        fbl.panicFmt(&msg_buf, "fbl.render/{s}: unknown shader handle", .{fname});
    return @intFromFloat(n);
}

fn readBool(v: j.Janet, fname: []const u8, what: []const u8) bool {
    if (j.janet_checktype(v, j.JANET_BOOLEAN) == 0)
        fbl.panicFmt(&msg_buf, "fbl.render/{s}: :{s} must be a boolean", .{ fname, what });
    return j.janet_truthy(v) != 0;
}

fn cfunLoadShader(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    if (argc != 1 and argc != 2) j.janet_arity(argc, 1, 2);
    var vs_path: []const u8 = undefined;
    var fs_path: []const u8 = undefined;
    if (argc == 2) {
        vs_path = readPath(argv[0], "load-shader!", "vertex-path");
        fs_path = readPath(argv[1], "load-shader!", "fragment-path");
    } else {
        if (!fbl.isMap(argv[0]))
            j.janet_panic("fbl.render/load-shader!: props must be a map or two paths");
        const kv = j.janet_ckeywordv("vertex");
        const kf = j.janet_ckeywordv("fragment");
        vs_path = readPath(j.janet_get(argv[0], kv), "load-shader!", ":vertex");
        fs_path = readPath(j.janet_get(argv[0], kf), "load-shader!", ":fragment");
        if (comptime @import("builtin").cpu.arch.isWasm()) {
            const kve = j.janet_ckeywordv("vertex-es2");
            const kfe = j.janet_ckeywordv("fragment-es2");
            const vv = j.janet_get(argv[0], kve);
            const fv = j.janet_get(argv[0], kfe);
            if (j.janet_checktype(vv, j.JANET_NIL) == 0) vs_path = readPath(vv, "load-shader!", ":vertex-es2");
            if (j.janet_checktype(fv, j.JANET_NIL) == 0) fs_path = readPath(fv, "load-shader!", ":fragment-es2");
        }
    }
    const st = state();
    const handle = st.loadShader(vs_path, fs_path) catch |err| switch (err) {
        error.OutOfMemory => j.janet_panic("fbl.render/load-shader!: out of memory"),
        error.LoadFailed => j.janet_panic("fbl.render/load-shader!: cannot load shader files or compile shader"),
    };
    return j.janet_wrap_integer(@intCast(handle));
}

fn cfunUnloadShader(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 1);
    const handle = readHandle(argv[0], "unload-shader!");
    if (!state().unloadShader(handle))
        j.janet_panic("fbl.render/unload-shader!: unknown shader handle");
    return j.janet_wrap_nil();
}

fn cfunShaderSet(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 2);
    const st = state();
    const handle = readHandle(argv[0], "shader-set!");
    if (!st.existsShader(handle))
        j.janet_panic("fbl.render/shader-set!: unknown shader handle");
    if (!fbl.isMap(argv[1]))
        j.janet_panic("fbl.render/shader-set!: props must be a table or struct");
    const props = argv[1];
    var key = j.janet_wrap_nil();
    while (true) {
        key = j.janet_next(props, key);
        if (j.janet_checktype(key, j.JANET_NIL) != 0) break;
        const name = fbl.valueName(key) orelse
            j.janet_panic("fbl.render/shader-set!: uniform names must be keywords, symbols or strings");
        const value = j.janet_get(props, key);
        var values: [4]f32 = .{ 0, 0, 0, 0 };
        var kind: effects.UniformKind = .float;
        if (j.janet_checktype(value, j.JANET_NUMBER) != 0) {
            values[0] = fbl.finiteFloat(value) orelse
                j.janet_panic("fbl.render/shader-set!: uniform values must be finite");
        } else if (seqLen(value)) |len| {
            if (len < 1 or len > 4)
                j.janet_panic("fbl.render/shader-set!: uniform tuples must have 1 to 4 numbers");
            for (0..@intCast(len)) |i| values[i] = numberAt(value, @intCast(i), "shader-set!", name);
            kind = switch (len) {
                1 => .float,
                2 => .vec2,
                3 => .vec3,
                else => .vec4,
            };
        } else {
            j.janet_panic("fbl.render/shader-set!: uniform values must be a number or a 1-4 number tuple");
        }
        if (!st.setUniform(handle, name, kind, values))
            j.janet_panic("fbl.render/shader-set!: shader is unavailable");
    }
    return j.janet_wrap_nil();
}

fn cfunSetFog(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 1);
    const st = state();
    if (j.janet_checktype(argv[0], j.JANET_NIL) != 0) {
        st.fog.enabled = false;
        st.fog.density = 0;
        st.fog.start = 0;
        return j.janet_wrap_nil();
    }
    if (!fbl.isMap(argv[0]))
        j.janet_panic("fbl.render/set-fog!: props must be a table, struct or nil");
    var fog = st.fog;
    const props = argv[0];
    const kc = j.janet_ckeywordv("color");
    if (j.janet_checktype(j.janet_get(props, kc), j.JANET_NIL) == 0)
        fog.color = readVec3(j.janet_get(props, kc), "set-fog!", "color");
    const kd = j.janet_ckeywordv("density");
    const dv = j.janet_get(props, kd);
    if (j.janet_checktype(dv, j.JANET_NIL) == 0) {
        const d = fbl.finiteFloat(dv) orelse
            j.janet_panic("fbl.render/set-fog!: :density must be a finite number");
        if (d < 0) j.janet_panic("fbl.render/set-fog!: :density must be >= 0");
        fog.density = d;
    }
    const ks = j.janet_ckeywordv("start");
    const sv = j.janet_get(props, ks);
    if (j.janet_checktype(sv, j.JANET_NIL) == 0) {
        const start = fbl.finiteFloat(sv) orelse
            j.janet_panic("fbl.render/set-fog!: :start must be a finite number");
        if (start < 0) j.janet_panic("fbl.render/set-fog!: :start must be >= 0");
        fog.start = start;
    }
    const ke = j.janet_ckeywordv("enabled");
    const ev = j.janet_get(props, ke);
    if (j.janet_checktype(ev, j.JANET_NIL) == 0) {
        fog.enabled = readBool(ev, "set-fog!", "enabled");
    } else {
        fog.enabled = fog.density > 0;
    }
    st.fog = fog;
    return j.janet_wrap_nil();
}

fn cfunSetSkybox(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 1);
    const st = state();
    if (j.janet_checktype(argv[0], j.JANET_NIL) != 0) {
        st.skybox.enabled = false;
        st.skybox.texture_handle = null;
        st.setSkyboxTexture(null) catch
            j.janet_panic("fbl.render/set-skybox!: out of memory");
        return j.janet_wrap_nil();
    }
    if (!fbl.isMap(argv[0]))
        j.janet_panic("fbl.render/set-skybox!: props must be a table, struct or nil");
    var sky = st.skybox;
    const props = argv[0];
    var new_texture: ?[]const u8 = null;
    var set_texture = false;
    var texture_handle: ?u32 = sky.texture_handle;
    const kt = j.janet_ckeywordv("texture");
    const tv = j.janet_get(props, kt);
    if (j.janet_checktype(tv, j.JANET_NIL) == 0) {
        if (j.janet_checktype(tv, j.JANET_NUMBER) != 0) {
            const n = j.janet_unwrap_number(tv);
            if (!(n >= 1 and @floor(n) == n and n <= std.math.maxInt(u32)))
                j.janet_panic("fbl.render/set-skybox!: unknown texture handle");
            const handle: u32 = @intFromFloat(n);
            const uis = registered_ui orelse j.janet_panic("fbl.render/set-skybox!: UI state unavailable");
            if (!uis.isTextureHandle(handle))
                j.janet_panic("fbl.render/set-skybox!: unknown texture handle");
            texture_handle = handle;
            set_texture = true;
            new_texture = null;
        } else {
            new_texture = readPath(tv, "set-skybox!", ":texture");
            texture_handle = null;
            set_texture = true;
        }
    }
    sky.texture_handle = texture_handle;
    const ktop = j.janet_ckeywordv("top");
    if (j.janet_checktype(j.janet_get(props, ktop), j.JANET_NIL) == 0)
        sky.top = readVec3(j.janet_get(props, ktop), "set-skybox!", "top");
    const kh = j.janet_ckeywordv("horizon");
    if (j.janet_checktype(j.janet_get(props, kh), j.JANET_NIL) == 0)
        sky.horizon = readVec3(j.janet_get(props, kh), "set-skybox!", "horizon");
    const kb = j.janet_ckeywordv("bottom");
    if (j.janet_checktype(j.janet_get(props, kb), j.JANET_NIL) == 0)
        sky.bottom = readVec3(j.janet_get(props, kb), "set-skybox!", "bottom");
    const ke = j.janet_ckeywordv("enabled");
    const ev = j.janet_get(props, ke);
    sky.enabled = if (j.janet_checktype(ev, j.JANET_NIL) != 0) true else readBool(ev, "set-skybox!", "enabled");
    st.skybox = sky;
    if (set_texture) st.setSkyboxTexture(new_texture) catch
        j.janet_panic("fbl.render/set-skybox!: out of memory");
    return j.janet_wrap_nil();
}

fn cfunSetPost(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 1);
    const st = state();
    if (j.janet_checktype(argv[0], j.JANET_NIL) != 0) {
        st.post = .{};
        return j.janet_wrap_nil();
    }
    if (!fbl.isMap(argv[0]))
        j.janet_panic("fbl.render/set-post!: props must be a table, struct or nil");
    var post = st.post;
    const props = argv[0];
    const kt = j.janet_ckeywordv("tonemap");
    const tv = j.janet_get(props, kt);
    if (j.janet_checktype(tv, j.JANET_NIL) == 0) {
        const name = fbl.valueName(tv) orelse
            j.janet_panic("fbl.render/set-post!: :tonemap must be :none, :reinhard or :aces");
        if (std.mem.eql(u8, name, "none")) {
            post.tonemap = .none;
        } else if (std.mem.eql(u8, name, "reinhard")) {
            post.tonemap = .reinhard;
        } else if (std.mem.eql(u8, name, "aces")) {
            post.tonemap = .aces;
        } else {
            j.janet_panic("fbl.render/set-post!: :tonemap must be :none, :reinhard or :aces");
        }
    }
    const kb = j.janet_ckeywordv("bloom");
    const bv = j.janet_get(props, kb);
    if (j.janet_checktype(bv, j.JANET_NIL) == 0) {
        const b = fbl.finiteFloat(bv) orelse
            j.janet_panic("fbl.render/set-post!: :bloom must be a finite number");
        if (b < 0) j.janet_panic("fbl.render/set-post!: :bloom must be >= 0");
        post.bloom = b;
    }
    const ks = j.janet_ckeywordv("shader");
    const sv = j.janet_get(props, ks);
    if (j.janet_checktype(sv, j.JANET_NIL) == 0) {
        if (j.janet_checktype(sv, j.JANET_BOOLEAN) != 0 and j.janet_truthy(sv) == 0) {
            post.shader = null;
        } else {
            const handle = readHandle(sv, "set-post!");
            if (!st.existsShader(handle))
                j.janet_panic("fbl.render/set-post!: unknown shader handle");
            post.shader = handle;
        }
    }
    const ka = j.janet_ckeywordv("aa");
    const av = j.janet_get(props, ka);
    if (j.janet_checktype(av, j.JANET_NIL) == 0) {
        const name = fbl.valueName(av) orelse
            j.janet_panic("fbl.render/set-post!: :aa must be :none or :fxaa");
        if (std.mem.eql(u8, name, "none")) {
            post.fxaa = false;
        } else if (std.mem.eql(u8, name, "fxaa")) {
            post.fxaa = true;
        } else {
            j.janet_panic("fbl.render/set-post!: :aa must be :none or :fxaa");
        }
    }
    st.post = post;
    return j.janet_wrap_nil();
}

test "effect cfuns validate props and store state" {
    const test_engine = @import("engine.zig");
    const engine = try test_engine.Engine.boot(.{});
    defer engine.shutdown();

    _ = try engine.eval("(fbl.render/set-fog! {:color [0.2 0.3 0.4] :density 0.05 :start 8})");
    try std.testing.expect(engine.effects.fog.enabled);
    try std.testing.expectApproxEqAbs(@as(f32, 0.05), engine.effects.fog.density, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 8), engine.effects.fog.start, 0.0001);
    _ = try engine.eval("(fbl.render/set-fog! nil)");
    try std.testing.expect(!engine.effects.fog.enabled);
    try std.testing.expectApproxEqAbs(@as(f32, 0), engine.effects.fog.start, 0.0001);

    _ = try engine.eval("(fbl.render/set-skybox! {:texture \"sky.png\" :top [0.1 0.2 0.3]})");
    try std.testing.expect(engine.effects.skybox.enabled);
    try std.testing.expectEqualStrings("sky.png", engine.effects.skybox.texture.?);
    _ = try engine.eval("(fbl.render/set-skybox! nil)");
    try std.testing.expect(!engine.effects.skybox.enabled);
    try std.testing.expect(engine.effects.skybox.texture == null);

    _ = try engine.eval("(fbl.render/set-post! {:tonemap :aces :bloom 0.4 :aa :fxaa})");
    try std.testing.expectEqual(effects.Tonemap.aces, engine.effects.post.tonemap);
    try std.testing.expectApproxEqAbs(@as(f32, 0.4), engine.effects.post.bloom, 0.0001);
    try std.testing.expect(engine.effects.post.fxaa);
    _ = try engine.eval("(fbl.render/set-post! nil)");
    try std.testing.expect(!engine.effects.post.enabled());

    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/set-fog! {:density -1})"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/set-fog! {:start -1})"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/set-fog! {:start (quote nan)})"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/set-post! {:tonemap :blob})"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/set-post! {:aa :msaa})"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/set-skybox! {:texture \"\"})"));
}

test "shader cfuns load, set uniforms, and unload through host hooks" {
    const test_engine = @import("engine.zig");
    const engine = try test_engine.Engine.boot(.{});
    defer engine.shutdown();
    const Hooks = struct {
        loaded: u32 = 0,
        unloaded: u32 = 0,
        uniform_handle: u32 = 0,
        uniform_kind: effects.UniformKind = .float,
        uniform_values: [4]f32 = .{ 0, 0, 0, 0 },
        uniform_name: [32]u8 = undefined,
        uniform_len: usize = 0,

        fn load(ctx: *anyopaque, handle: u32, _: [:0]const u8, _: [:0]const u8) bool {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            self.loaded = handle;
            return true;
        }
        fn unload(ctx: *anyopaque, handle: u32) void {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            self.unloaded = handle;
        }
        fn uniform(ctx: *anyopaque, handle: u32, name: []const u8, kind: effects.UniformKind, values: [4]f32) void {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            self.uniform_handle = handle;
            self.uniform_kind = kind;
            self.uniform_values = values;
            self.uniform_len = name.len;
            @memcpy(self.uniform_name[0..name.len], name);
        }
    };
    var hooks: Hooks = .{};
    engine.effects.setHooks(.{ .ctx = &hooks, .load = Hooks.load, .unload = Hooks.unload, .set_uniform = Hooks.uniform });

    const handle = try engine.eval(
        \\(fbl.render/load-shader!
        \\  {:vertex "examples/effects-demo/assets/custom.vs"
        \\   :fragment "examples/effects-demo/assets/custom.fs"})
    );
    const h: u32 = @intFromFloat(j.janet_unwrap_number(handle));
    try std.testing.expectEqual(@as(u32, 1), h);
    try std.testing.expectEqual(@as(u32, 1), hooks.loaded);

    _ = try engine.eval("(fbl.render/shader-set! 1 {:pulse 1.5})");
    try std.testing.expectEqual(@as(u32, 1), hooks.uniform_handle);
    try std.testing.expectEqual(effects.UniformKind.float, hooks.uniform_kind);
    try std.testing.expectEqual(@as(f32, 1.5), hooks.uniform_values[0]);
    try std.testing.expect(std.mem.eql(u8, hooks.uniform_name[0..hooks.uniform_len], "pulse"));
    _ = try engine.eval("(fbl.render/shader-set! 1 {:color [0.1 0.2 0.3 1]})");
    try std.testing.expectEqual(effects.UniformKind.vec4, hooks.uniform_kind);
    try std.testing.expectEqual(@as(f32, 0.3), hooks.uniform_values[2]);

    // Map form and errors.
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/load-shader! \"missing.vs\" \"missing.fs\")"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/load-shader! {:vertex \"x.vs\"})"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/shader-set! 1 {:color [1 2 3 4 5]})"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/shader-set! 9 {:pulse 1})"));
    _ = try engine.eval("(fbl.render/unload-shader! 1)");
    try std.testing.expectEqual(@as(u32, 1), hooks.unloaded);
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/unload-shader! 1)"));
}
