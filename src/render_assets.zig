const std = @import("std");
const fbl = @import("fbl.zig");
const gltf_nodes = @import("gltf_nodes.zig");
const rm = @import("raymath");

// Asset store behind fbl.render/load-gltf + gltf-nodes (docs/protocol.md
// render/). Pure module: GPU loading is delegated to a host loader hook
// (the raylib harness), so the handle/node surface is testable without a
// renderer and the engine module stays raylib-free.
//
// Handles are engine-allocated integers. Entities attach handles via
// fbl.ent properties; refcounts release on entity teardown and the GPU
// side frees through the unload hook when the last user disappears —
// the implementable reading of the protocol's "GPU resources are freed
// by origin teardown" for shared assets.
//
// Besides load-gltf the store grows engine-side generated meshes
// (fbl.render/gen-mesh!: raylib GenMesh* behind a harness hook, like
// the loader hook) and baked static batch meshes (fbl.render/bake!: a
// high-level instance bake over mesh handles). Those entries carry an
// empty node doc and pin their SOURCE assets: the bake hook borrows
// source material/Mesh GPU data, so deps are retained while the entry
// lives and released with it.

pub const Loader = struct {
    ctx: *anyopaque,
    // False on failure: the store drops the entry and the cfun raises.
    load: *const fn (ctx: *anyopaque, handle: u32, path: [:0]const u8) bool,
    unload: *const fn (ctx: *anyopaque, handle: u32) void,
    // Scene-space mesh bounds ([min max] cubes over all faces of all
    // meshes), nil when the asset is not loaded/unknown/unsupported.
    // Read-only protocol surface (fbl.render/mesh-bounds).
    bounds: ?*const fn (ctx: *anyopaque, handle: u32) ?[2][3]f32 = null,
    geometry: ?*const fn (*anyopaque, u32, ?PrimitiveRange, std.mem.Allocator, *Geometry) GeometryError!void = null,
};

pub const GeometryError = error{ InvalidMesh, OutOfMemory };

pub const PrimitiveRange = struct {
    start: usize,
    count: usize,
    mirrored: bool,
};

pub const Geometry = struct {
    verts: std.ArrayList(f32) = .empty,
    tris: std.ArrayList(u32) = .empty,

    pub fn deinit(self: *Geometry, allocator: std.mem.Allocator) void {
        self.verts.deinit(allocator);
        self.tris.deinit(allocator);
    }
};

// Primitive-mesh generation (fbl.render/gen-mesh!): the engine validates the spec, the host builds the GPU
// side through a hook. params map per kind:
//   cube     [w h d]                       (half-lit GenMeshCube dims)
//   plane    [w len resX resZ]             (segments default to 1)
//   sphere   [radius rings slices]
//   cylinder [radius height slices]
// color is the material albedo tint, rgb floats 0-1 (alpha ignored).
pub const GenKind = enum { cube, plane, sphere, cylinder };

pub const GenSpec = struct {
    kind: GenKind,
    params: [4]f32 = .{ 0, 0, 0, 0 },
    color: [3]f32 = .{ 1, 1, 1 },
    texture: ?[:0]const u8 = null,

    pub fn valid(self: GenSpec) bool {
        for (self.color) |value| if (!std.math.isFinite(value)) return false;
        const dimensions: usize = switch (self.kind) {
            .cube => 3,
            .plane, .cylinder => 2,
            .sphere => 1,
        };
        for (self.params[0..dimensions]) |value| {
            if (!std.math.isFinite(value) or value <= 0) return false;
        }
        const count: usize = switch (self.kind) {
            .cube => return true,
            .plane, .sphere => 2,
            .cylinder => 1,
        };
        const min_segments: f32 = if (self.kind == .plane) 1 else 3;
        const rows = self.params[dimensions];
        const cols: f32 = if (count == 2) self.params[dimensions + 1] else 10;
        for ([_]f32{ rows, cols }) |value| {
            if (!(value >= min_segments and value <= std.math.maxInt(u16) and @floor(value) == value)) return false;
        }
        return (@as(f64, rows) + 1) * (@as(f64, cols) + 1) <= @as(f64, 65536);
    }
};

pub const GenHooks = struct {
    ctx: *anyopaque,
    gen: *const fn (ctx: *anyopaque, handle: u32, spec: GenSpec) bool,
};

pub const Cubicmap = struct {
    width: i32,
    height: i32,
    cells: []u8,
};

