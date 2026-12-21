const std = @import("std");
const fbl = @import("fbl.zig");
const j = @import("janet_h.zig");
const jz = @import("jz.zig");
const render_assets = @import("render_assets.zig");
const gltf_nodes = @import("gltf_nodes.zig");
const rm = @import("raymath");

// The fbl.render asset cfuns (docs/protocol.md render/): load-gltf +
// gltf-nodes. The GPU half runs through the host loader hook; node data
// (names, transforms, glTF extras) parses engine-side and crosses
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
        "(fbl.render/gltf-nodes handle)\n\nReturn node tables in file order. :pos, :rot and :scale are local. :parent and :children are zero-based node indices. :active marks the default scene. :world-pos, :world-rot, :world-scale and :world-matrix describe world transforms. :mesh is a geometry reference for a mesh node, :bounds holds its local [min max], and :light carries KHR_lights_punctual data. :extras contains the node's custom properties.",
    );
    j.janet_def(mod, "load-cubicmap!", j.janet_wrap_cfunction(&cfunLoadCubicmap), "(fbl.render/load-cubicmap! image atlas size)\n\nBuild a textured mesh from a black and white image with cell size [w h d]. Returns {:mesh handle :width w :height h :cells bytes}. Cells are row-major bytes, 1 for walls and 0 for passages.");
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
        "(fbl.render/anim-frame! mesh-handle anim frame)\n\nApply a skinned-asset animation pose. Fractional frames blend adjacent poses. The host wraps the frame at the animation's keyframe count.",
    );
    j.janet_def(mod, "anim-play!", j.janet_wrap_cfunction(&cfunAnimPlay), "(fbl.render/anim-play! handle anim loop?)\n\nPlay a clip using its authored duration. Pass true to loop. A one-shot clip holds its final pose.");
    j.janet_def(mod, "anim-events!", j.janet_wrap_cfunction(&cfunAnimEvents), "(fbl.render/anim-events! handle anim events)\n\nRegister animation event markers for a clip. events is an array or tuple of maps {:time seconds :name keyword}. Pass an empty sequence to clear. Events fire during per-entity playback from fbl.ent/anim-play! when playback crosses their time.");
    j.janet_def(mod, "morph-count", j.janet_wrap_cfunction(&cfunMorphCount), "(fbl.render/morph-count handle) -> n\n\nNumber of glTF morph targets on the asset (0 when none). Controls the weight count for fbl.ent/anim-weights!.");
    j.janet_def(
        mod,
        "gen-mesh!",
        j.janet_wrap_cfunction(&cfunGenMesh),
        "(fbl.render/gen-mesh! spec color?)\n\nGenerate a primitive mesh from a spec -> a mesh handle (the same handle type load-gltf returns: lit, shadow-casting, attachable to :mesh entities). spec is a map {:kind :cube :size [w h d]} (kinds: :cube [w h d], :plane [w len res-x res-z], :sphere [radius rings slices], :cylinder [radius height slices]). Optional :texture is an image path applied to the albedo and freed with the mesh. Optional color [r g b] tints the albedo, floats 0-1 (default white).",
    );
    j.janet_def(
        mod,
        "bake!",
        j.janet_wrap_cfunction(&cfunBake),
        "(fbl.render/bake! instances)\n\nBake static geometry from maps {:mesh handle :node index :pos [x y z]}. :node selects one glTF node and :pos offsets the source. Both are optional. Returns one batched mesh handle; sources stay pinned until it releases.",
    );
    j.janet_def(
        mod,
        "mesh-new!",
        j.janet_wrap_cfunction(&cfunMeshNew),
        "(fbl.render/mesh-new! props) -> mesh handle\n\nCreate a runtime mesh from script data. props: :verts flat XYZ numbers (required, up to 65535 vertices), :tris flat triangle indices (optional; consecutive triangles when omitted), :normals flat XYZ numbers (computed when omitted), :uvs flat UV numbers, :colors flat RGBA bytes 0-255, :color [r g b] albedo tint floats 0-1, :texture image path. Attach the handle to an entity :mesh or update it with fbl.render/mesh-update!.",
    );
    j.janet_def(
        mod,
        "mesh-update!",
        j.janet_wrap_cfunction(&cfunMeshUpdate),
        "(fbl.render/mesh-update! handle props)\n\nReplace a runtime mesh's geometry in place. props uses the geometry keys of mesh-new! (:verts required, :tris, :normals, :uvs, :colors) plus optional :color. Vertices and indices counts may change. The handle stays valid for entities using it.",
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
            const msg = std.mem.printSentinel(&err_buf, "fbl.render/load-gltf: cannot load {s}", .{path}, 0) catch
                "fbl.render/load-gltf: cannot load asset";
            j.janet_panic(msg.ptr);
        },
        error.OutOfMemory => j.janet_panic("fbl.render/load-gltf: out of memory"),
        error.GenFailed => j.janet_panic("fbl.render/load-gltf: unreachable failure"),
    };
    return j.janet_wrap_integer(@intCast(handle));
}

