const std = @import("std");
const fbl = @import("fbl.zig");
const j = @import("janet_h.zig");
const preload = @import("preload.zig");

// The fbl.assets/ cfuns (docs/protocol.md assets/): manifest preload,
// lazy requests, readiness/status queries, progress, and release.
// Loading is stepped by the engine loop one job per frame.

var registered: ?*preload.State = null;

pub fn register(env: [*c]j.JanetTable, s: *preload.State) fbl.Error!void {
    registered = s;
    const mod = try fbl.module(env, "assets");
    j.janet_def(mod, "preload!", j.janet_wrap_cfunction(&cfunPreload), "(fbl.assets/preload! manifest)\n\nQueue a map of asset keys to descriptors for background loading. Descriptor kinds: :gltf {:path}, :image {:path}, :texture {:path}, :font {:path :size?}, :shader {:vertex :fragment :vertex-es2? :fragment-es2?}, :sound {:path}, :music {:path}. The engine loads one pending job per frame. Poll with ready?, status, progress, and take handles with get.");
    j.janet_def(mod, "request!", j.janet_wrap_cfunction(&cfunRequest), "(fbl.assets/request! key descriptor)\n\nQueue one lazy load job under a new key. The descriptor uses the same map form as preload!.");
    j.janet_def(mod, "ready?", j.janet_wrap_cfunction(&cfunReady), "(fbl.assets/ready? key) -> bool\n\nTrue when a queued asset finished loading. Throws for unknown keys.");
    j.janet_def(mod, "status", j.janet_wrap_cfunction(&cfunStatus), "(fbl.assets/status key) -> :pending | :ready | :failed | nil\n\nCurrent job status, or nil for an unknown key.");
    j.janet_def(mod, "get", j.janet_wrap_cfunction(&cfunGet), "(fbl.assets/get key) -> handle or nil\n\nReturn the loaded asset handle when ready, nil while pending, or throw when the load failed. Throws for unknown keys.");
    j.janet_def(mod, "progress", j.janet_wrap_cfunction(&cfunProgress), "(fbl.assets/progress) -> {:total n :pending n :ready n :failed n}\n\nSnapshot of the preload queue counters.");
    j.janet_def(mod, "release!", j.janet_wrap_cfunction(&cfunRelease), "(fbl.assets/release! key) -> bool\n\nUnload a loaded asset handle and remove its job. Returns true when the key existed.");
    j.janet_def(mod, "clear!", j.janet_wrap_cfunction(&cfunClear), "(fbl.assets/clear!)\n\nUnload every ready asset and clear the preload queue.");
    try fbl.merge(env, "assets");
}

pub fn clearRegistered(s: *preload.State) void {
    if (registered == s) registered = null;
}

var msg_buf: [256]u8 = undefined;

fn state() *preload.State {
    return registered orelse j.janet_panic("asset manifest state not initialized");
}

fn seqLen(v: j.Janet) ?i32 {
    if (j.janet_checktype(v, j.JANET_TUPLE) != 0 or j.janet_checktype(v, j.JANET_ARRAY) != 0)
        return j.janet_length(v);
    return null;
}

fn keyOf(v: j.Janet, fname: []const u8) []const u8 {
    const key = fbl.valueName(v) orelse
        fbl.panicFmt(&msg_buf, "fbl.assets/{s}: asset keys must be keywords, symbols, or strings", .{fname});
    if (key.len == 0 or key.len > 128 or std.mem.indexOfScalar(u8, key, 0) != null)
        fbl.panicFmt(&msg_buf, "fbl.assets/{s}: asset keys must be 1..128 bytes", .{fname});
    return key;
}

fn pathOf(v: j.Janet, fname: []const u8, what: []const u8) []const u8 {
    if (j.janet_checktype(v, j.JANET_STRING) == 0 and j.janet_checktype(v, j.JANET_SYMBOL) == 0)
        fbl.panicFmt(&msg_buf, "fbl.assets/{s}: {s} must be a path string", .{ fname, what });
    const s = j.janet_getstring(&v, 0);
    const bytes = s[0..@intCast(j.janet_string_head(s).*.length)];
    if (bytes.len == 0 or std.mem.indexOfScalar(u8, bytes, 0) != null)
        fbl.panicFmt(&msg_buf, "fbl.assets/{s}: {s} must be a nonempty path", .{ fname, what });
    return bytes;
}