pub const CubicmapLoader = struct {
    ctx: *anyopaque,
    load: *const fn (*anyopaque, std.mem.Allocator, u32, [:0]const u8, [:0]const u8, [3]f32) LoadError!Cubicmap,
};

// One baked instance: a source mesh handle placed at a world offset.
pub const BakeEntry = struct {
    primitives: ?PrimitiveRange = null,
    handle: u32,
    pos: [3]f32 = .{ 0, 0, 0 },
};

pub const BakeHooks = struct {
    ctx: *anyopaque,
    bake: *const fn (ctx: *anyopaque, out_handle: u32, entries: []const BakeEntry) bool,
};

// Runtime mesh buffers (fbl.render/mesh-new!, mesh-update!): scripts
// supply vertex/triangle data, the host owns the GPU mesh under the
// allocated handle. Missing normals are computed engine-side before the
// hook runs.
pub const MeshData = struct {
    vertices: []const f32,
    texcoords: ?[]const f32 = null,
    normals: ?[]const f32 = null,
    colors: ?[]const u8 = null,
    indices: ?[]const u16 = null,
    color: [3]f32 = .{ 1, 1, 1 },
    texture: ?[:0]const u8 = null,

    pub fn vertexCount(self: MeshData) usize {
        return self.vertices.len / 3;
    }

    pub fn valid(self: MeshData) bool {
        if (self.vertices.len == 0 or self.vertices.len % 3 != 0) return false;
        const v = self.vertexCount();
        if (v > std.math.maxInt(u16)) return false;
        for (self.vertices) |value| if (!std.math.isFinite(value)) return false;
        if (self.normals) |normals| {
            if (normals.len != v * 3) return false;
            for (normals) |value| if (!std.math.isFinite(value)) return false;
        }
        if (self.texcoords) |uvs| {
            if (uvs.len != v * 2) return false;
            for (uvs) |value| if (!std.math.isFinite(value)) return false;
        }
        if (self.colors) |colors| {
            if (colors.len != v * 4) return false;
        }
        if (self.indices) |indices| {
            if (indices.len == 0 or indices.len % 3 != 0) return false;
            for (indices) |index| if (index >= v) return false;
        } else if (v < 3 or v % 3 != 0) return false;
        for (self.color) |value| if (!std.math.isFinite(value)) return false;
        return true;
    }
};

pub const MeshHooks = struct {
    ctx: *anyopaque,
    create: *const fn (ctx: *anyopaque, handle: u32, data: MeshData) bool,
    update: *const fn (ctx: *anyopaque, handle: u32, data: MeshData) bool,
};

pub const MeshError = error{ MeshUnavailable, InvalidMesh, UnknownHandle, OutOfMemory };

// Smooth per-vertex normals for data without a :normals buffer: face
// normals accumulate into their vertices, zero sums fall back to +Y.
pub fn computeNormals(
    allocator: std.mem.Allocator,
    vertices: []const f32,
    indices: ?[]const u16,
) std.mem.Allocator.Error![]f32 {
    const v = vertices.len / 3;
    const normals = try allocator.alloc(f32, v * 3);
    @memset(normals, 0);
    const tri_count = if (indices) |idx| idx.len / 3 else v / 3;
    var t: usize = 0;
    while (t < tri_count) : (t += 1) {
        const a = if (indices) |idx| idx[t * 3] else t * 3;
        const b = if (indices) |idx| idx[t * 3 + 1] else t * 3 + 1;
        const c = if (indices) |idx| idx[t * 3 + 2] else t * 3 + 2;
        if (a >= v or b >= v or c >= v) continue;
        const ax = vertices[a * 3];
        const ay = vertices[a * 3 + 1];
        const az = vertices[a * 3 + 2];
        const e1x = vertices[b * 3] - ax;
        const e1y = vertices[b * 3 + 1] - ay;
        const e1z = vertices[b * 3 + 2] - az;
        const e2x = vertices[c * 3] - ax;
        const e2y = vertices[c * 3 + 1] - ay;
        const e2z = vertices[c * 3 + 2] - az;
        const nx = e1y * e2z - e1z * e2y;
        const ny = e1z * e2x - e1x * e2z;
        const nz = e1x * e2y - e1y * e2x;
        for ([_]usize{ a, b, c }) |i| {
            normals[i * 3] += nx;
            normals[i * 3 + 1] += ny;
            normals[i * 3 + 2] += nz;
        }
    }
    var i: usize = 0;
    while (i < v) : (i += 1) {
        const nx = normals[i * 3];
        const ny = normals[i * 3 + 1];
        const nz = normals[i * 3 + 2];
        const len = @sqrt(nx * nx + ny * ny + nz * nz);
        if (len > 1e-8) {
            normals[i * 3] = nx / len;
            normals[i * 3 + 1] = ny / len;
            normals[i * 3 + 2] = nz / len;
        } else {
            normals[i * 3] = 0;
            normals[i * 3 + 1] = 1;
            normals[i * 3 + 2] = 0;
        }
    }
    return normals;
}