fn cfunLoadCubicmap(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 3);
    const st = registered orelse j.janet_panic("asset state not initialized");
    const image = cubicmapPath(argv[0]);
    const atlas = cubicmapPath(argv[1]);
    const size = readVecN(argv[2], 3, "load-cubicmap!", "size");
    const handle, const map = st.loadCubicmap(image, atlas, size) catch |err| switch (err) {
        error.LoadFailed => j.janet_panic("fbl.render/load-cubicmap!: cannot load map or atlas"),
        error.ParseFailed => j.janet_panic("fbl.render/load-cubicmap!: map must use opaque black and white pixels and have at most 65536 cells"),
        error.GenFailed => j.janet_panic("fbl.render/load-cubicmap!: invalid mesh size or mesh generation failed"),
        error.OutOfMemory => j.janet_panic("fbl.render/load-cubicmap!: out of memory"),
    };
    defer st.allocator.free(map.cells);
    const tbl = j.janet_table(4);
    const result = j.janet_wrap_table(tbl);
    j.janet_gcroot(result);
    j.janet_table_put(tbl, j.janet_ckeywordv("mesh"), j.janet_wrap_number(@floatFromInt(handle)));
    j.janet_table_put(tbl, j.janet_ckeywordv("width"), j.janet_wrap_integer(map.width));
    j.janet_table_put(tbl, j.janet_ckeywordv("height"), j.janet_wrap_integer(map.height));
    j.janet_table_put(tbl, j.janet_ckeywordv("cells"), j.janet_stringv(map.cells.ptr, @as(i32, @intCast(map.cells.len))));
    _ = j.janet_gcunroot(result);
    return result;
}