fn descriptorOf(v: j.Janet, fname: []const u8) preload.Descriptor {
    if (!fbl.isMap(v)) fbl.panicFmt(&msg_buf, "fbl.assets/{s}: descriptor must be a table or struct", .{fname});
    const kind_v = j.janet_get(v, j.janet_ckeywordv("kind"));
    const kind_name = fbl.valueName(kind_v) orelse
        fbl.panicFmt(&msg_buf, "fbl.assets/{s}: descriptor :kind must be a keyword", .{fname});
    const kind: preload.Kind = if (std.mem.eql(u8, kind_name, "gltf"))
        .gltf
    else if (std.mem.eql(u8, kind_name, "image"))
        .image
    else if (std.mem.eql(u8, kind_name, "texture"))
        .texture
    else if (std.mem.eql(u8, kind_name, "font"))
        .font
    else if (std.mem.eql(u8, kind_name, "shader"))
        .shader
    else if (std.mem.eql(u8, kind_name, "sound"))
        .sound
    else if (std.mem.eql(u8, kind_name, "music"))
        .music
    else
        fbl.panicFmt(&msg_buf, "fbl.assets/{s}: unknown asset kind :{s}", .{ fname, kind_name });

    var desc = preload.Descriptor{ .kind = kind };
    var has_path = false;
    var has_aux = false;
    var key = j.janet_wrap_nil();
    while (true) {
        key = j.janet_next(v, key);
        if (j.janet_checktype(key, j.JANET_NIL) != 0) break;
        const name = fbl.valueName(key) orelse
            fbl.panicFmt(&msg_buf, "fbl.assets/{s}: descriptor keys must be keywords or symbols", .{fname});
        const value = j.janet_get(v, key);
        if (std.mem.eql(u8, name, "kind")) continue;
        if (kind == .shader) {
            if (std.mem.eql(u8, name, "vertex")) {
                desc.path = pathOf(value, fname, ":vertex");
                has_path = true;
            } else if (std.mem.eql(u8, name, "fragment")) {
                desc.aux_path = pathOf(value, fname, ":fragment");
                has_aux = true;
            } else if (std.mem.eql(u8, name, "vertex-es2")) {
                desc.path_es2 = pathOf(value, fname, ":vertex-es2");
            } else if (std.mem.eql(u8, name, "fragment-es2")) {
                desc.aux_es2 = pathOf(value, fname, ":fragment-es2");
            } else {
                fbl.panicFmt(&msg_buf, "fbl.assets/{s}: unknown shader descriptor key :{s}", .{ fname, name });
            }
            continue;
        }
        if (std.mem.eql(u8, name, "path")) {
            desc.path = pathOf(value, fname, ":path");
            has_path = true;
        } else if (std.mem.eql(u8, name, "size") and kind == .font) {
            if (j.janet_checktype(value, j.JANET_NUMBER) == 0)
                fbl.panicFmt(&msg_buf, "fbl.assets/{s}: :size must be an integer in 1..512", .{fname});
            const raw = j.janet_unwrap_number(value);
            if (!(raw >= 1 and raw <= 512 and @floor(raw) == raw))
                fbl.panicFmt(&msg_buf, "fbl.assets/{s}: :size must be an integer in 1..512", .{fname});
            desc.size = @floatCast(raw);
        } else {
            fbl.panicFmt(&msg_buf, "fbl.assets/{s}: unknown {s} descriptor key :{s}", .{ fname, kind_name, name });
        }
    }
    if (!has_path) {
        if (kind == .shader) {
            fbl.panicFmt(&msg_buf, "fbl.assets/{s}: shader descriptor needs :vertex and :fragment", .{fname});
        }
        fbl.panicFmt(&msg_buf, "fbl.assets/{s}: descriptor needs :path", .{fname});
    }
    if (kind == .shader and !has_aux)
        fbl.panicFmt(&msg_buf, "fbl.assets/{s}: shader descriptor needs :vertex and :fragment", .{fname});
    return desc;
}