// Skinned-asset animations (protocol render/): the host loads the
// ModelAnimations at load time and applies
// poses; the engine owns per-entity playback state and the host only
// supplies clip metadata and pose uploads.
pub const ClipInfo = struct {
    duration: f64 = 0,
    pose_duration: f64 = 0,
};

pub const AnimHooks = struct {
    ctx: *anyopaque,
    // 0 when the asset has no animations.
    count: *const fn (ctx: *anyopaque, handle: u32) callconv(.c) c_int,
    // Applies a pose; `frame` may be any count-up value — the host
    // wraps it modulo the animation's keyframe count (the demo
    // semantics).
    frame: *const fn (ctx: *anyopaque, handle: u32, anim: c_int, frame: f64) callconv(.c) void,
    play: ?*const fn (ctx: *anyopaque, handle: u32, anim: c_int, loop: bool) bool = null,
    info: ?*const fn (ctx: *anyopaque, handle: u32, anim: c_int, out: *ClipInfo) bool = null,
};

pub const EventInput = struct {
    time: f64,
    name: []const u8,
};

pub const EventMarker = struct {
    time: f64,
    name: []u8,
};

pub const ClipKey = struct {
    handle: u32,
    anim: usize,
};

pub const Playback = struct {
    anim: usize,
    loop: bool,
    time: f64 = 0,
    first_pose: bool = true,

    pub fn advance(self: *Playback, dt: f64, duration: f64, pose_duration: f64) f64 {
        if (self.first_pose) {
            self.first_pose = false;
            return 0;
        }
        self.time += dt;
        self.time = if (self.loop and duration > 0) @mod(self.time, duration) else @min(self.time, duration);
        if (pose_duration == 0) return 0;
        const end_frame: f64 = @as(f32, @floatCast(pose_duration)) * 60.0;
        const whole = @floor(end_frame);
        const frame = (@min(self.time, pose_duration) / pose_duration) * end_frame;
        if (frame > whole) return whole + (frame - whole) / (end_frame - whole);
        return frame;
    }
};

test "timed animation samples and wraps the authored endpoint" {
    const duration = 57.5 / 60.0;
    var loop: Playback = .{ .anim = 0, .loop = true };
    try std.testing.expectEqual(@as(f64, 0), loop.advance(0, duration, duration));
    try std.testing.expectApproxEqAbs(@as(f64, 57.5), loop.advance(57.25 / 60.0, duration, duration), 1e-10);
    try std.testing.expectApproxEqAbs(@as(f64, 0.25), loop.advance(0.5 / 60.0, duration, duration), 1e-10);
    var once: Playback = .{ .anim = 1, .loop = false };
    try std.testing.expectEqual(@as(f64, 0), once.advance(2, duration, duration));
    try std.testing.expectEqual(@as(f64, 0), once.time);
    try std.testing.expectApproxEqAbs(@as(f64, 58), once.advance(2, duration, duration), 1e-10);
    try std.testing.expectEqual(duration, once.time);
    try std.testing.expectEqual(@as(f64, 0), loop.advance(2, 0, 0));
}

test "timed animation holds the last joint pose until the clip ends" {
    const duration = 2.0;
    const pose_duration = 57.5 / 60.0;
    var loop: Playback = .{ .anim = 0, .loop = true };
    try std.testing.expectEqual(@as(f64, 0), loop.advance(0, duration, pose_duration));
    try std.testing.expectEqual(@as(f64, 58), loop.advance(1.5, duration, pose_duration));
    try std.testing.expectEqual(@as(f64, 0), loop.advance(0.5, duration, pose_duration));
}

pub const Entry = struct {
    doc: gltf_nodes.Doc,
    refs: u32 = 0,
    // Source handles this entry pinned (the baked meshes borrow the
    // sources' GPU data); retained at creation, released on release.
    deps: []const u32 = &.{},
    // Created by mesh-new! and replaceable with mesh-update!.
    runtime: bool = false,
};