fn cubicmapPath(value: j.Janet) [:0]const u8 {
    const path = j.janet_getstring(&value, 0);
    const bytes = path[0..@intCast(j.janet_string_head(path).*.length)];
    if (bytes.len == 0 or std.mem.indexOfScalar(u8, bytes, 0) != null)
        j.janet_panic("fbl.render/load-cubicmap!: expected a nonempty asset path");
    return path[0..bytes.len :0];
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
    for (doc.nodes, 0..) |node, index| {
        const tv = j.janet_wrap_table(j.janet_table(16));
        j.janet_gcroot(tv);
        j.janet_put(tv, j.janet_ckeywordv("name"), stringOrNull(node.name));
        j.janet_put(tv, j.janet_ckeywordv("pos"), tupleOrNull(node.translation));
        j.janet_put(tv, j.janet_ckeywordv("rot"), tupleOrNull(node.rotation));
        j.janet_put(tv, j.janet_ckeywordv("scale"), tupleOrNull(node.scale));
        j.janet_put(tv, j.janet_ckeywordv("extras"), extraOrNull(node.extras));
        j.janet_put(tv, j.janet_ckeywordv("parent"), if (node.parent) |parent| j.janet_wrap_integer(@intCast(parent)) else j.janet_wrap_nil());
        const children = j.janet_tuple_begin(@intCast(node.children.len));
        for (node.children, 0..) |child, i| children[i] = j.janet_wrap_integer(@intCast(child));
        j.janet_put(tv, j.janet_ckeywordv("children"), j.janet_wrap_tuple(j.janet_tuple_end(children)));
        j.janet_put(tv, j.janet_ckeywordv("active"), j.janet_wrap_boolean(@intFromBool(node.active)));
        const world = gltf_nodes.decompose(node.world);
        j.janet_put(tv, j.janet_ckeywordv("world-pos"), tupleOf(world.pos));
        j.janet_put(tv, j.janet_ckeywordv("world-rot"), tupleOf(world.rot));
        j.janet_put(tv, j.janet_ckeywordv("world-scale"), tupleOf(world.scale));
        j.janet_put(tv, j.janet_ckeywordv("world-matrix"), tupleOf(rm.MatrixToFloatV(node.world).v));
        if (node.primitive_count > 0) {
            const mesh = j.janet_wrap_table(j.janet_table(2));
            j.janet_put(tv, j.janet_ckeywordv("mesh"), mesh);
            j.janet_put(mesh, j.janet_ckeywordv("mesh"), argv[0]);
            j.janet_put(mesh, j.janet_ckeywordv("node"), j.janet_wrap_integer(@intCast(index)));
        }
        if (node.bounds) |bounds| {
            const lower = tupleOf(bounds[0]);
            j.janet_gcroot(lower);
            const upper = tupleOf(bounds[1]);
            j.janet_gcroot(upper);
            const pair = j.janet_tuple_begin(2);
            pair[0] = lower;
            pair[1] = upper;
            j.janet_put(tv, j.janet_ckeywordv("bounds"), j.janet_wrap_tuple(j.janet_tuple_end(pair)));
            _ = j.janet_gcunroot(upper);
            _ = j.janet_gcunroot(lower);
        }
        j.janet_put(tv, j.janet_ckeywordv("light"), extraOrNull(node.light));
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
    if (!spec.valid()) j.janet_panic("fbl.render/gen-mesh!: invalid dimensions, resolution or color");
    const handle = st.gen(spec) catch return genFail(spec);
    return j.janet_wrap_integer(@intCast(handle));
}

fn genFail(spec: render_assets.GenSpec) j.Janet {
    // GenFailed covers both "no host hook" and a failed GPU build; the
    // engine side has nothing more to say. Re-raise as a Janet panic.
    var buf: [96]u8 = undefined;
    const kind = @tagName(spec.kind);
    const msg = std.mem.printSentinel(&buf, "fbl.render/gen-mesh!: {s} generation failed (no host hook or GPU build failed)", .{kind}, 0) catch
        @as([:0]const u8, "fbl.render/gen-mesh!: generation failed");
    j.janet_panic(msg.ptr);
}

fn genSpecOf(v: j.Janet) render_assets.GenSpec {
    const is_dict = j.janet_checktype(v, j.JANET_TABLE) != 0 or
        j.janet_checktype(v, j.JANET_STRUCT) != 0;
    if (!is_dict)
        j.janet_panic("fbl.render/gen-mesh!: spec must be a map {:kind ... :size [...]}");
    const name = fbl.valueName(j.janet_get(v, j.janet_ckeywordv("kind"))) orelse
        j.janet_panic("fbl.render/gen-mesh!: :kind must be a keyword");
    var spec = render_assets.GenSpec{ .kind = undefined };
    const texture = j.janet_get(v, j.janet_ckeywordv("texture"));
    if (j.janet_checktype(texture, j.JANET_NIL) == 0) {
        if (j.janet_checktype(texture, j.JANET_STRING) == 0)
            j.janet_panic("fbl.render/gen-mesh!: :texture must be a path string");
        const path = j.janet_getstring(&texture, 0);
        const bytes = path[0..@intCast(j.janet_string_head(path).*.length)];
        if (bytes.len == 0 or std.mem.indexOfScalar(u8, bytes, 0) != null)
            j.janet_panic("fbl.render/gen-mesh!: :texture must be a nonempty path");
        spec.texture = path[0..bytes.len :0];
    }
    const expect: usize = if (std.mem.eql(u8, name, "cube"))
        3
    else if (std.mem.eql(u8, name, "plane"))
        4
    else if (std.mem.eql(u8, name, "sphere"))
        3
    else if (std.mem.eql(u8, name, "cylinder"))
        3
    else {
        fbl.panicFmt(&msg_buf, "fbl.render/gen-mesh!: unknown kind :{s}", .{name});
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
    return spec;
}

fn numberAt(v: j.Janet, comptime fname: []const u8) f32 {
    return fbl.finiteFloat(v) orelse
        fbl.panicFmt(&msg_buf, "fbl.render/{s}: expected a finite number", .{fname});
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
        const ref = meshRef(item) orelse j.janet_panic("fbl.render/bake!: invalid mesh reference");
        if (ref.node) |node| _ = st.primitiveRange(ref.handle, node) catch j.janet_panic("fbl.render/bake!: invalid glTF mesh node");
        const pos = j.janet_get(item, j.janet_ckeywordv("pos"));
        if (j.janet_checktype(pos, j.JANET_NIL) == 0) _ = readVecN(pos, 3, "bake!", ":pos");
    }
    const handle = bake: {
        const entries = fbl.allocator.alloc(render_assets.BakeEntry, @intCast(len)) catch
            j.janet_panic("fbl.render/bake!: out of memory");
        defer fbl.allocator.free(entries);
        for (entries, 0..) |*entry, index| {
            const item = j.janet_get(argv[0], j.janet_wrap_integer(@intCast(index)));
            const pos = j.janet_get(item, j.janet_ckeywordv("pos"));
            const ref = meshRef(item).?;
            entry.* = .{
                .handle = ref.handle,
                .primitives = if (ref.node) |node| st.primitiveRange(ref.handle, node) catch unreachable else null,
                .pos = if (j.janet_checktype(pos, j.JANET_NIL) == 0) vec3Of(pos) else .{ 0, 0, 0 },
            };
        }
        break :bake st.bake(entries);
    } catch
        j.janet_panic("fbl.render/bake!: bake failed (no host hook or GPU build failed)");
    return j.janet_wrap_integer(@intCast(handle));
}

const ParsedMesh = struct {
    vertices: []f32 = &.{},
    texcoords: ?[]f32 = null,
    normals: ?[]f32 = null,
    colors: ?[]u8 = null,
    indices: ?[]u16 = null,
    color: [3]f32 = .{ 1, 1, 1 },
    texture: ?[:0]const u8 = null,
    allocator: std.mem.Allocator,

    fn deinit(self: *ParsedMesh) void {
        free(self.allocator, self.vertices);
        if (self.texcoords) |v| free(self.allocator, v);
        if (self.normals) |v| free(self.allocator, v);
        if (self.colors) |v| free(self.allocator, v);
        if (self.indices) |v| free(self.allocator, v);
    }

    fn data(self: *const ParsedMesh) render_assets.MeshData {
        return .{
            .vertices = self.vertices,
            .texcoords = self.texcoords,
            .normals = self.normals,
            .colors = self.colors,
            .indices = self.indices,
            .color = self.color,
            .texture = self.texture,
        };
    }
};

fn free(allocator: std.mem.Allocator, slice: anytype) void {
    allocator.free(slice);
}

fn numberSeq(v: j.Janet, fname: []const u8, what: []const u8, allocator: std.mem.Allocator) ![]f32 {
    const len = seqLen(v) orelse {
        fbl.panicFmt(&msg_buf, "fbl.render/{s}: {s} must be an array or tuple of numbers", .{ fname, what });
    };
    if (len <= 0) fbl.panicFmt(&msg_buf, "fbl.render/{s}: {s} must not be empty", .{ fname, what });
    const out = try allocator.alloc(f32, @intCast(len));
    errdefer allocator.free(out);
    var i: i32 = 0;
    while (i < len) : (i += 1) {
        const item = j.janet_get(v, j.janet_wrap_integer(i));
        if (j.janet_checktype(item, j.JANET_NUMBER) == 0)
            fbl.panicFmt(&msg_buf, "fbl.render/{s}: {s} entries must be numbers", .{ fname, what });
        const raw = j.janet_unwrap_number(item);
        const f: f32 = @floatCast(raw);
        if (!std.math.isFinite(f))
            fbl.panicFmt(&msg_buf, "fbl.render/{s}: {s} entries must be finite", .{ fname, what });
        out[@intCast(i)] = f;
    }
    return out;
}

fn indexSeq(v: j.Janet, fname: []const u8, what: []const u8, allocator: std.mem.Allocator) ![]u16 {
    const len = seqLen(v) orelse {
        fbl.panicFmt(&msg_buf, "fbl.render/{s}: {s} must be an array or tuple of indices", .{ fname, what });
    };
    if (len <= 0 or @rem(len, 3) != 0)
        fbl.panicFmt(&msg_buf, "fbl.render/{s}: {s} needs a non-empty multiple of 3 indices", .{ fname, what });
    const out = try allocator.alloc(u16, @intCast(len));
    errdefer allocator.free(out);
    var i: i32 = 0;
    while (i < len) : (i += 1) {
        const item = j.janet_get(v, j.janet_wrap_integer(i));
        const n = fbl.finiteFloat(item) orelse
            fbl.panicFmt(&msg_buf, "fbl.render/{s}: {s} entries must be finite numbers", .{ fname, what });
        if (n < 0 or @floor(n) != n or n > std.math.maxInt(u16))
            fbl.panicFmt(&msg_buf, "fbl.render/{s}: {s} entries must be integers in 0..65535", .{ fname, what });
        out[@intCast(i)] = @intFromFloat(n);
    }
    return out;
}

fn byteSeq(v: j.Janet, fname: []const u8, what: []const u8, allocator: std.mem.Allocator) ![]u8 {
    if (j.janet_checktype(v, j.JANET_STRING) != 0) {
        const s = j.janet_unwrap_string(v);
        const bytes = s[0..@intCast(j.janet_string_head(s).*.length)];
        if (bytes.len == 0) fbl.panicFmt(&msg_buf, "fbl.render/{s}: {s} must not be empty", .{ fname, what });
        return allocator.dupe(u8, bytes);
    }
    const len = seqLen(v) orelse {
        fbl.panicFmt(&msg_buf, "fbl.render/{s}: {s} must be a byte string or number sequence", .{ fname, what });
    };
    if (len <= 0) fbl.panicFmt(&msg_buf, "fbl.render/{s}: {s} must not be empty", .{ fname, what });
    const out = try allocator.alloc(u8, @intCast(len));
    errdefer allocator.free(out);
    var i: i32 = 0;
    while (i < len) : (i += 1) {
        const item = j.janet_get(v, j.janet_wrap_integer(i));
        const n = fbl.finiteFloat(item) orelse
            fbl.panicFmt(&msg_buf, "fbl.render/{s}: {s} entries must be finite numbers", .{ fname, what });
        if (n < 0 or n > 255) fbl.panicFmt(&msg_buf, "fbl.render/{s}: {s} entries must be in 0..255", .{ fname, what });
        out[@intCast(i)] = @intFromFloat(n);
    }
    return out;
}

fn parseMeshProps(props: j.Janet, allow_texture: bool, fname: []const u8) ParsedMesh {
    if (!fbl.isMap(props)) fbl.panicFmt(&msg_buf, "fbl.render/{s}: props must be a table or struct", .{fname});
    var out = ParsedMesh{ .allocator = fbl.allocator };
    errdefer out.deinit();
    var seen_verts = false;
    var key = j.janet_wrap_nil();
    while (true) {
        key = j.janet_next(props, key);
        if (j.janet_checktype(key, j.JANET_NIL) != 0) break;
        const name = fbl.valueName(key) orelse
            fbl.panicFmt(&msg_buf, "fbl.render/{s}: prop keys must be keywords or symbols", .{fname});
        const value = j.janet_get(props, key);
        if (std.mem.eql(u8, name, "verts")) {
            out.vertices = numberSeq(value, fname, ":verts", out.allocator) catch
                j.janet_panic("fbl.render/mesh: out of memory");
            seen_verts = true;
        } else if (std.mem.eql(u8, name, "tris")) {
            out.indices = indexSeq(value, fname, ":tris", out.allocator) catch
                j.janet_panic("fbl.render/mesh: out of memory");
        } else if (std.mem.eql(u8, name, "normals")) {
            out.normals = numberSeq(value, fname, ":normals", out.allocator) catch
                j.janet_panic("fbl.render/mesh: out of memory");
        } else if (std.mem.eql(u8, name, "uvs")) {
            out.texcoords = numberSeq(value, fname, ":uvs", out.allocator) catch
                j.janet_panic("fbl.render/mesh: out of memory");
        } else if (std.mem.eql(u8, name, "colors")) {
            out.colors = byteSeq(value, fname, ":colors", out.allocator) catch
                j.janet_panic("fbl.render/mesh: out of memory");
        } else if (std.mem.eql(u8, name, "color")) {
            out.color = vec3Of(value);
        } else if (std.mem.eql(u8, name, "texture")) {
            if (!allow_texture)
                fbl.panicFmt(&msg_buf, "fbl.render/{s}: :texture is only accepted by mesh-new!", .{fname});
            const path = fbl.valueName(value) orelse
                fbl.panicFmt(&msg_buf, "fbl.render/{s}: :texture must be a path string", .{fname});
            if (path.len == 0 or std.mem.indexOfScalar(u8, path, 0) != null)
                fbl.panicFmt(&msg_buf, "fbl.render/{s}: :texture must be a nonempty path", .{fname});
            const z = std.mem.concatWithSentinel(fbl.allocator, u8, &.{path}, 0) catch
                j.janet_panic("fbl.render/mesh: out of memory");
            // The path is copied into the hook-owned mesh; free after the call.
            out.texture = z;
        } else {
            fbl.panicFmt(&msg_buf, "fbl.render/{s}: unknown mesh key :{s}", .{ fname, name });
        }
    }
    if (!seen_verts) fbl.panicFmt(&msg_buf, "fbl.render/{s}: :verts is required", .{fname});
    if (out.vertices.len % 3 != 0)
        fbl.panicFmt(&msg_buf, "fbl.render/{s}: :verts length must be a multiple of 3", .{fname});
    const v = out.vertices.len / 3;
    if (v > std.math.maxInt(u16))
        fbl.panicFmt(&msg_buf, "fbl.render/{s}: :verts supports at most 65535 vertices", .{fname});
    if (out.indices == null and (v < 3 or v % 3 != 0))
        fbl.panicFmt(&msg_buf, "fbl.render/{s}: non-indexed meshes need a multiple of 3 vertices", .{fname});
    if (out.indices) |indices| {
        for (indices) |idx| {
            if (idx >= v) fbl.panicFmt(&msg_buf, "fbl.render/{s}: :tris index out of range", .{fname});
        }
    }
    if (out.normals) |normals| {
        if (normals.len != v * 3)
            fbl.panicFmt(&msg_buf, "fbl.render/{s}: :normals must match the vertex count", .{fname});
    } else {
        out.normals = render_assets.computeNormals(out.allocator, out.vertices, out.indices) catch
            j.janet_panic("fbl.render/mesh: out of memory computing normals");
    }
    if (out.texcoords) |uvs| {
        if (uvs.len != v * 2)
            fbl.panicFmt(&msg_buf, "fbl.render/{s}: :uvs must match the vertex count", .{fname});
    }
    if (out.colors) |colors| {
        if (colors.len != v * 4)
            fbl.panicFmt(&msg_buf, "fbl.render/{s}: :colors must have 4 bytes per vertex", .{fname});
    }
    return out;
}

fn freeParsedMeshTexture(parsed: *ParsedMesh) void {
    if (parsed.texture) |path| {
        const owned = @constCast(path);
        fbl.allocator.free(owned[0..path.len :0]);
        parsed.texture = null;
    }
}

fn cfunMeshNew(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 1);
    const st = registered orelse j.janet_panic("asset state not initialized");
    var parsed = parseMeshProps(argv[0], true, "mesh-new!");
    defer {
        freeParsedMeshTexture(&parsed);
        parsed.deinit();
    }
    const handle = st.newMesh(parsed.data()) catch |err| switch (err) {
        error.MeshUnavailable => j.janet_panic("fbl.render/mesh-new!: mesh system unavailable"),
        error.InvalidMesh => j.janet_panic("fbl.render/mesh-new!: invalid mesh data or GPU build failed"),
        error.UnknownHandle => j.janet_panic("fbl.render/mesh-new!: unknown mesh handle"),
        error.OutOfMemory => j.janet_panic("fbl.render/mesh-new!: out of memory"),
    };
    return j.janet_wrap_integer(@intCast(handle));
}