fn addJob(st: *preload.State, key: []const u8, desc: preload.Descriptor, fname: []const u8) void {
    st.add(key, desc) catch |err| switch (err) {
        error.DuplicateKey => fbl.panicFmt(&msg_buf, "fbl.assets/{s}: duplicate asset key {s}", .{ fname, key }),
        error.OutOfMemory => fbl.panicFmt(&msg_buf, "fbl.assets/{s}: out of memory", .{fname}),
    };
}

fn cfunPreload(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 1);
    if (!fbl.isMap(argv[0])) j.janet_panic("fbl.assets/preload!: manifest must be a table or struct of key -> descriptor");
    const st = state();
    const Item = struct { key: []const u8, desc: preload.Descriptor };
    var items: std.ArrayListUnmanaged(Item) = .empty;
    defer items.deinit(fbl.allocator);
    var it_key = j.janet_wrap_nil();
    while (true) {
        it_key = j.janet_next(argv[0], it_key);
        if (j.janet_checktype(it_key, j.JANET_NIL) != 0) break;
        const key = keyOf(it_key, "preload!");
        for (items.items) |prior| {
            if (std.mem.eql(u8, prior.key, key))
                fbl.panicFmt(&msg_buf, "fbl.assets/preload!: duplicate asset key {s}", .{key});
        }
        if (st.hasKey(key))
            fbl.panicFmt(&msg_buf, "fbl.assets/preload!: duplicate asset key {s}", .{key});
        const desc = descriptorOf(j.janet_get(argv[0], it_key), "preload!");
        items.append(fbl.allocator, .{ .key = key, .desc = desc }) catch
            j.janet_panic("fbl.assets/preload!: out of memory");
    }
    for (items.items) |item| addJob(st, item.key, item.desc, "preload!");
    return j.janet_wrap_nil();
}

fn cfunRequest(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 2);
    const key = keyOf(argv[0], "request!");
    const desc = descriptorOf(argv[1], "request!");
    addJob(state(), key, desc, "request!");
    return j.janet_wrap_nil();
}

fn cfunReady(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 1);
    const key = keyOf(argv[0], "ready?");
    const job = state().constJobOf(key) orelse
        fbl.panicFmt(&msg_buf, "fbl.assets/ready?: unknown asset key {s}", .{key});
    return j.janet_wrap_boolean(@intFromBool(job.status == .ready));
}

fn statusValue(v: preload.Status) j.Janet {
    return switch (v) {
        .pending => j.janet_ckeywordv("pending"),
        .ready => j.janet_ckeywordv("ready"),
        .failed => j.janet_ckeywordv("failed"),
    };
}

fn cfunStatus(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 1);
    const key = keyOf(argv[0], "status");
    const job = state().constJobOf(key) orelse return j.janet_wrap_nil();
    return statusValue(job.status);
}

fn cfunGet(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 1);
    const key = keyOf(argv[0], "get");
    const job = state().constJobOf(key) orelse
        fbl.panicFmt(&msg_buf, "fbl.assets/get: unknown asset key {s}", .{key});
    return switch (job.status) {
        .pending => j.janet_wrap_nil(),
        .failed => fbl.panicFmt(&msg_buf, "fbl.assets/get: asset failed to load: {s}", .{key}),
        .ready => j.janet_wrap_integer(@intCast(job.handle)),
    };
}

fn cfunProgress(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    _ = argc;
    _ = argv;
    const p = state().progress();
    const kw = j.janet_ckeywordv;
    const out = j.janet_struct_begin(4);
    j.janet_struct_put(out, kw("total"), j.janet_wrap_integer(@intCast(p.total)));
    j.janet_struct_put(out, kw("pending"), j.janet_wrap_integer(@intCast(p.pending)));
    j.janet_struct_put(out, kw("ready"), j.janet_wrap_integer(@intCast(p.ready)));
    j.janet_struct_put(out, kw("failed"), j.janet_wrap_integer(@intCast(p.failed)));
    return j.janet_wrap_struct(j.janet_struct_end(out));
}