pub const LoadError = error{ LoadFailed, ParseFailed, GenFailed, OutOfMemory };

pub const State = struct {
    allocator: std.mem.Allocator,
    next_handle: u32 = 1,
    entries: std.AutoHashMapUnmanaged(u32, Entry) = .empty,
    loader: ?Loader = null,
    anims: ?AnimHooks = null,
    gen_hooks: ?GenHooks = null,
    bake_hooks: ?BakeHooks = null,
    mesh_hooks: ?MeshHooks = null,
    cubicmap_loader: ?CubicmapLoader = null,
    anim_events: std.AutoHashMapUnmanaged(ClipKey, []EventMarker) = .empty,

    pub fn init(allocator: std.mem.Allocator) State {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *State) void {
        if (self.loader) |loader| {
            var baked = self.entries.iterator();
            while (baked.next()) |kv| {
                if (kv.value_ptr.deps.len > 0) loader.unload(loader.ctx, kv.key_ptr.*);
            }
        }
        var it = self.entries.iterator();
        while (it.next()) |kv| {
            const entry = kv.value_ptr;
            if (entry.deps.len == 0) {
                if (self.loader) |l| l.unload(l.ctx, kv.key_ptr.*);
            }
            self.allocator.free(entry.deps);
            entry.doc.deinit();
        }
        self.entries.deinit(self.allocator);
        var ev_it = self.anim_events.valueIterator();
        while (ev_it.next()) |list| {
            for (list.*) |marker| self.allocator.free(marker.name);
            self.allocator.free(list.*);
        }
        self.anim_events.deinit(self.allocator);
        self.* = undefined;
    }

    pub fn setLoader(self: *State, l: Loader) void {
        self.loader = l;
    }

    pub fn setAnimHooks(self: *State, a: AnimHooks) void {
        self.anims = a;
    }

    pub fn setGenHooks(self: *State, g: GenHooks) void {
        self.gen_hooks = g;
    }

    pub fn setBakeHooks(self: *State, b: BakeHooks) void {
        self.bake_hooks = b;
    }

    pub fn setMeshHooks(self: *State, m: MeshHooks) void {
        self.mesh_hooks = m;
    }

    pub fn newMesh(self: *State, data: MeshData) MeshError!u32 {
        const hooks = self.mesh_hooks orelse return error.MeshUnavailable;
        if (!data.valid()) return error.InvalidMesh;
        const handle = self.admit(&.{}) orelse return error.OutOfMemory;
        if (self.entries.getPtr(handle)) |entry| entry.runtime = true;
        if (!hooks.create(hooks.ctx, handle, data)) {
            self.drop(handle);
            return error.InvalidMesh;
        }
        return handle;
    }

    pub fn updateMesh(self: *State, handle: u32, data: MeshData) MeshError!void {
        const hooks = self.mesh_hooks orelse return error.MeshUnavailable;
        const entry = self.entries.getPtr(handle) orelse return error.UnknownHandle;
        if (!entry.runtime) return error.UnknownHandle;
        if (!data.valid()) return error.InvalidMesh;
        if (!hooks.update(hooks.ctx, handle, data)) return error.InvalidMesh;
    }

    pub fn animCountOf(self: *State, handle: u32) c_int {
        const hooks = self.anims orelse return 0;
        return hooks.count(hooks.ctx, handle);
    }

    pub fn animClipInfo(self: *State, handle: u32, anim: usize) ?ClipInfo {
        const hooks = self.anims orelse return null;
        const info = hooks.info orelse return null;
        var out: ClipInfo = .{};
        if (!info(hooks.ctx, handle, @intCast(anim), &out)) return null;
        if (!std.math.isFinite(out.duration) or !std.math.isFinite(out.pose_duration)) return null;
        if (out.duration < 0 or out.pose_duration < 0) return null;
        return out;
    }

    pub fn setAnimEvents(self: *State, handle: u32, anim: usize, events: []const EventInput) !void {
        const key = ClipKey{ .handle = handle, .anim = anim };
        if (self.anim_events.fetchRemove(key)) |old| {
            for (old.value) |marker| self.allocator.free(marker.name);
            self.allocator.free(old.value);
        }
        if (events.len == 0) return;
        const list = try self.allocator.alloc(EventMarker, events.len);
        var filled: usize = 0;
        errdefer {
            for (list[0..filled]) |marker| self.allocator.free(marker.name);
            self.allocator.free(list);
        }
        for (events, list) |event, *marker| {
            marker.* = .{ .time = event.time, .name = try self.allocator.dupe(u8, event.name) };
            filled += 1;
        }
        std.sort.insertion(EventMarker, list, {}, struct {
            fn less(_: void, a: EventMarker, b: EventMarker) bool {
                return a.time < b.time;
            }
        }.less);
        try self.anim_events.put(self.allocator, key, list);
    }

    pub fn animEvents(self: *const State, handle: u32, anim: usize) []const EventMarker {
        return self.anim_events.get(.{ .handle = handle, .anim = anim }) orelse &.{};
    }

    pub fn morphOf(self: *const State, handle: u32) ?*const gltf_nodes.Morph {
        const doc = self.docOf(handle) orelse return null;
        if (doc.morph.max_targets == 0) return null;
        return &doc.morph;
    }

    pub fn morphCount(self: *const State, handle: u32) usize {
        const doc = self.docOf(handle) orelse return 0;
        return doc.morph.max_targets;
    }

    // Allocates the entry for a hook-built handle. False drops it.
    fn admit(self: *State, deps: []const u32) ?u32 {
        const handle = self.next_handle;
        self.entries.ensureUnusedCapacity(self.allocator, 1) catch return null;
        const doc = gltf_nodes.emptyDoc(self.allocator) catch return null;
        self.entries.putAssumeCapacityNoClobber(handle, .{ .doc = doc, .refs = 0, .deps = deps });
        self.next_handle += 1;
        return handle;
    }

    // Generated mesh: the spec crosses to the host hook, which builds
    // and uploads the GPU side under the allocated handle.
    pub fn gen(self: *State, spec: GenSpec) LoadError!u32 {
        const hooks = self.gen_hooks orelse return error.GenFailed;
        if (!spec.valid()) return error.GenFailed;
        const handle = self.admit(&.{}) orelse return error.OutOfMemory;
        if (!hooks.gen(hooks.ctx, handle, spec)) {
            self.drop(handle);
            return error.GenFailed;
        }
        return handle;
    }

    pub fn loadCubicmap(self: *State, image: [:0]const u8, atlas: [:0]const u8, size: [3]f32) LoadError!struct { u32, Cubicmap } {
        const loader = self.cubicmap_loader orelse return error.LoadFailed;
        for (size) |value| {
            if (!std.math.isFinite(value) or value <= 0) return error.GenFailed;
        }
        const handle = self.admit(&.{}) orelse return error.OutOfMemory;
        errdefer self.drop(handle);
        const map = try loader.load(loader.ctx, self.allocator, handle, image, atlas, size);
        return .{ handle, map };
    }

    // Baked static batch: entries reference mesh handles; the bake
    // hook merges them into batched meshes under a new handle with the
    // sources pinned so the borrowed GPU data outlives the batch.
    pub fn bake(self: *State, entries: []const BakeEntry) LoadError!u32 {
        const hooks = self.bake_hooks orelse return error.GenFailed;
        if (entries.len == 0) return error.LoadFailed;
        // Dedup deps (retain once per source) while keeping first-seen
        // order: releases walk entries back in reverse-safe order.
        var deps: std.ArrayListUnmanaged(u32) = .empty;
        defer deps.deinit(self.allocator);
        for (entries) |e| {
            const entry = self.entries.get(e.handle) orelse return error.LoadFailed;
            if (entry.deps.len > 0) return error.LoadFailed;
            var seen = false;
            for (deps.items) |d| {
                if (d == e.handle) seen = true;
            }
            if (!seen) deps.append(self.allocator, e.handle) catch return error.OutOfMemory;
        }
        const owned = self.allocator.dupe(u32, deps.items) catch return error.OutOfMemory;
        const handle = self.admit(owned) orelse {
            self.allocator.free(owned);
            return error.OutOfMemory;
        };
        if (!hooks.bake(hooks.ctx, handle, entries)) {
            self.drop(handle);
            return error.GenFailed;
        }
        for (owned) |source| self.retain(source);
        return handle;
    }

    /// Scene-space mesh bounds through the loader's read-only hook.
    pub fn boundsOf(self: *State, handle: u32) ?[2][3]f32 {
        const l = self.loader orelse return null;
        const fn_bounds = l.bounds orelse return null;
        return fn_bounds(l.ctx, handle);
    }

    fn drop(self: *State, handle: u32) void {
        if (self.entries.getPtr(handle)) |e| {
            self.allocator.free(e.deps);
            e.doc.deinit();
        }
        _ = self.entries.remove(handle);
    }

    // Parses node data and pulls the GPU side through the loader hook.
    pub fn load(self: *State, path: []const u8) LoadError!u32 {
        const bytes = fbl.readFile(self.allocator, path) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return error.LoadFailed,
        };
        defer self.allocator.free(bytes);
        var doc = try gltf_nodes.parseWithPath(self.allocator, bytes, path);
        errdefer doc.deinit();

        const handle = self.next_handle;
        try self.entries.ensureUnusedCapacity(self.allocator, 1);
        if (self.loader) |l| {
            var pbuf: [1024]u8 = undefined;
            const zpath = std.mem.printSentinel(&pbuf, "{s}", .{path}, 0) catch return error.OutOfMemory;
            if (!l.load(l.ctx, handle, zpath)) return error.LoadFailed;
        }
        self.entries.putAssumeCapacityNoClobber(handle, .{ .doc = doc, .refs = 0 });
        self.next_handle += 1;
        return handle;
    }

    pub fn exists(self: *const State, handle: u32) bool {
        return self.entries.contains(handle);
    }

    pub fn docOf(self: *const State, handle: u32) ?*const gltf_nodes.Doc {
        if (self.entries.getPtr(handle)) |e| return &e.doc;
        return null;
    }

    pub fn primitiveRange(self: *const State, handle: u32, index: usize) GeometryError!PrimitiveRange {
        const doc = self.docOf(handle) orelse return error.InvalidMesh;
        if (index >= doc.nodes.len) return error.InvalidMesh;
        const node = doc.nodes[index];
        if (node.primitive_count == 0) return error.InvalidMesh;
        return .{
            .start = node.primitive_start,
            .count = node.primitive_count,
            .mirrored = rm.MatrixDeterminant(node.world) < 0,
        };
    }

    pub fn appendGeometry(self: *State, handle: u32, index: ?usize, allocator: std.mem.Allocator, out: *Geometry) GeometryError!void {
        const loader = self.loader orelse return error.InvalidMesh;
        const geometry = loader.geometry orelse return error.InvalidMesh;
        const doc = self.docOf(handle) orelse return error.InvalidMesh;
        const start = out.tris.items.len;
        if (index) |i| {
            try geometry(loader.ctx, handle, try self.primitiveRange(handle, i), allocator, out);
        } else if (doc.nodes.len == 0) {
            try geometry(loader.ctx, handle, null, allocator, out);
        } else {
            for (doc.nodes, 0..) |node, i| {
                if (node.active and node.primitive_count > 0)
                    try geometry(loader.ctx, handle, try self.primitiveRange(handle, i), allocator, out);
            }
        }
        if (start == out.tris.items.len) return error.InvalidMesh;
    }

    pub fn retain(self: *State, handle: u32) void {
        if (self.entries.getPtr(handle)) |e| e.refs += 1;
    }

    // Frees the GPU side through the hook when the last reference
    // goes, then unpins this entry's own dependencies.
    pub fn release(self: *State, handle: u32) void {
        const e = self.entries.getPtr(handle) orelse return;
        if (e.refs > 0) e.refs -= 1;
        if (e.refs == 0) {
            if (self.loader) |l| l.unload(l.ctx, handle);
            for (e.deps) |d| self.release(d);
            self.allocator.free(e.deps);
            e.doc.deinit();
            _ = self.entries.remove(handle);
            self.clearAnimEvents(handle);
        }
    }

    fn clearAnimEvents(self: *State, handle: u32) void {
        var doomed: std.ArrayListUnmanaged(ClipKey) = .empty;
        defer doomed.deinit(self.allocator);
        var it = self.anim_events.keyIterator();
        while (it.next()) |key| {
            if (key.handle == handle) doomed.append(self.allocator, key.*) catch {};
        }
        for (doomed.items) |key| {
            if (self.anim_events.fetchRemove(key)) |kv| {
                for (kv.value) |marker| self.allocator.free(marker.name);
                self.allocator.free(kv.value);
            }
        }
    }
};