fn cfunMeshUpdate(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 2);
    const st = registered orelse j.janet_panic("asset state not initialized");
    const handle = readHandle(argv[0], "mesh-update!");
    if (!st.exists(handle)) j.janet_panic("fbl.render/mesh-update!: unknown mesh handle");
    var parsed = parseMeshProps(argv[1], false, "mesh-update!");
    defer parsed.deinit();
    st.updateMesh(handle, parsed.data()) catch |err| switch (err) {
        error.MeshUnavailable => j.janet_panic("fbl.render/mesh-update!: mesh system unavailable"),
        error.InvalidMesh => j.janet_panic("fbl.render/mesh-update!: invalid mesh data or GPU update failed"),
        error.UnknownHandle => j.janet_panic("fbl.render/mesh-update!: handle is not a runtime mesh"),
        error.OutOfMemory => j.janet_panic("fbl.render/mesh-update!: out of memory"),
    };
    return j.janet_wrap_nil();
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
    const anim = animIndex(argv[1], "anim-frame!");
    if (j.janet_checktype(argv[2], j.JANET_NUMBER) == 0)
        j.janet_panic("fbl.render/anim-frame!: :frame must be a number");
    const frame = j.janet_unwrap_number(argv[2]);
    if (!(frame >= 0 and frame <= std.math.maxInt(c_int)))
        j.janet_panic("fbl.render/anim-frame!: :frame is out of range");
    const hooks = st.anims orelse j.janet_panic("fbl.render/anim-frame!: no animations in this build (no host hook installed)");
    hooks.frame(hooks.ctx, id, anim, frame);
    return j.janet_wrap_nil();
}

