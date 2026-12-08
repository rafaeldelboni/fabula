const std = @import("std");
const fbl = @import("fbl.zig");
const j = @import("janet_h.zig");
const jz = @import("jz.zig");
const render_assets = @import("render_assets.zig");
const gltf_nodes = @import("gltf_nodes.zig");

// The fbl.render asset cfuns (docs/protocol.md render/): load-gltf +
// gltf-nodes. The GPU half runs through the host loader hook; node data
// (names, transforms, Crocotile extras) parses engine-side and crosses
// to Janet as tables keyed by keywords.

var registered: ?*render_assets.State = null;

pub fn register(env: [*c]j.JanetTable, s: *render_assets.State) fbl.Error!void {
    registered = s;
    const mod = try fbl.module(env, "render");
    j.janet_def(
        mod,
        "load-gltf",
        j.janet_wrap_cfunction(&cfunLoad),
        "(fbl.render/load-gltf path)\n\nLoad a glTF/GLB asset and return an opaque mesh handle. Node data (names, transforms, glTF extras) is available through fbl.render/gltf-nodes. GPU resources release when the last entity using the mesh is destroyed.",
    );
    j.janet_def(
        mod,
        "gltf-nodes",
        j.janet_wrap_cfunction(&cfunNodes),
        "(fbl.render/gltf-nodes handle)\n\nNode tables for a loaded glTF: {:name :extras :pos :rot :scale} in file order (name/extras/pos/rot/scale are nil when the node omits them). extras is a table of the glTF node's custom properties (Crocotile objects export them).",
    );
    j.janet_def(
        mod,
        "anim-count",
        j.janet_wrap_cfunction(&cfunAnimCount),
        "(fbl.render/anim-count mesh-handle) -> n\n\nNumber of skinned glTF animations on the asset (0 when none).",
    );
    j.janet_def(
        mod,
        "anim-frame!",
        j.janet_wrap_cfunction(&cfunAnimFrame),
        "(fbl.render/anim-frame! mesh-handle anim frame)\n\nApply a skinned-asset animation pose; call per frame with your own counting value, the host wraps it modulo the animation's keyframe count. Unknown handles/animations raise. Poses are asset-scoped: one animated mesh entity per handle (share the pose deliberately or load the asset twice).",
    );
    j.janet_def(
        mod,
        "gen-mesh!",
        j.janet_wrap_cfunction(&cfunGenMesh),
        "(fbl.render/gen-mesh! spec color?)\n\nGenerate a primitive mesh from a spec -> a mesh handle (the same handle type load-gltf returns: lit, shadow-casting, attachable to :mesh entities). spec is a map {:kind :cube :size [w h d]} (kinds: :cube [w h d], :plane [w len res-x res-z], :sphere [radius rings slices], :cylinder [radius height slices]). Optional color [r g b] is the material albedo tint, floats 0-1 (default white).",
    );
    j.janet_def(
        mod,
        "bake!",
        j.janet_wrap_cfunction(&cfunBake),
        "(fbl.render/bake! instances)\n\nBake static geometry: instances is an array/tuple of {:mesh handle :pos [x y z]} (pos optional, default origin) and the result is ONE batched mesh handle, one mesh per material internally (a level's worth of repeated meshes in a handful of draw calls). Sources stay pinned until the baked handle releases. Static-only by design: the bake is an import-time data transform, not per-frame.",
    );
    j.janet_def(
        mod,
        "mesh-bounds",
        j.janet_wrap_cfunction(&cfunBounds),
        "(fbl.render/mesh-bounds handle)\n\nScene-space bounds of a loaded/generated/baked mesh handle: {:min [x y z] :max [x y z]} or nil when unavailable. Read-only helper for instance layouts and camera framing.",
    );
    // Re-merge so the merged prefix bindings see the cfuns just bound.
    try fbl.merge(env, "render");
}

pub fn clearRegistered(s: *render_assets.State) void {
    if (registered == s) registered = null;
}

var err_buf: [1024]u8 = undefined;
var msg_buf: [256]u8 = undefined;