test "load parses nodes, retains and releases through hooks" {
    const H = struct {
        fn load(_: *anyopaque, handle: u32, path: [:0]const u8) bool {
            _ = handle;
            _ = path;
            return true;
        }
        fn unload(_: *anyopaque, handle: u32) void {
            _ = handle;
        }
    };
    var st = State.init(std.testing.allocator);
    defer st.deinit();
    st.setLoader(.{ .ctx = @ptrCast(&st), .load = H.load, .unload = H.unload });

    const h = try st.load("assets/test/gltf/waterfallGuide18.gltf");
    try std.testing.expect(st.exists(h));
    const doc = st.docOf(h).?;
    try std.testing.expectEqual(@as(usize, 33), doc.nodes.len);

    st.retain(h);
    st.retain(h);
    st.release(h); // one ref left
    try std.testing.expect(st.exists(h));
    st.release(h); // gone
    try std.testing.expect(!st.exists(h));
}

test "gen allocates a handle and validates through the hook" {
    const H = struct {
        var got_spec: ?GenSpec = null;
        var got_handle: u32 = 0;
        fn gen(_: *anyopaque, handle: u32, spec: GenSpec) bool {
            got_handle = handle;
            got_spec = spec;
            return true;
        }
    };
    var st = State.init(std.testing.allocator);
    defer st.deinit();
    st.setGenHooks(.{ .ctx = @ptrCast(&st), .gen = H.gen });

    const h = try st.gen(.{ .kind = .cube, .params = .{ 2, 1, 2, 0 }, .color = .{ 0, 0.5, 1 } });
    try std.testing.expectEqual(H.got_handle, h);
    try std.testing.expect(st.exists(h));
    try std.testing.expectEqual(@as(usize, 0), st.docOf(h).?.nodes.len);

    // No hooks in this build: gen fails cleanly.
    var st2 = State.init(std.testing.allocator);
    defer st2.deinit();
    try std.testing.expectError(error.GenFailed, st2.gen(.{ .kind = .cube }));
}