fn cfunAnimPlay(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 3);
    const st = registered orelse j.janet_panic("asset state not initialized");
    const id = readHandle(argv[0], "anim-play!");
    if (!st.exists(id)) j.janet_panic("fbl.render/anim-play!: unknown mesh handle");
    const anim = animIndex(argv[1], "anim-play!");
    if (j.janet_checktype(argv[2], j.JANET_BOOLEAN) == 0)
        j.janet_panic("fbl.render/anim-play!: loop? must be a boolean");
    const hooks = st.anims orelse j.janet_panic("fbl.render/anim-play!: no animations in this build");
    const play = hooks.play orelse j.janet_panic("fbl.render/anim-play!: timed playback is unavailable");
    if (!play(hooks.ctx, id, anim, j.janet_unwrap_boolean(argv[2]) != 0))
        j.janet_panic("fbl.render/anim-play!: unknown animation");
    return j.janet_wrap_nil();
}

fn cfunAnimEvents(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 3);
    const st = registered orelse j.janet_panic("asset state not initialized");
    if (j.janet_checktype(argv[0], j.JANET_NUMBER) == 0)
        j.janet_panic("fbl.render/anim-events! expects a mesh handle");
    const id = readHandle(argv[0], "anim-events!");
    if (!st.exists(id)) j.janet_panic("fbl.render/anim-events!: unknown mesh handle");
    const anim = animIndex(argv[1], "anim-events!");
    if (anim < 0 or anim >= st.animCountOf(id))
        j.janet_panic("fbl.render/anim-events!: unknown animation clip");
    const list = argv[2];
    if (j.janet_checktype(list, j.JANET_NIL) != 0) {
        st.setAnimEvents(id, @intCast(anim), &.{}) catch j.janet_panic("fbl.render/anim-events!: out of memory");
        return j.janet_wrap_nil();
    }
    const len = if (j.janet_checktype(list, j.JANET_ARRAY) != 0 or
        j.janet_checktype(list, j.JANET_TUPLE) != 0)
        j.janet_length(list)
    else
        j.janet_panic("fbl.render/anim-events!: events must be an array or tuple");
    var inputs: std.ArrayListUnmanaged(render_assets.EventInput) = .empty;
    defer inputs.deinit(st.allocator);
    inputs.ensureTotalCapacity(st.allocator, @intCast(@max(0, len))) catch
        j.janet_panic("fbl.render/anim-events!: out of memory");
    for (0..@intCast(@max(0, len))) |i| {
        const item = j.janet_get(list, j.janet_wrap_integer(@intCast(i)));
        if (!fbl.isMap(item)) j.janet_panic("fbl.render/anim-events!: event entries must be maps");
        var time: ?f64 = null;
        var name: ?[]const u8 = null;
        var key = j.janet_wrap_nil();
        while (true) {
            key = j.janet_next(item, key);
            if (j.janet_checktype(key, j.JANET_NIL) != 0) break;
            const key_name = fbl.valueName(key) orelse
                j.janet_panic("fbl.render/anim-events!: event keys must be keywords or symbols");
            const value = j.janet_get(item, key);
            if (std.mem.eql(u8, key_name, "time")) {
                time = fbl.finiteFloat(value) orelse
                    j.janet_panic("fbl.render/anim-events!: :time must be a finite number");
                if (time.? < 0) j.janet_panic("fbl.render/anim-events!: :time must be >= 0");
                time = @floatCast(time.?);
            } else if (std.mem.eql(u8, key_name, "name")) {
                const n = fbl.valueName(value) orelse
                    j.janet_panic("fbl.render/anim-events!: :name must be a keyword, symbol, or string");
                if (n.len == 0 or std.mem.indexOfScalar(u8, n, 0) != null)
                    j.janet_panic("fbl.render/anim-events!: :name must be nonempty");
                name = n;
            } else {
                fbl.panicFmt(&msg_buf, "fbl.render/anim-events!: unknown event key :{s}", .{key_name});
            }
        }
        inputs.appendAssumeCapacity(.{
            .time = time orelse j.janet_panic("fbl.render/anim-events!: event needs :time"),
            .name = name orelse j.janet_panic("fbl.render/anim-events!: event needs :name"),
        });
    }
    st.setAnimEvents(id, @intCast(anim), inputs.items) catch
        j.janet_panic("fbl.render/anim-events!: out of memory");
    return j.janet_wrap_nil();
}