fn cfunLoad(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 1);
    const st = registered orelse j.janet_panic("asset state not initialized");
    if (j.janet_checktype(argv[0], j.JANET_STRING) == 0 and
        j.janet_checktype(argv[0], j.JANET_SYMBOL) == 0)
    {
        j.janet_panic("fbl.render/load-gltf expects a path string");
    }
    const s = j.janet_to_string(argv[0]);
    const head = j.janet_string_head(s);
    const path = s[0..@intCast(head.*.length)];
    const handle = st.load(path) catch |err| switch (err) {
        error.LoadFailed, error.ParseFailed => {
            const msg = std.fmt.bufPrintZ(&err_buf, "fbl.render/load-gltf: cannot load {s}", .{path}) catch
                "fbl.render/load-gltf: cannot load asset";
            j.janet_panic(msg.ptr);
        },
        error.OutOfMemory => j.janet_panic("fbl.render/load-gltf: out of memory"),
        error.GenFailed => j.janet_panic("fbl.render/load-gltf: unreachable failure"),
    };
    return j.janet_wrap_integer(@intCast(handle));
}

fn cfunNodes(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 1);
    const st = registered orelse j.janet_panic("asset state not initialized");
    if (j.janet_checktype(argv[0], j.JANET_NUMBER) == 0)
        j.janet_panic("fbl.render/gltf-nodes expects a mesh handle");
    const id = j.janet_unwrap_number(argv[0]);
    if (!(id >= 1 and @floor(id) == id and id <= std.math.maxInt(u32)))
        j.janet_panic("fbl.render/gltf-nodes: unknown mesh handle");
    const doc = st.docOf(@intFromFloat(id)) orelse
        j.janet_panic("fbl.render/gltf-nodes: unknown mesh handle");

    // Top array rooted for the whole build; each node table is rooted
    // while being filled and unrooted once attached to the array.
    const out = j.janet_array(@as(i32, @intCast(doc.nodes.len)));
    const outv = j.janet_wrap_array(out);
    j.janet_gcroot(outv);
    for (doc.nodes) |node| {
        const tv = j.janet_wrap_table(j.janet_table(8));
        j.janet_gcroot(tv);
        j.janet_put(tv, j.janet_ckeywordv("name"), stringOrNull(node.name));
        j.janet_put(tv, j.janet_ckeywordv("pos"), tupleOrNull(node.translation));
        j.janet_put(tv, j.janet_ckeywordv("rot"), tupleOrNull(node.rotation));
        j.janet_put(tv, j.janet_ckeywordv("scale"), tupleOrNull(node.scale));
        j.janet_put(tv, j.janet_ckeywordv("extras"), extraOrNull(node.extras));
        j.janet_array_push(out, tv);
        _ = j.janet_gcunroot(tv);
    }
    _ = j.janet_gcunroot(outv);
    return outv;
}

// gen-mesh!: spec map + optional albedo color. The spec maps per
// kind to the engine's GenSpec (render_assets); all param counts are
// exact and validated here.
fn cfunGenMesh(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    if (argc < 1 or argc > 2) j.janet_panic("fbl.render/gen-mesh! expects a spec and an optional color");
    const st = registered orelse j.janet_panic("asset state not initialized");
    var spec = genSpecOf(argv[0]);
    if (argc == 2) {
        const c = readVecN(argv[1], 3, "gen-mesh!", "color");
        spec.color = .{ c[0], c[1], c[2] };
    }
    const handle = st.gen(spec) catch return genFail(st, spec);
    return j.janet_wrap_integer(@intCast(handle));
}

fn genFail(st: *render_assets.State, spec: render_assets.GenSpec) j.Janet {
    // GenFailed covers both "no host hook" and a failed GPU build; the
    // engine side has nothing more to say. Re-raise as a Janet panic.
    _ = st;
    var buf: [96]u8 = undefined;
    const kind = @tagName(spec.kind);
    const msg = std.fmt.bufPrintZ(&buf, "fbl.render/gen-mesh!: {s} generation failed (no host hook or GPU build failed)", .{kind}) catch
        @as([:0]const u8, "fbl.render/gen-mesh!: generation failed");
    j.janet_panic(msg.ptr);
}

var spec_buf: [32]u8 = undefined;