test "bake pins source deps; release unpins in order" {
    const H = struct {
        var unloads: []const u32 = &.{};
        var counts: std.AutoHashMapUnmanaged(u32, u32) = .empty;
        fn load(_: *anyopaque, handle: u32, path: [:0]const u8) bool {
            _ = handle;
            _ = path;
            return true;
        }
        fn unload(_: *anyopaque, handle: u32) void {
            counts.put(std.testing.allocator, handle, (counts.get(handle) orelse 0) + 1) catch {};
        }
        fn bake(_: *anyopaque, out_handle: u32, entries: []const BakeEntry) bool {
            _ = out_handle;
            // Sources must exist while the bake hook runs.
            for (entries) |e| {
                if (e.handle == 0) return false;
            }
            return true;
        }
    };
    defer H.counts.deinit(std.testing.allocator);
    var st = State.init(std.testing.allocator);
    defer st.deinit();
    st.setLoader(.{ .ctx = @ptrCast(&st), .load = H.load, .unload = H.unload });
    st.setBakeHooks(.{ .ctx = @ptrCast(&st), .bake = H.bake });

    const src = try st.load("assets/test/gltf/waterfallGuide18.gltf");
    const entries = [_]BakeEntry{
        .{ .handle = src, .pos = .{ 0, 0, 0 } },
        .{ .handle = src, .pos = .{ 5, 0, 0 } },
        .{ .handle = src },
    };
    const baked = try st.bake(&entries);
    // One pinned source + one batch entry.
    try std.testing.expectEqual(@as(usize, 2), st.entries.count());

    // Releasing the baked handle unpins the source (its refcount only
    // ever came from the bake deps).
    st.release(baked);
    try std.testing.expect(!st.exists(baked));
    try std.testing.expect(!st.exists(src));
    try std.testing.expectEqual(@as(u32, 1), H.counts.get(src).?);

    // Unknown handles raise before any hook runs.
    try std.testing.expectError(error.LoadFailed, st.bake(&entries));
}