fn cfunRelease(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 1);
    const key = keyOf(argv[0], "release!");
    return j.janet_wrap_boolean(@intFromBool(state().release(key)));
}

fn cfunClear(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    _ = argv;
    j.janet_fixarity(argc, 0);
    state().clear();
    return j.janet_wrap_nil();
}

// --- tests ---

const testing = std.testing;

const TestHost = struct {
    loaded_images: usize = 0,
    loaded_textures: usize = 0,
    loaded_fonts: usize = 0,
    unloaded_images: usize = 0,
    unloaded_textures: usize = 0,
    unloaded_fonts: usize = 0,
    gltf_loads: usize = 0,
    gltf_unloads: usize = 0,

    fn uiHooks(self: *TestHost) @import("ui.zig").Hooks {
        return .{
            .ctx = @ptrCast(self),
            .load_font = loadFont,
            .unload_font = unloadFont,
            .load_texture = loadTexture,
            .unload_texture = unloadTexture,
            .measure = measure,
            .load_image = loadImage,
            .unload_image = unloadImage,
        };
    }

    fn assetLoader(self: *TestHost) @import("render_assets.zig").Loader {
        return .{
            .ctx = @ptrCast(self),
            .load = loadGltf,
            .unload = unloadGltf,
        };
    }

    fn loadFont(_: *anyopaque, _: u32, _: [:0]const u8, _: f32) bool {
        return true;
    }
    fn unloadFont(_: *anyopaque, _: u32) void {}
    fn loadTexture(_: *anyopaque, _: u32, path: [:0]const u8, out_size: *[2]f32) bool {
        if (std.mem.endsWith(u8, path, "missing.png")) return false;
        out_size.* = .{ 8, 8 };
        return true;
    }
    fn unloadTexture(_: *anyopaque, _: u32) void {}
    fn measure(_: *anyopaque, _: u32, _: []const u8, _: f32, _: f32) [2]f32 {
        return .{ 8, 10 };
    }
    fn loadImage(_: *anyopaque, _: u32, path: [:0]const u8, out_size: *[2]u32) bool {
        if (std.mem.endsWith(u8, path, "missing.png")) return false;
        out_size.* = .{ 2, 2 };
        return true;
    }
    fn unloadImage(_: *anyopaque, _: u32) void {}
    fn loadGltf(_: *anyopaque, _: u32, _: [:0]const u8) bool {
        return true;
    }
    fn unloadGltf(_: *anyopaque, _: u32) void {}
};