fn genSpecOf(v: j.Janet) render_assets.GenSpec {
    const is_dict = j.janet_checktype(v, j.JANET_TABLE) != 0 or
        j.janet_checktype(v, j.JANET_STRUCT) != 0;
    if (!is_dict)
        j.janet_panic("fbl.render/gen-mesh!: spec must be a map {:kind ... :size [...]}");
    const name = fbl.valueName(j.janet_get(v, j.janet_ckeywordv("kind"))) orelse
        j.janet_panic("fbl.render/gen-mesh!: :kind must be a keyword");
    var spec = render_assets.GenSpec{ .kind = undefined };
    const expect: usize = if (std.mem.eql(u8, name, "cube"))
        3
    else if (std.mem.eql(u8, name, "plane"))
        4
    else if (std.mem.eql(u8, name, "sphere"))
        3
    else if (std.mem.eql(u8, name, "cylinder"))
        3
    else {
        const msg = std.fmt.bufPrint(&spec_buf, "fbl.render/gen-mesh!: unknown kind :{s}", .{name}) catch
            "fbl.render/gen-mesh!: unknown kind";
        j.janet_panic(msg.ptr);
    };
    spec.kind = if (std.mem.eql(u8, name, "cube"))
        .cube
    else if (std.mem.eql(u8, name, "plane"))
        .plane
    else if (std.mem.eql(u8, name, "sphere"))
        .sphere
    else
        .cylinder;
    const size = j.janet_get(v, j.janet_ckeywordv("size"));
    const len = seqLen(size) orelse
        j.janet_panic("fbl.render/gen-mesh!: :size must be a number tuple");
    if (len != @as(i32, @intCast(expect))) {
        fbl.panicFmt(&msg_buf, "fbl.render/gen-mesh!: :{s} takes exactly {d} params", .{ name, expect });
    }
    var li: i32 = 0;
    while (li < len) : (li += 1) {
        spec.params[@intCast(li)] = numberAt(j.janet_get(size, j.janet_wrap_integer(li)), "gen-mesh!");
    }
    // Size-like params (dims, radius) must be positive; resolution
    // segments are free.
    const check: usize = switch (spec.kind) {
        .cube => 3,
        .plane => 2,
        else => 1,
    };
    for (0..check) |i| {
        if (spec.params[i] <= 0)
            j.janet_panic("fbl.render/gen-mesh!: spec params must be > 0");
    }
    return spec;
}

fn numberAt(v: j.Janet, comptime fname: []const u8) f32 {
    if (j.janet_checktype(v, j.JANET_NUMBER) == 0) {
        fbl.panicFmt(&msg_buf, "fbl.render/{s}: spec params must be numbers", .{fname});
    }
    return @floatCast(j.janet_unwrap_number(v));
}

fn cfunBake(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 1);
    const st = registered orelse j.janet_panic("asset state not initialized");
    const len = seqLen(argv[0]) orelse
        j.janet_panic("fbl.render/bake!: instances must be an array or tuple");
    if (len < 1) j.janet_panic("fbl.render/bake!: instances must not be empty");
    // Validated outside Janet GC pressure first, then the bake runs
    // over a host-owned slice.
    var i: i32 = 0;
    while (i < len) : (i += 1) {
        const item = j.janet_get(argv[0], j.janet_wrap_integer(i));
        const is_dict = j.janet_checktype(item, j.JANET_TABLE) != 0 or
            j.janet_checktype(item, j.JANET_STRUCT) != 0;
        if (!is_dict) j.janet_panic("fbl.render/bake!: each instance must be a table {:mesh :pos}");
        _ = readHandle(j.janet_get(item, j.janet_ckeywordv("mesh")), "bake!");
        const pos = j.janet_get(item, j.janet_ckeywordv("pos"));
        if (j.janet_checktype(pos, j.JANET_NIL) == 0) _ = readVecN(pos, 3, "bake!", ":pos");
    }
    const entries = fbl.allocator.alloc(render_assets.BakeEntry, @intCast(len)) catch
        j.janet_panic("fbl.render/bake!: out of memory");
    defer fbl.allocator.free(entries);
    i = 0;
    while (i < len) : (i += 1) {
        const item = j.janet_get(argv[0], j.janet_wrap_integer(i));
        const pos = j.janet_get(item, j.janet_ckeywordv("pos"));
        entries[@intCast(i)] = .{
            .handle = readHandle(j.janet_get(item, j.janet_ckeywordv("mesh")), "bake!"),
            .pos = if (j.janet_checktype(pos, j.JANET_NIL) == 0) vec3Of(pos) else .{ 0, 0, 0 },
        };
    }
    const handle = st.bake(entries) catch
        j.janet_panic("fbl.render/bake!: bake failed (no host hook or GPU build failed)");
    return j.janet_wrap_integer(@intCast(handle));
}