fn cfunMorphCount(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 1);
    const st = registered orelse j.janet_panic("asset state not initialized");
    if (j.janet_checktype(argv[0], j.JANET_NUMBER) == 0)
        j.janet_panic("fbl.render/morph-count expects a mesh handle");
    const id = readHandle(argv[0], "morph-count");
    if (!st.exists(id)) j.janet_panic("fbl.render/morph-count: unknown mesh handle");
    return j.janet_wrap_integer(@intCast(st.morphCount(id)));
}

fn animIndex(v: j.Janet, comptime fname: []const u8) c_int {
    if (j.janet_checktype(v, j.JANET_NUMBER) == 0) {
        fbl.panicFmt(&msg_buf, "fbl.render/{s}: anim must be a non-negative integer", .{fname});
    }
    const n = j.janet_unwrap_number(v);
    if (!(n >= 0 and n <= std.math.maxInt(c_int) and @floor(n) == n))
        fbl.panicFmt(&msg_buf, "fbl.render/{s}: anim must be an integer in 0..{d}", .{ fname, std.math.maxInt(c_int) });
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
    return tupleOf(v orelse return j.janet_wrap_nil());
}

fn tupleOf(vals: anytype) j.Janet {
    // tuple_begin allocates once; fills never allocate, so no GC can
    // sweep between creation and return.
    const tuple = j.janet_tuple_begin(@as(i32, @intCast(vals.len)));
    inline for (0..vals.len) |i| tuple[@intCast(i)] = j.janet_wrap_number(vals[i]);
    return j.janet_wrap_tuple(j.janet_tuple_end(tuple));
}

pub fn meshRef(value: j.Janet) ?struct { handle: u32, node: ?usize } {
    if (!fbl.isMap(value)) return .{ .handle = unsignedOf(value, 1) orelse return null, .node = null };
    const handle = unsignedOf(j.janet_get(value, j.janet_ckeywordv("mesh")), 1) orelse return null;
    const node = j.janet_get(value, j.janet_ckeywordv("node"));
    return .{
        .handle = handle,
        .node = if (j.janet_checktype(node, j.JANET_NIL) != 0) null else @as(usize, unsignedOf(node, 0) orelse return null),
    };
}

fn unsignedOf(value: j.Janet, min: f64) ?u32 {
    if (j.janet_checktype(value, j.JANET_NUMBER) == 0) return null;
    const n = j.janet_unwrap_number(value);
    if (!(n >= min and n <= std.math.maxInt(u32) and @floor(n) == n)) return null;
    return @intFromFloat(n);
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
        const z = std.mem.printSentinel(&key_buf, "{s}", .{key}, 0) catch return j.janet_wrap_nil();
        return j.janet_ckeywordv(z.ptr);
    }
    const owned = fbl.allocator.dupeSentinel(u8, key, 0) catch return j.janet_wrap_nil();
    defer fbl.allocator.free(owned);
    return j.janet_ckeywordv(owned.ptr);
}