test "preload manifest loads one job per frame, supports lazy requests, and releases" {
    const engine = try @import("engine.zig").Engine.boot(.{ .repl = false });
    defer engine.shutdown();
    var host = TestHost{};
    const Hooks = struct {
        fn load_font(ctx: *anyopaque, h: u32, p: [:0]const u8, s: f32) bool {
            const self: *TestHost = @ptrCast(@alignCast(ctx));
            self.loaded_fonts += 1;
            return TestHost.loadFont(ctx, h, p, s);
        }
        fn unload_font(ctx: *anyopaque, h: u32) void {
            const self: *TestHost = @ptrCast(@alignCast(ctx));
            self.unloaded_fonts += 1;
            TestHost.unloadFont(ctx, h);
        }
        fn load_texture(ctx: *anyopaque, h: u32, p: [:0]const u8, out: *[2]f32) bool {
            const self: *TestHost = @ptrCast(@alignCast(ctx));
            self.loaded_textures += 1;
            return TestHost.loadTexture(ctx, h, p, out);
        }
        fn unload_texture(ctx: *anyopaque, h: u32) void {
            const self: *TestHost = @ptrCast(@alignCast(ctx));
            self.unloaded_textures += 1;
            TestHost.unloadTexture(ctx, h);
        }
        fn load_image(ctx: *anyopaque, h: u32, p: [:0]const u8, out: *[2]u32) bool {
            const self: *TestHost = @ptrCast(@alignCast(ctx));
            self.loaded_images += 1;
            return TestHost.loadImage(ctx, h, p, out);
        }
        fn unload_image(ctx: *anyopaque, h: u32) void {
            const self: *TestHost = @ptrCast(@alignCast(ctx));
            self.unloaded_images += 1;
            TestHost.unloadImage(ctx, h);
        }
        fn load_gltf(ctx: *anyopaque, h: u32, p: [:0]const u8) bool {
            const self: *TestHost = @ptrCast(@alignCast(ctx));
            self.gltf_loads += 1;
            return TestHost.loadGltf(ctx, h, p);
        }
        fn unload_gltf(ctx: *anyopaque, h: u32) void {
            const self: *TestHost = @ptrCast(@alignCast(ctx));
            self.gltf_unloads += 1;
            TestHost.unloadGltf(ctx, h);
        }
    };
    var hooks = host.uiHooks();
    hooks.load_font = Hooks.load_font;
    hooks.unload_font = Hooks.unload_font;
    hooks.load_texture = Hooks.load_texture;
    hooks.unload_texture = Hooks.unload_texture;
    hooks.load_image = Hooks.load_image;
    hooks.unload_image = Hooks.unload_image;
    engine.ui.setHooks(hooks);
    engine.assets.setLoader(.{
        .ctx = &host,
        .load = Hooks.load_gltf,
        .unload = Hooks.unload_gltf,
    });

    _ = try engine.eval(
        \\(fbl.assets/preload!
        \\  {:pic {:kind :image :path "pic.png"}
        \\   :font {:kind :font :path "font.ttf" :size 20}
        \\   :missing {:kind :texture :path "missing.png"}
        \\   :robot {:kind :gltf :path "assets/test/gltf/waterfallGuide18.gltf"}})
    );
    try testing.expect(try engine.evalBoolean("(= 4 ((fbl.assets/progress) :total))"));
    try testing.expect(try engine.evalBoolean("(= 4 ((fbl.assets/progress) :pending))"));
    try testing.expect(try engine.evalBoolean("(= :pending (fbl.assets/status :pic))"));
    try testing.expect(try engine.evalBoolean("(nil? (fbl.assets/get :pic))"));
    try testing.expect(!try engine.evalBoolean("(fbl.assets/ready? :pic)"));

    // One job per frame, four frames to drain the manifest.
    var i: usize = 0;
    while (i < 4) : (i += 1) try engine.runFrame(1.0 / 60.0);
    try testing.expect(try engine.evalBoolean("(= 4 ((fbl.assets/progress) :total))"));
    try testing.expect(try engine.evalBoolean("(= 0 ((fbl.assets/progress) :pending))"));
    try testing.expect(try engine.evalBoolean("(= 3 ((fbl.assets/progress) :ready))"));
    try testing.expect(try engine.evalBoolean("(= 1 ((fbl.assets/progress) :failed))"));
    try testing.expect(try engine.evalBoolean("(= :ready (fbl.assets/status :pic))"));
    try testing.expect(try engine.evalBoolean("(= :failed (fbl.assets/status :missing))"));
    try testing.expect(try engine.evalBoolean("(nil? (fbl.assets/status :nope))"));
    try testing.expect(try engine.evalBoolean("(fbl.assets/ready? :robot)"));
    try testing.expect(try engine.evalBoolean("(= 1 (fbl.render/image-size (fbl.assets/get :pic)) 0)") == false);
    try testing.expect(try engine.evalBoolean("(= 2 (get (fbl.render/image-size (fbl.assets/get :pic)) 0))"));
    const pic_handle: u32 = @intFromFloat(j.janet_unwrap_number(try engine.eval("(fbl.assets/get :pic)")));
    try testing.expect(engine.ui.imageSize(pic_handle) != null);
    try testing.expectError(error.EvalFailed, engine.eval("(fbl.assets/get :missing)"));
    try testing.expectError(error.EvalFailed, engine.eval("(fbl.assets/get :nope)"));
    try testing.expectError(error.EvalFailed, engine.eval("(fbl.assets/ready? :nope)"));

    // Lazy request: pending until the engine steps it.
    _ = try engine.eval("(fbl.assets/request! :lazy {:kind :image :path \"lazy.png\"})");
    try testing.expect(try engine.evalBoolean("(= 5 ((fbl.assets/progress) :total))"));
    try testing.expect(!try engine.evalBoolean("(fbl.assets/ready? :lazy)"));
    try engine.runFrame(1.0 / 60.0);
    try testing.expect(try engine.evalBoolean("(fbl.assets/ready? :lazy)"));
    try testing.expect(try engine.evalBoolean("(int? (fbl.assets/get :lazy))"));
    try testing.expectError(error.EvalFailed, engine.eval(
        \\(fbl.assets/request! :lazy {:kind :image :path "again.png"})
    ));

    // Release unloads one handle and removes the job; clear drains the rest.
    try testing.expect(try engine.evalBoolean("(fbl.assets/release! :pic)"));
    try testing.expectEqual(@as(usize, 1), host.unloaded_images);
    try testing.expect(!try engine.evalBoolean("(fbl.assets/release! :pic)"));
    try testing.expect(try engine.evalBoolean("(nil? (fbl.assets/status :pic))"));
    _ = try engine.eval("(fbl.assets/clear!)");
    try testing.expect(try engine.evalBoolean("(= 0 ((fbl.assets/progress) :total))"));
    try testing.expectEqual(@as(usize, 2), host.unloaded_images);
    try testing.expectEqual(@as(usize, 1), host.gltf_unloads);
    try testing.expectEqual(@as(usize, 1), host.unloaded_fonts);

    _ = try engine.eval("(fbl.assets/request! :font2 {:kind :font :path \"font.ttf\" :size 20})");
    try engine.runFrame(1.0 / 60.0);
    try testing.expect(engine.ui.fontExists(@intFromFloat(j.janet_unwrap_number(try engine.eval("(fbl.assets/get :font2)")))));
    _ = try engine.eval("(fbl.assets/clear!)");
    try testing.expectEqual(@as(usize, 2), host.unloaded_fonts);
}