fn vec3Of(v: j.Janet) [3]f32 {
    const out = readVecN(v, 3, "bake!", ":pos");
    return out;
}

fn cfunBounds(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 1);
    const st = registered orelse j.janet_panic("asset state not initialized");
    if (!st.exists(readHandle(argv[0], "mesh-bounds")))
        j.janet_panic("fbl.render/mesh-bounds: unknown mesh handle");
    const b = st.boundsOf(readHandle(argv[0], "mesh-bounds")) orelse return j.janet_wrap_nil();
    const tv = j.janet_wrap_table(j.janet_table(4));
    j.janet_gcroot(tv);
    j.janet_put(tv, j.janet_ckeywordv("min"), minMaxTuple(b[0]));
    j.janet_put(tv, j.janet_ckeywordv("max"), minMaxTuple(b[1]));
    _ = j.janet_gcunroot(tv);
    return tv;
}

fn minMaxTuple(v: [3]f32) j.Janet {
    const tuple = j.janet_tuple_begin(3);
    inline for (0..3) |i| tuple[@intCast(i)] = j.janet_wrap_number(v[i]);
    return j.janet_wrap_tuple(j.janet_tuple_end(tuple));
}

fn cfunAnimCount(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 1);
    const st = registered orelse j.janet_panic("asset state not initialized");
    if (j.janet_checktype(argv[0], j.JANET_NUMBER) == 0)
        j.janet_panic("fbl.render/anim-count expects a mesh handle");
    const id = readHandle(argv[0], "anim-count");
    if (!st.exists(id)) j.janet_panic("fbl.render/anim-count: unknown mesh handle");
    const hooks = st.anims orelse return j.janet_wrap_integer(0);
    return j.janet_wrap_integer(hooks.count(hooks.ctx, id));
}

fn cfunAnimFrame(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 3);
    const st = registered orelse j.janet_panic("asset state not initialized");
    const id = readHandle(argv[0], "anim-frame!");
    if (!st.exists(id)) j.janet_panic("fbl.render/anim-frame!: unknown mesh handle");
    const anim = indexArg(argv[1], "anim");
    const frame = indexArg(argv[2], "frame");
    const hooks = st.anims orelse j.janet_panic("fbl.render/anim-frame!: no animations in this build (no host hook installed)");
    hooks.frame(hooks.ctx, id, anim, frame);
    return j.janet_wrap_nil();
}

fn indexArg(v: j.Janet, what: []const u8) c_int {
    if (j.janet_checktype(v, j.JANET_NUMBER) == 0) {
        fbl.panicFmt(&msg_buf, "fbl.render/anim-frame!: :{s} must be a non-negative integer", .{what});
    }
    const n = j.janet_unwrap_number(v);
    if (!(n >= 0 and @floor(n) == n))
        fbl.panicFmt(&msg_buf, "fbl.render/anim-frame!: :{s} must be a non-negative integer", .{what});
    return @intFromFloat(n);
}

fn readHandle(v: j.Janet, comptime fname: []const u8) u32 {
    if (j.janet_checktype(v, j.JANET_NUMBER) == 0)
        fbl.panicFmt(&msg_buf, "fbl.render/{s} expects a mesh handle", .{fname});
    const id = j.janet_unwrap_number(v);
    if (!(id >= 1 and @floor(id) == id and id <= std.math.maxInt(u32)))
        fbl.panicFmt(&msg_buf, "fbl.render/{s}: unknown mesh handle", .{fname});
    return @intFromFloat(id);
}

fn stringOrNull(s: ?[]const u8) j.Janet {
    const bytes = s orelse return j.janet_wrap_nil();
    // janet_string copies the arena-owned bytes into the GC heap.
    return j.janet_wrap_string(j.janet_string(bytes.ptr, @as(i32, @intCast(bytes.len))));
}