test "asset cfuns load the fixture and expose nodes" {
    const engine = try @import("engine.zig").Engine.boot(.{});
    defer engine.shutdown();
    const count = try engine.eval(
        "(length (fbl.render/gltf-nodes (fbl.render/load-gltf \"assets/test/gltf/waterfallGuide18.gltf\")))",
    );
    try std.testing.expectEqual(@as(c_int, 33), j.janet_unwrap_integer(count));

    // A named node carries its extras table; access is keyword-keyed.
    const extras = try engine.eval(
        \\((fn [ns]
        \\    (first (filter |(not (nil? ($ :extras))) ns)))
        \\  (fbl.render/gltf-nodes (fbl.render/load-gltf "assets/test/gltf/waterfallGuide18.gltf")))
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
    _ = try st.load("assets/test/gltf/waterfallGuide18.gltf");
    const none = try engine.eval("(fbl.render/anim-count 1)");
    try std.testing.expectEqual(@as(c_int, 0), j.janet_unwrap_integer(none));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/anim-frame! 1 0 3)"));

    // Hook-backed handle: count returns the hook's value; frame passes
    // (handle, anim, frame) through.
    const H = struct {
        var last: struct { handle: u32 = 0, anim: c_int = 0, frame: f64 = 0 } = .{};
        fn count(_: *anyopaque, h: u32) callconv(.c) c_int {
            return if (h == 2) 1 else 0;
        }
        fn frame(_: *anyopaque, h: u32, a: c_int, f: f64) callconv(.c) void {
            last = .{ .handle = h, .anim = a, .frame = f };
        }
    };
    st.setAnimHooks(.{ .ctx = @ptrCast(st), .count = H.count, .frame = H.frame });
    _ = try st.load("assets/test/gltf/waterfallGuide18.gltf"); // handle 2 exists
    const n = try engine.eval("(fbl.render/anim-count 2)");
    try std.testing.expectEqual(@as(c_int, 1), j.janet_unwrap_integer(n));
    _ = try engine.eval("(fbl.render/anim-frame! 2 0 7)");
    try std.testing.expectEqual(@as(u32, 2), H.last.handle);
    try std.testing.expectEqual(@as(c_int, 0), H.last.anim);
    try std.testing.expectEqual(@as(f64, 7), H.last.frame);
    _ = try engine.eval("(fbl.render/anim-frame! 2 0 1.5)");
    try std.testing.expectEqual(@as(f64, 1.5), H.last.frame);

    // Unknown handles and bad indices raise without touching the hook.
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/anim-count 99)"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/anim-frame! 99 0 3)"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/anim-frame! 2 -1 3)"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/anim-frame! 2 0 -1.5)"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/anim-frame! 2 0.5 1.5)"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/anim-frame! 2 0 (/ 1.0 0.0))"));
    try std.testing.expectEqual(@as(f64, 1.5), H.last.frame);
}

test "gen-mesh! validates specs and forwards to the hook" {
    const engine = try @import("engine.zig").Engine.boot(.{});
    defer engine.shutdown();
    const st = engine.assets;

    const H = struct {
        var last: ?render_assets.GenSpec = null;
        var texture_ok = false;
        fn gen(_: *anyopaque, handle: u32, spec: render_assets.GenSpec) bool {
            last = spec;
            texture_ok = if (spec.texture) |p| std.mem.eql(u8, p, "assets/cube.png") else false;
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
    try std.testing.expectEqual(@as(?[:0]const u8, null), spec.texture);

    _ = try engine.eval("(fbl.render/gen-mesh! {:kind :cube :size [1 1 1] :texture \"assets/cube.png\"})");
    try std.testing.expect(H.texture_ok);
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/gen-mesh! {:kind :cube :size [1 1 1] :texture 1})"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/gen-mesh! {:kind :cube :size [1 1 1] :texture \"\"})"));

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
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/gen-mesh! {:kind :plane :size [1 1 256 256]})"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/gen-mesh! {:kind :sphere :size [1 2 3]})"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/gen-mesh! {:kind :cube :size [1 1 1]} 3)"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/gen-mesh! {:kind :cube :size [1 1 1]} [1 2 3 4])"));
    // gltf-nodes of a generated handle is an empty node list.
    const count = try engine.eval("(length (fbl.render/gltf-nodes (fbl.render/gen-mesh! {:kind :cube :size [1 1 1]})))");
    try std.testing.expectEqual(@as(c_int, 0), j.janet_unwrap_integer(count));
}