test "failed bakes preserve sources and shutdown unloads unused handles" {
    const Hooks = struct {
        reject: bool = true,
        unloaded: [2]u32 = undefined,
        count: usize = 0,

        fn load(_: *anyopaque, _: u32, _: [:0]const u8) bool {
            return true;
        }

        fn unload(ctx: *anyopaque, handle: u32) void {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            self.unloaded[self.count] = handle;
            self.count += 1;
        }

        fn bake(ctx: *anyopaque, _: u32, _: []const BakeEntry) bool {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            return !self.reject;
        }
    };
    var hooks: Hooks = .{};
    const handles = block: {
        var state = State.init(std.testing.allocator);
        defer state.deinit();
        state.setLoader(.{ .ctx = &hooks, .load = Hooks.load, .unload = Hooks.unload });
        state.setBakeHooks(.{ .ctx = &hooks, .bake = Hooks.bake });
        const source = try state.load("assets/test/gltf/waterfallGuide18.gltf");
        const entries = [_]BakeEntry{.{ .handle = source }};
        try std.testing.expectError(error.GenFailed, state.bake(&entries));
        try std.testing.expect(state.exists(source));
        try std.testing.expectEqual(@as(usize, 0), hooks.count);

        hooks.reject = false;
        const baked = try state.bake(&entries);
        break :block [_]u32{ baked, source };
    };
    try std.testing.expectEqualSlices(u32, &handles, hooks.unloaded[0..hooks.count]);
}