fn tupleOrNull(v: anytype) j.Janet {
    const vals = v orelse return j.janet_wrap_nil();
    // tuple_begin allocates once; fills never allocate, so no GC can
    // sweep between creation and return.
    const tuple = j.janet_tuple_begin(@as(i32, @intCast(vals.len)));
    inline for (0..vals.len) |i| tuple[@intCast(i)] = j.janet_wrap_number(vals[i]);
    return j.janet_wrap_tuple(j.janet_tuple_end(tuple));
}
// Json tree -> Janet (objects become tables keyed by keywords; arrays
// tuples; strings/numbers/bools direct). Child containers are built
// bottom-up, rooted at creation, unrooted once attached to the rooted
// parent.
fn extraOrNull(v: ?gltf_nodes.Json) j.Janet {
    const value = v orelse return j.janet_wrap_nil();
    return convert(value);
}

fn convert(v: gltf_nodes.Json) j.Janet {
    return switch (v) {
        .nil => j.janet_wrap_nil(),
        .boolean => |b| j.janet_wrap_boolean(@intFromBool(b)),
        .number => |n| j.janet_wrap_number(n),
        .string => |s| return j.janet_wrap_string(j.janet_string(s.ptr, @as(i32, @intCast(s.len)))),
        .array => |items| {
            const av = j.janet_wrap_array(j.janet_array(@as(i32, @intCast(items.len + 1))));
            j.janet_gcroot(av);
            for (items) |item| {
                const child = convert(item); // rooted while open
                j.janet_array_push(j.janet_unwrap_array(av), child);
                _ = j.janet_gcunroot(child);
            }
            _ = j.janet_gcunroot(av);
            return av;
        },
        .object => |members| {
            const tv = j.janet_wrap_table(j.janet_table(@as(i32, @intCast(members.len + 1))));
            j.janet_gcroot(tv);
            for (members) |m| {
                const child = convert(m.value); // rooted while open
                j.janet_put(tv, keywordOf(m.key), child);
                _ = j.janet_gcunroot(child);
            }
            _ = j.janet_gcunroot(tv);
            return tv;
        },
    };
}

fn convertString(s: []const u8) j.Janet {
    return j.janet_wrap_string(j.janet_string(s.ptr, @intCast(s.len)));
}

var key_buf: [256]u8 = undefined;

fn keywordOf(key: []const u8) j.Janet {
    // Keywords are interned (permanent), so no GC concern. Oversized
    // keys go through a heap copy with an explicit lifetime.
    if (key.len < key_buf.len) {
        // janet_ckeywordv wants NUL-terminated bytes; copy without
        // keeping the allocation alive past the call.
        const z = std.fmt.bufPrintZ(&key_buf, "{s}", .{key}) catch return j.janet_wrap_nil();
        return j.janet_ckeywordv(z.ptr);
    }
    const owned = fbl.allocator.dupeZ(u8, key) catch return j.janet_wrap_nil();
    defer fbl.allocator.free(owned);
    return j.janet_ckeywordv(owned.ptr);
}

test "asset cfuns load the fixture and expose nodes" {
    const engine = try @import("engine.zig").Engine.boot(.{});
    defer engine.shutdown();
    const count = try engine.eval(
        "(length (fbl.render/gltf-nodes (fbl.render/load-gltf \"assets/test/croctile/waterfallGuide18.gltf\")))",
    );
    try std.testing.expectEqual(@as(c_int, 33), j.janet_unwrap_integer(count));

    // A named node carries its extras table; access is keyword-keyed.
    const extras = try engine.eval(
        \\((fn [ns]
        \\    (first (filter |(not (nil? ($ :extras))) ns)))
        \\  (fbl.render/gltf-nodes (fbl.render/load-gltf "assets/test/croctile/waterfallGuide18.gltf")))
    );
    try std.testing.expect(j.janet_checktype(extras, j.JANET_TABLE) != 0);

    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/load-gltf \"examples/missing.gltf\")"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/gltf-nodes 999)"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/load-gltf)"));
}