test "manifest and descriptor validation errors are atomic" {
    const engine = try @import("engine.zig").Engine.boot(.{ .repl = false });
    defer engine.shutdown();
    var host = TestHost{};
    engine.ui.setHooks(host.uiHooks());
    engine.assets.setLoader(host.assetLoader());

    try testing.expectError(error.EvalFailed, engine.eval("(fbl.assets/preload! [:a])"));
    try testing.expectError(error.EvalFailed, engine.eval(
        \\(fbl.assets/preload! {:ok {:kind :image :path "ok.png"} :bad {:kind :nope}})
    ));
    try testing.expect(try engine.evalBoolean("(= 0 ((fbl.assets/progress) :total))"));
    try testing.expectError(error.EvalFailed, engine.eval("(fbl.assets/preload! {:a {:kind :image}})"));
    try testing.expectError(error.EvalFailed, engine.eval("(fbl.assets/preload! {:a {:kind :shader :vertex \"x\"}})"));
    try testing.expectError(error.EvalFailed, engine.eval("(fbl.assets/preload! {:a {:kind :font :path \"f.ttf\" :size 0}})"));
    try testing.expectError(error.EvalFailed, engine.eval("(fbl.assets/preload! {:a {:kind :image :path \"x.png\" :blob 1}})"));
    try testing.expectError(error.EvalFailed, engine.eval(
        \\(fbl.assets/preload! {:dup {:kind :image :path "a.png"} "dup" {:kind :image :path "b.png"}})
    ));
    try testing.expect(try engine.evalBoolean("(= 0 ((fbl.assets/progress) :total))"));
    _ = try engine.eval("(fbl.assets/preload! {:a {:kind :image :path \"a.png\"}})");
    try testing.expectError(error.EvalFailed, engine.eval("(fbl.assets/preload! {:a {:kind :image :path \"b.png\"}})"));
    try testing.expectError(error.EvalFailed, engine.eval("(fbl.assets/request! :a {:kind :image :path \"b.png\"})"));
    try testing.expectError(error.EvalFailed, engine.eval("(fbl.assets/release!)"));
}