test "mesh-bounds goes through the optional loader hook" {
    const H = struct {
        fn load(_: *anyopaque, handle: u32, path: [:0]const u8) bool {
            _ = handle;
            _ = path;
            return true;
        }
        fn unload(_: *anyopaque, handle: u32) void {
            _ = handle;
        }
        fn bounds(_: *anyopaque, handle: u32) ?[2][3]f32 {
            return if (handle == 1) .{ .{ 0, -1, 0 }, .{ 10, 1, 10 } } else null;
        }
    };
    var st = State.init(std.testing.allocator);
    defer st.deinit();
    st.setLoader(.{ .ctx = @ptrCast(&st), .load = H.load, .unload = H.unload, .bounds = H.bounds });
    const h = try st.load("assets/test/gltf/waterfallGuide18.gltf");
    const b = st.boundsOf(h).?;
    try std.testing.expectEqual(@as(f32, -1), b[0][1]);
    try std.testing.expectEqual(@as(f32, 10), b[1][0]);
    // No hook installed: boundsOf returns null.
    var st2 = State.init(std.testing.allocator);
    defer st2.deinit();
    _ = try st2.load("assets/test/gltf/waterfallGuide18.gltf");
    try std.testing.expect(st2.boundsOf(1) == null);
}

test "runtime mesh data validation and normal computation" {
    const vertices = [_]f32{ 0, 0, 0, 1, 0, 0, 0, 0, 1 };
    const indices = [_]u16{ 0, 1, 2 };
    const data = MeshData{ .vertices = &vertices, .indices = &indices };
    try std.testing.expect(data.valid());
    const four = [_]f32{ 0, 0, 0, 1, 0, 0, 0, 0, 1, 1, 0, 1 };
    try std.testing.expect(!(MeshData{ .vertices = &four }).valid());
    const normals = try computeNormals(std.testing.allocator, &vertices, &indices);
    defer std.testing.allocator.free(normals);
    try std.testing.expectEqual(@as(f32, 0), normals[0]);
    try std.testing.expectApproxEqAbs(@as(f32, -1), normals[1], 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 0), normals[2], 1e-5);

    const H = struct {
        var created: u32 = 0;
        var updated: u32 = 0;
        fn create(_: *anyopaque, handle: u32, _: MeshData) bool {
            created = handle;
            return true;
        }
        fn update(_: *anyopaque, handle: u32, _: MeshData) bool {
            updated = handle;
            return true;
        }
    };
    var st = State.init(std.testing.allocator);
    defer st.deinit();
    st.setMeshHooks(.{ .ctx = @ptrCast(&st), .create = H.create, .update = H.update });
    const h = try st.newMesh(data);
    try std.testing.expectEqual(@as(u32, 1), H.created);
    try st.updateMesh(h, data);
    try std.testing.expectEqual(@as(u32, 1), H.updated);
    try std.testing.expectError(error.InvalidMesh, st.updateMesh(h, MeshData{ .vertices = &four }));
    // A loaded gltf handle is not a runtime mesh.
    st.setLoader(.{ .ctx = @ptrCast(&st), .load = struct {
        fn f(_: *anyopaque, _: u32, _: [:0]const u8) bool {
            return true;
        }
    }.f, .unload = struct {
        fn f(_: *anyopaque, _: u32) void {}
    }.f });
    const gltf = try st.load("assets/test/gltf/waterfallGuide18.gltf");
    try std.testing.expectError(error.UnknownHandle, st.updateMesh(gltf, data));
}