test "anim cfuns forward to the host hooks, validate handles" {
    const engine = try @import("engine.zig").Engine.boot(.{});
    defer engine.shutdown();
    const st = engine.assets;

    // No hooks: anim-count is 0 and anim-frame! raises.
    _ = try st.load("assets/test/croctile/waterfallGuide18.gltf");
    const none = try engine.eval("(fbl.render/anim-count 1)");
    try std.testing.expectEqual(@as(c_int, 0), j.janet_unwrap_integer(none));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/anim-frame! 1 0 3)"));

    // Hook-backed handle: count returns the hook's value; frame passes
    // (handle, anim, frame) through.
    const H = struct {
        var last: [3]c_int = .{ 0, 0, 0 };
        fn count(_: *anyopaque, h: u32) callconv(.c) c_int {
            return if (h == 2) 1 else 0;
        }
        fn frame(_: *anyopaque, h: u32, a: c_int, f: c_int) callconv(.c) void {
            last = .{ @intCast(h), a, f };
        }
    };
    st.setAnimHooks(.{ .ctx = @ptrCast(st), .count = H.count, .frame = H.frame });
    _ = try st.load("assets/test/croctile/waterfallGuide18.gltf"); // handle 2 exists
    const n = try engine.eval("(fbl.render/anim-count 2)");
    try std.testing.expectEqual(@as(c_int, 1), j.janet_unwrap_integer(n));
    _ = try engine.eval("(fbl.render/anim-frame! 2 0 7)");
    try std.testing.expectEqual(@as(c_int, 2), H.last[0]);
    try std.testing.expectEqual(@as(c_int, 0), H.last[1]);
    try std.testing.expectEqual(@as(c_int, 7), H.last[2]);

    // Unknown handles and bad indices raise without touching the hook.
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/anim-count 99)"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/anim-frame! 99 0 3)"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/anim-frame! 2 -1 3)"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/anim-frame! 2 0 1.5)"));
}

test "gen-mesh! validates specs and forwards to the hook" {
    const engine = try @import("engine.zig").Engine.boot(.{});
    defer engine.shutdown();
    const st = engine.assets;

    const H = struct {
        var last: ?render_assets.GenSpec = null;
        fn gen(_: *anyopaque, handle: u32, spec: render_assets.GenSpec) bool {
            last = spec;
            _ = handle;
            return true;
        }
    };
    st.setGenHooks(.{ .ctx = @ptrCast(st), .gen = H.gen });

    const h = try engine.eval("(fbl.render/gen-mesh! {:kind :cube :size [2 1 2]} [0 0.5 1])");
    const handle: u32 = @intFromFloat(j.janet_unwrap_number(h));
    try std.testing.expect(st.exists(handle));
    const spec = H.last.?;
    try std.testing.expectEqual(render_assets.GenKind.cube, spec.kind);
    try std.testing.expectEqual(@as(f32, 2), spec.params[0]);
    try std.testing.expectEqual(@as(f32, 0.5), spec.color[1]);

    // Defaults: white color; sphere/plane/cylinder kinds parse.
    _ = try engine.eval("(fbl.render/gen-mesh! {:kind :sphere :size [1 16 16]})");
    try std.testing.expectEqual(render_assets.GenKind.sphere, H.last.?.kind);
    try std.testing.expectEqual([3]f32{ 1, 1, 1 }, H.last.?.color);
    _ = try engine.eval("(fbl.render/gen-mesh! {:kind :plane :size [30 30 1 1]})");
    try std.testing.expectEqual(render_assets.GenKind.plane, H.last.?.kind);

    // Errors: non-map spec, bad kind, size arity, negative sizes, bad
    // color arity.
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/gen-mesh! [:cube 1 1 1])"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/gen-mesh! {:kind :blob :size [1 1 1]})"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/gen-mesh! {:kind :cube :size [1 1]})"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/gen-mesh! {:kind :cube :size [-1 1 1]})"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/gen-mesh! {:kind :cube :size [1 1 1]} 3)"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/gen-mesh! {:kind :cube :size [1 1 1]} [1 2 3 4])"));
    // gltf-nodes of a generated handle is an empty node list.
    const count = try engine.eval("(length (fbl.render/gltf-nodes (fbl.render/gen-mesh! {:kind :cube :size [1 1 1]})))");
    try std.testing.expectEqual(@as(c_int, 0), j.janet_unwrap_integer(count));
}