test "cubicmap load cleans up failed loads and follows entity lifetime" {
    const engine = try @import("engine.zig").Engine.boot(.{});
    defer engine.shutdown();
    const st = engine.assets;
    const Hooks = struct {
        fn load(_: *anyopaque, allocator: std.mem.Allocator, _: u32, image: [:0]const u8, atlas: [:0]const u8, size: [3]f32) render_assets.LoadError!render_assets.Cubicmap {
            if (!std.mem.eql(u8, image, "map.png") or !std.mem.eql(u8, atlas, "atlas.png")) return error.LoadFailed;
            if (!std.mem.eql(f32, &size, &.{ 2, 1, 2 })) return error.GenFailed;
            return .{ .width = 2, .height = 1, .cells = try allocator.dupe(u8, &.{ 1, 0 }) };
        }
    };
    st.cubicmap_loader = .{ .ctx = st, .load = Hooks.load };
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/load-cubicmap! \"bad\" \"atlas.png\" [2 1 2])"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/load-cubicmap! \"map.png\" \"atlas.png\" [2 0 2])"));
    try std.testing.expectEqual(@as(usize, 0), st.entries.count());
    try std.testing.expect(try engine.evalBoolean(
        \\(let [map (fbl.render/load-cubicmap! "map.png" "atlas.png" [2 1 2])]
        \\  (fbl.ent/new! :maze {:mesh (map :mesh)})
        \\  (and (= 2 (map :width)) (= 1 (map :height)) (= 1 (get (map :cells) 0)) (= 0 (get (map :cells) 1))))
    ));
    try std.testing.expectEqual(@as(usize, 1), st.entries.count());
    _ = try engine.eval("(fbl.ent/remove-by-origin! :maze)");
    try std.testing.expectEqual(@as(usize, 0), st.entries.count());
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

    const src = try st.load("assets/test/gltf/waterfallGuide18.gltf");
    var buf: [128]u8 = undefined;
    const script = std.mem.printSentinel(
        &buf,
        "(fbl.render/bake! [{{:mesh {d} :pos [5 0 0]}} {{:mesh {d}}}])",
        .{ src, src },
        0,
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
    _ = try st.load("assets/test/gltf/waterfallGuide18.gltf");

    const b = try engine.eval("(fbl.render/mesh-bounds 1)");
    const minv = j.janet_get(b, j.janet_ckeywordv("min"));
    try std.testing.expectEqual(@as(f64, -0.5), j.janet_unwrap_number(j.janet_get(minv, j.janet_wrap_integer(1))));
    // Handle without bounds: nil.
    _ = try st.load("assets/test/gltf/waterfallGuide18.gltf");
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

test "mesh-new! and mesh-update! validate props and forward to hooks" {
    const engine = try @import("engine.zig").Engine.boot(.{ .repl = false });
    defer engine.shutdown();
    const st = engine.assets;

    const H = struct {
        var created: u32 = 0;
        var updated: u32 = 0;
        var verts: [12]f32 = undefined;
        var verts_len: usize = 0;
        var normals_len: usize = 0;
        var first_normal: f32 = 0;
        var indices_len: usize = 0;
        var first_vertex: f32 = 0;
        var color: [3]f32 = .{ 0, 0, 0 };
        fn create(_: *anyopaque, handle: u32, data: render_assets.MeshData) bool {
            created = handle;
            verts_len = data.vertices.len;
            for (data.vertices, 0..) |v, i| {
                if (i < verts.len) verts[i] = v;
            }
            if (data.normals) |n| {
                normals_len = n.len;
                first_normal = n[1];
            }
            indices_len = if (data.indices) |idx| idx.len else 0;
            color = data.color;
            return true;
        }
        fn update(_: *anyopaque, handle: u32, data: render_assets.MeshData) bool {
            updated = handle;
            first_vertex = data.vertices[0];
            return true;
        }
    };
    st.setMeshHooks(.{ .ctx = @ptrCast(st), .create = H.create, .update = H.update });

    const h = try engine.eval(
        \\(fbl.render/mesh-new!
        \\  {:verts [0 0 0 1 0 0 0 0 1 0 1 0]
        \\   :tris [0 1 2 0 2 3]
        \\   :uvs [0 0 1 0 0 1 0 1]
        \\   :colors [255 0 0 255 0 255 0 255 0 0 255 255 255 255 255 255]
        \\   :color [0.5 0.25 1]})
    );
    const handle: u32 = @intFromFloat(j.janet_unwrap_number(h));
    try std.testing.expect(st.exists(handle));
    try std.testing.expectEqual(handle, H.created);
    try std.testing.expectEqual(@as(usize, 12), H.verts_len);
    try std.testing.expectEqual(@as(usize, 12), H.normals_len);
    try std.testing.expectEqual(@as(usize, 6), H.indices_len);
    try std.testing.expectEqual([3]f32{ 0.5, 0.25, 1 }, H.color);
    try std.testing.expect(H.first_normal != 0);

    _ = try engine.eval("(fbl.render/mesh-update! 1 {:verts [2 0 0 1 0 0 0 0 1 0 1 0] :tris [0 1 2 0 2 3]})");
    try std.testing.expectEqual(@as(u32, 1), H.updated);
    try std.testing.expectEqual(@as(f32, 2), H.first_vertex);
    try std.testing.expect(try engine.evalBoolean("(= 0 (length (fbl.render/gltf-nodes 1)))"));

    // Non-indexed triangles are accepted too.
    _ = try engine.eval("(fbl.render/mesh-new! {:verts [0 0 0 1 0 0 0 1 0]})");

    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/mesh-new! {})"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/mesh-new! {:verts [0 0]})"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/mesh-new! {:verts [0 0 0 1 0 0 0 1 0 1 1 0]})"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/mesh-new! {:verts [0 0 0 1 0 0 0 1 0] :tris [0 1 9]})"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/mesh-new! {:verts [0 0 0 1 0 0 0 1 0] :tris [0 1]})"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/mesh-new! {:verts [0 0 0 1 0 0 0 1 0] :normals [0 1]})"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/mesh-new! {:verts [0 0 0 1 0 0 0 1 0] :uvs [0 0]})"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/mesh-new! {:verts [0 0 0 1 0 0 0 1 0] :colors [1 2]})"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/mesh-new! {:verts [0 0 0 1 0 0 0 1 0] :blob 1})"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/mesh-update! 99 {:verts [0 0 0 1 0 0 0 1 0]})"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/mesh-update! 1 {:verts [0 0 0 1 0 0 0 1 0] :texture \"x.png\"})"));

    // A glTF load creates a non-runtime handle; update rejects it.
    st.setLoader(.{ .ctx = @ptrCast(st), .load = struct {
        fn f(_: *anyopaque, _: u32, _: [:0]const u8) bool {
            return true;
        }
    }.f, .unload = struct {
        fn f(_: *anyopaque, _: u32) void {}
    }.f });
    _ = try st.load("assets/test/gltf/waterfallGuide18.gltf");
    const gltf_handle = st.next_handle - 1;
    var buf: [128]u8 = undefined;
    const script = std.mem.printSentinel(
        &buf,
        "(fbl.render/mesh-update! {d} {{:verts [0 0 0 1 0 0 0 1 0]}})",
        .{gltf_handle},
        0,
    ) catch unreachable;
    try std.testing.expectError(error.EvalFailed, engine.eval(script));
}