test "bake! validates entries and forwards to the hook" {
    const engine = try @import("engine.zig").Engine.boot(.{});
    defer engine.shutdown();
    const st = engine.assets;

    const H = struct {
        var got_entries: [2]render_assets.BakeEntry = undefined;
        var got_n: usize = 0;
        var got_handle: u32 = 0;
        fn bake(_: *anyopaque, out_handle: u32, entries: []const render_assets.BakeEntry) bool {
            got_handle = out_handle;
            got_n = entries.len;
            for (entries, 0..) |e, i| {
                if (i < got_entries.len) got_entries[i] = e;
            }
            return true;
        }
    };
    st.setBakeHooks(.{ .ctx = @ptrCast(st), .bake = H.bake });

    const src = try st.load("assets/test/croctile/waterfallGuide18.gltf");
    var buf: [128]u8 = undefined;
    const script = std.fmt.bufPrintZ(
        &buf,
        "(fbl.render/bake! [{{:mesh {d} :pos [5 0 0]}} {{:mesh {d}}}])",
        .{ src, src },
    ) catch unreachable;
    const baked_v = try engine.eval(script);
    const baked: u32 = @intFromFloat(j.janet_unwrap_number(baked_v));
    try std.testing.expect(st.exists(baked));
    try std.testing.expectEqual(@as(u32, 2), H.got_handle);
    try std.testing.expectEqual(@as(usize, 2), H.got_n);
    try std.testing.expectEqual([3]f32{ 5, 0, 0 }, H.got_entries[0].pos);
    try std.testing.expectEqual([3]f32{ 0, 0, 0 }, H.got_entries[1].pos);

    // The baked handle pins the source: destroying nothing here, but
    // the engine store must hold both.
    try std.testing.expectEqual(@as(usize, 2), st.entries.count());

    // Errors: empty list, non-table instance, unknown handle, bad pos.
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/bake! [])"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/bake! [5])"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/bake! [{:mesh 999}])"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/bake! [{:mesh 1 :pos [1 2]}])"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/bake!)"));
}

test "mesh-bounds returns the loader hook's cube or nil" {
    const engine = try @import("engine.zig").Engine.boot(.{});
    defer engine.shutdown();
    const st = engine.assets;
    const H = struct {
        fn load(_: *anyopaque, _: u32, _: [:0]const u8) bool {
            return true;
        }
        fn unload(_: *anyopaque, _: u32) void {}
        fn bounds(_: *anyopaque, handle: u32) ?[2][3]f32 {
            return if (handle == 1) .{ .{ -5, -0.5, -5 }, .{ 5, 0.5, 5 } } else null;
        }
    };
    st.setLoader(.{ .ctx = @ptrCast(st), .load = H.load, .unload = H.unload, .bounds = H.bounds });
    _ = try st.load("assets/test/croctile/waterfallGuide18.gltf");

    const b = try engine.eval("(fbl.render/mesh-bounds 1)");
    const minv = j.janet_get(b, j.janet_ckeywordv("min"));
    try std.testing.expectEqual(@as(f64, -0.5), j.janet_unwrap_number(j.janet_get(minv, j.janet_wrap_integer(1))));
    // Handle without bounds: nil.
    _ = try st.load("assets/test/croctile/waterfallGuide18.gltf");
    const none = try engine.eval("(fbl.render/mesh-bounds 2)");
    try std.testing.expect(j.janet_checktype(none, j.JANET_NIL) != 0);
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/mesh-bounds 999)"));
}

fn seqLen(v: j.Janet) ?i32 {
    if (j.janet_checktype(v, j.JANET_TUPLE) != 0 or j.janet_checktype(v, j.JANET_ARRAY) != 0)
        return j.janet_length(v);
    return null;
}

fn readVecN(v: j.Janet, comptime n: usize, comptime fname: []const u8, comptime what: []const u8) [n]f32 {
    const len = seqLen(v) orelse
        fbl.panicFmt(&msg_buf, "fbl.render/{s}: {s} must be a number tuple", .{ fname, what });
    if (len != @as(i32, n)) {
        fbl.panicFmt(&msg_buf, "fbl.render/{s}: {s} must have {d} numbers", .{ fname, what, n });
    }
    var out: [n]f32 = undefined;
    inline for (0..n) |i| {
        const item = j.janet_get(v, j.janet_wrap_integer(@intCast(i)));
        if (j.janet_checktype(item, j.JANET_NUMBER) == 0) {
            fbl.panicFmt(&msg_buf, "fbl.render/{s}: {s} entries must be numbers", .{ fname, what });
        }
        out[i] = @floatCast(j.janet_unwrap_number(item));
    }
    return out;
}
