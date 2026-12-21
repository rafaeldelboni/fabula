const std = @import("std");
const fbl = @import("fbl.zig");
const j = @import("janet_h.zig");
const jz = @import("jz.zig");
const ecs = @import("ecs.zig");
const render_assets = @import("render_assets.zig");
const effects = @import("effects.zig");
const ui = @import("ui.zig");
const animation = @import("animation.zig");

// The fbl.ent/ cfuns (docs/protocol.md ent/): data-first entities over
// the ECS store. new! copies the props into an engine-owned mutable
// table (the script-private data bag from fbl.ent/data) and reads the
// engine-managed keys (:mesh, :pos, :rot, :scale) into the entity
// itself. Transform state lives in the ECS store; the data bag holds
// script state only.

var registered: ?*State = null;

pub fn register(env: [*c]j.JanetTable, s: *State) fbl.Error!void {
    registered = s;
    const mod = try fbl.module(env, "ent");
    j.janet_def(mod, "new!", j.janet_wrap_cfunction(&cfunNew), "(fbl.ent/new! origin props)\n\nSpawn an entity with the given origin (keyword/symbol/string) and props table/struct -> the entity id. Engine-managed prop keys: :mesh (a mesh handle from fbl.render/load-gltf), :pos [x y z], :rot [x y z w], :scale [x y z], :position-source (an existing entity id). With :position-source, rendering adds the source's displayed position to :pos. Any other keys become the entity's private data (see fbl.ent/data).");
    j.janet_def(mod, "destroy!", j.janet_wrap_cfunction(&cfunDestroy), "(fbl.ent/destroy! id)\n\nDestroy one entity. Mesh references release; GPU resources free when a handle's last user goes.");
    j.janet_def(mod, "remove-by-origin!", j.janet_wrap_cfunction(&cfunRemoveByOrigin), "(fbl.ent/remove-by-origin! origin)\n\nBulk teardown of every entity with the given origin -> count removed. One call reloads a level or clears a group.");
    j.janet_def(mod, "set-pos!", j.janet_wrap_cfunction(&cfunSetPos), "(fbl.ent/set-pos! id [x y z])");
    j.janet_def(mod, "get-pos", j.janet_wrap_cfunction(&cfunGetPos), "(fbl.ent/get-pos id) -> [x y z]");
    j.janet_def(mod, "set-rot!", j.janet_wrap_cfunction(&cfunSetRot), "(fbl.ent/set-rot! id [x y z w])\n\nRotation quaternion.");
    j.janet_def(mod, "get-rot", j.janet_wrap_cfunction(&cfunGetRot), "(fbl.ent/get-rot id) -> [x y z w]");
    j.janet_def(mod, "set-scale!", j.janet_wrap_cfunction(&cfunSetScale), "(fbl.ent/set-scale! id [x y z])");
    j.janet_def(mod, "get-scale", j.janet_wrap_cfunction(&cfunGetScale), "(fbl.ent/get-scale id) -> [x y z]");
    j.janet_def(mod, "set-tint!", j.janet_wrap_cfunction(&cfunSetTint), "(fbl.ent/set-tint! id color)\n\nMultiply an entity's material albedo by color [r g b] or [r g b a] (floats 0-1). The alpha channel also enables alpha blending when below 1.");
    j.janet_def(mod, "get-tint", j.janet_wrap_cfunction(&cfunGetTint), "(fbl.ent/get-tint id) -> [r g b a]\n\nReturn the entity's material tint (default [1 1 1 1]).");
    j.janet_def(mod, "set-material!", j.janet_wrap_cfunction(&cfunSetMaterial), "(fbl.ent/set-material! id props)\n\nOverride an entity's material per draw. props merges keys: :tint [r g b a], :alpha n, :emissive [r g b], :roughness n (0 shiny to 1 matte), :albedo-map / :normal-map / :emissive-map / :roughness-map (image path or texture handle), and :shader handle. A false value clears that key.");
    j.janet_def(mod, "clear-material!", j.janet_wrap_cfunction(&cfunClearMaterial), "(fbl.ent/clear-material! id)\n\nDrop every material override on an entity.");
    j.janet_def(mod, "data", j.janet_wrap_cfunction(&cfunData), "(fbl.ent/data id)\n\nThe per-entity mutable table (FSM state, timers, counters). Engine-owned; seeded from the spawn props' script keys. Keep immutable values inside and swap whole values — no per-frame allocation. Unknown ids throw.");
    j.janet_def(mod, "anim-play!", j.janet_wrap_cfunction(&cfunAnimPlay), "(fbl.ent/anim-play! entity clip opts?)\n\nStart a clip on one entity. opts: :loop bool (default false), :speed number (default keeps current, starts at 1), :fade seconds (crossfade from the current clip, default 0), :start seconds (default 0). A one-shot clip holds its final pose.");
    j.janet_def(mod, "anim-stop!", j.janet_wrap_cfunction(&cfunAnimStop), "(fbl.ent/anim-stop! entity)\n\nStop playback on an entity. Morph weights stay set.");
    j.janet_def(mod, "anim-speed!", j.janet_wrap_cfunction(&cfunAnimSpeed), "(fbl.ent/anim-speed! entity speed)\n\nSet the playback speed factor for an entity's animation (0 freezes, 1 is authored speed).");
    j.janet_def(mod, "anim-time", j.janet_wrap_cfunction(&cfunAnimTime), "(fbl.ent/anim-time entity) -> seconds or nil\n\nCurrent playback time of the entity's active clip.");
    j.janet_def(mod, "anim-clip", j.janet_wrap_cfunction(&cfunAnimClip), "(fbl.ent/anim-clip entity) -> clip index or nil\n\nActive clip index for the entity, or nil when stopped.");
    j.janet_def(mod, "anim-events", j.janet_wrap_cfunction(&cfunAnimEvents), "(fbl.ent/anim-events entity) -> array\n\nAnimation events fired for the entity since the last call. Returns an array of keywords and clears the queue.");
    j.janet_def(mod, "anim-weights!", j.janet_wrap_cfunction(&cfunAnimWeights), "(fbl.ent/anim-weights! entity weights)\n\nSet morph target weights for the entity's mesh. weights is a sequence of numbers, one per morph target (see fbl.render/morph-count).");
    j.janet_def(mod, "anim-weights", j.janet_wrap_cfunction(&cfunAnimWeightsGet), "(fbl.ent/anim-weights entity) -> tuple\n\nCurrent morph target weights for the entity's mesh (zeros when unset).");
    try fbl.merge(env, "ent");
}

pub fn clearRegistered(s: *State) void {
    if (registered == s) registered = null;
}

pub const OnDestroy = struct {
    ctx: *anyopaque,
    call: *const fn (*anyopaque, ecs.Entity) void,
};

pub const MaterialOverride = struct {
    tint: ?[4]f32 = null,
    alpha: ?f32 = null,
    emissive: ?[3]f32 = null,
    roughness: ?f32 = null,
    albedo_map: ?[]u8 = null,
    albedo_texture: ?u32 = null,
    normal_map: ?[]u8 = null,
    normal_texture: ?u32 = null,
    emissive_map: ?[]u8 = null,
    emissive_texture: ?u32 = null,
    roughness_map: ?[]u8 = null,
    roughness_texture: ?u32 = null,
    shader: ?u32 = null,

    pub fn isEmpty(self: *const MaterialOverride) bool {
        return self.tint == null and self.alpha == null and self.emissive == null and
            self.roughness == null and self.albedo_map == null and self.albedo_texture == null and
            self.normal_map == null and self.normal_texture == null and
            self.emissive_map == null and self.emissive_texture == null and
            self.roughness_map == null and self.roughness_texture == null and self.shader == null;
    }

    pub fn effectiveAlpha(self: *const MaterialOverride) f32 {
        const tint_alpha: f32 = if (self.tint) |t| t[3] else 1;
        return (self.alpha orelse 1) * tint_alpha;
    }
};

fn freeOverride(allocator: std.mem.Allocator, m: *const MaterialOverride) void {
    if (m.albedo_map) |p| allocator.free(p);
    if (m.normal_map) |p| allocator.free(p);
    if (m.emissive_map) |p| allocator.free(p);
    if (m.roughness_map) |p| allocator.free(p);
}

pub const State = struct {
    allocator: std.mem.Allocator,
    store: ecs.Store,
    // Wired at boot (engine owns both): mesh handle bookkeeping.
    assets: *render_assets.State,
    effects_state: *effects.State,
    ui_state: *ui.State,
    // entity id -> per-entity material override
    materials: std.AutoHashMapUnmanaged(u32, MaterialOverride) = .empty,
    // Optional teardown hook, set by phys_api: entity destruction also
    // frees the linked rigid body / character.
    on_destroy: ?OnDestroy = null,
    // entity id -> GC-rooted props/data table
    data: std.AutoHashMapUnmanaged(u32, j.Janet) = .empty,
    // entity id -> mesh handle (engine-managed prop, drawn by the host)
    meshes: std.AutoHashMapUnmanaged(u32, u32) = .empty,
    mesh_revision: u64 = 0,
    animations: animation.State,

    pub fn init(
        allocator: std.mem.Allocator,
        assets: *render_assets.State,
        effects_state: *effects.State,
        ui_state: *ui.State,
    ) State {
        return .{
            .allocator = allocator,
            .store = ecs.Store.init(allocator),
            .assets = assets,
            .effects_state = effects_state,
            .ui_state = ui_state,
            .animations = animation.State.init(allocator),
        };
    }

    pub fn deinit(self: *State) void {
        for (self.store.entries.items) |entry| self.release(entry.id.id());
        self.data.deinit(self.allocator);
        self.meshes.deinit(self.allocator);
        {
            var it = self.materials.valueIterator();
            while (it.next()) |m| freeOverride(self.allocator, m);
        }
        self.materials.deinit(self.allocator);
        self.animations.deinit();
        self.store.deinit();
        self.* = undefined;
    }

    fn release(self: *State, id: u32) void {
        self.animations.remove(id);
        if (self.meshes.get(id)) |h| {
            self.assets.release(h);
            _ = self.meshes.remove(id);
            self.mesh_revision +%= 1;
        }
        if (self.data.get(id)) |d| {
            _ = j.janet_gcunroot(d);
            _ = self.data.remove(id);
        }
        if (self.materials.fetchRemove(id)) |entry| freeOverride(self.allocator, &entry.value);
    }

    pub fn materialOf(self: *const State, id: u32) ?*const MaterialOverride {
        return self.materials.getPtr(id);
    }

    pub fn stepAnimations(self: *State, dt: f64) void {
        self.animations.step(self.assets, dt);
    }

    pub fn animPose(self: *const State, id: u32) ?animation.Pose {
        return self.animations.poseFor(id);
    }

    pub fn animMorph(self: *const State, id: u32) ?[]const f32 {
        return self.animations.morphFor(id);
    }

    fn teardown(self: *State, e: ecs.Entity) void {
        if (self.on_destroy) |hook| hook.call(hook.ctx, e);
        self.release(e.id());
        _ = self.store.destroy(e);
    }

    pub fn destroyEntity(self: *State, e: ecs.Entity) void {
        if (self.store.alive(e)) self.teardown(e);
    }
};

fn state() *State {
    return registered orelse j.janet_panic("entity state not initialized");
}

fn idOf(v: j.Janet, comptime fname: []const u8) ecs.Entity {
    if (j.janet_checktype(v, j.JANET_NUMBER) == 0)
        j.janet_panicf("fbl.ent/%s expects an entity id", fname.ptr);
    const n = j.janet_unwrap_number(v);
    if (!(n >= 1 and @floor(n) == n and n <= std.math.maxInt(u32)))
        j.janet_panicf("fbl.ent/%s: unknown entity id", fname.ptr);
    return @fromBackingInt(@intCast(@as(u32, @intFromFloat(n))));
}

fn originOf(v: j.Janet) []const u8 {
    return fbl.valueName(v) orelse
        j.janet_panic("fbl.ent: origin must be a keyword, symbol or string");
}

fn seqLen(v: j.Janet) ?i32 {
    if (j.janet_checktype(v, j.JANET_TUPLE) != 0 or j.janet_checktype(v, j.JANET_ARRAY) != 0)
        return j.janet_length(v);
    return null;
}

var msg_buf: [192]u8 = undefined;

fn numberAt(v: j.Janet, i: i32, comptime fname: []const u8, what: []const u8) f32 {
    const item = j.janet_get(v, j.janet_wrap_integer(i));
    if (j.janet_checktype(item, j.JANET_NUMBER) == 0) {
        fbl.panicFmt(&msg_buf, "fbl.ent/{s}: {s} entries must be numbers", .{ fname, what });
    }
    return @floatCast(j.janet_unwrap_number(item));
}

fn readVecN(v: j.Janet, comptime n: usize, comptime fname: []const u8, comptime what: []const u8) [n]f32 {
    const len = seqLen(v) orelse
        fbl.panicFmt(&msg_buf, "fbl.ent/{s}: {s} must be a number tuple", .{ fname, what });
    if (len != @as(i32, n)) {
        fbl.panicFmt(&msg_buf, "fbl.ent/{s}: {s} must have {d} numbers", .{ fname, what, n });
    }
    var out: [n]f32 = undefined;
    inline for (0..n) |i| out[i] = numberAt(v, @intCast(i), fname, what);
    return out;
}

fn tuple3(v: [3]f32) j.Janet {
    const tuple = j.janet_tuple_begin(3);
    inline for (0..3) |i| tuple[@intCast(i)] = j.janet_wrap_number(v[i]);
    return j.janet_wrap_tuple(j.janet_tuple_end(tuple));
}

fn tuple4(v: [4]f32) j.Janet {
    const tuple = j.janet_tuple_begin(4);
    inline for (0..4) |i| tuple[@intCast(i)] = j.janet_wrap_number(v[i]);
    return j.janet_wrap_tuple(j.janet_tuple_end(tuple));
}

fn hasKey(v: j.Janet, name: [*:0]const u8) bool {
    const got = j.janet_get(v, j.janet_ckeywordv(name));
    return j.janet_checktype(got, j.JANET_NIL) == 0;
}

// Copies the script keys out of props into a fresh engine-owned table.
// Engine-managed keys (:mesh/:pos/:rot/:scale) never enter the bag:
// transforms live in the ECS store, the mesh on the engine side.
fn copyBag(props: j.Janet) j.Janet {
    const is_dict = j.janet_checktype(props, j.JANET_TABLE) != 0 or
        j.janet_checktype(props, j.JANET_STRUCT) != 0;
    if (!is_dict) j.janet_panic("fbl.ent/new!: props must be a table or struct");
    const bag = j.janet_wrap_table(j.janet_table(8));
    // Root before filling: puts can allocate and sweep.
    j.janet_gcroot(bag);
    var key = j.janet_wrap_nil();
    while (true) {
        key = j.janet_next(props, key);
        if (j.janet_checktype(key, j.JANET_NIL) != 0) break;
        if (j.janet_equals(key, j.janet_ckeywordv("mesh")) != 0 or
            j.janet_equals(key, j.janet_ckeywordv("pos")) != 0 or
            j.janet_equals(key, j.janet_ckeywordv("rot")) != 0 or
            j.janet_equals(key, j.janet_ckeywordv("scale")) != 0 or
            j.janet_equals(key, j.janet_ckeywordv("position-source")) != 0 or
            j.janet_equals(key, j.janet_ckeywordv("tint")) != 0) continue;
        const value = j.janet_get(props, key);
        j.janet_put(bag, key, value);
    }
    return bag;
}

fn cfunNew(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 2);
    const st = state();
    const origin = originOf(argv[0]);
    const props = argv[1];
    if (!fbl.isMap(props)) j.janet_panic("fbl.ent/new!: props must be a table or struct");

    var transform: ecs.Transform = .{};
    if (hasKey(props, "pos")) transform.pos = readVecN(j.janet_get(props, j.janet_ckeywordv("pos")), 3, "new!", "pos");
    if (hasKey(props, "rot")) transform.rot = readVecN(j.janet_get(props, j.janet_ckeywordv("rot")), 4, "new!", "rot");
    if (hasKey(props, "scale")) transform.scale = readVecN(j.janet_get(props, j.janet_ckeywordv("scale")), 3, "new!", "scale");
    if (hasKey(props, "position-source")) {
        const id = idOf(j.janet_get(props, j.janet_ckeywordv("position-source")), "new!");
        if (!st.store.alive(id)) j.janet_panic("fbl.ent/new!: unknown :position-source entity");
        transform.position_source = id;
    }

    const tint_value = j.janet_get(props, j.janet_ckeywordv("tint"));
    const tint: ?[4]f32 = if (j.janet_checktype(tint_value, j.JANET_NIL) != 0) null else readColor4(tint_value, "new!", "tint");

    const mesh = j.janet_get(props, j.janet_ckeywordv("mesh"));
    const handle: ?u32 = if (j.janet_checktype(mesh, j.JANET_NIL) != 0) null else meshHandle(st, mesh);
    st.data.ensureUnusedCapacity(st.allocator, 1) catch j.janet_panic("fbl.ent/new!: out of memory");
    if (handle != null) {
        st.meshes.ensureUnusedCapacity(st.allocator, 1) catch j.janet_panic("fbl.ent/new!: out of memory");
    }
    if (tint != null) st.materials.ensureUnusedCapacity(st.allocator, 1) catch j.janet_panic("fbl.ent/new!: out of memory");
    const e = st.store.spawnNamed(origin) catch j.janet_panic("fbl.ent/new!: out of memory");
    st.store.transform(e).?.* = transform;
    st.data.putAssumeCapacityNoClobber(e.id(), copyBag(props));
    if (handle) |id| {
        st.assets.retain(id);
        st.meshes.putAssumeCapacityNoClobber(e.id(), id);
        st.mesh_revision +%= 1;
    }
    if (tint) |c| st.materials.putAssumeCapacityNoClobber(e.id(), .{ .tint = c });
    return j.janet_wrap_integer(@intCast(e.id()));
}

fn meshHandle(st: *State, mesh: j.Janet) u32 {
    if (j.janet_checktype(mesh, j.JANET_NUMBER) == 0)
        j.janet_panic("fbl.ent/new!: :mesh must be a mesh handle (fbl.render/load-gltf)");
    const n = j.janet_unwrap_number(mesh);
    if (!(n >= 1 and @floor(n) == n and n <= std.math.maxInt(u32)))
        j.janet_panic("fbl.ent/new!: unknown mesh handle");
    const handle: u32 = @intFromFloat(n);
    if (!st.assets.exists(handle)) j.janet_panic("fbl.ent/new!: unknown mesh handle");
    return handle;
}

fn cfunDestroy(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 1);
    const st = state();
    const e = idOf(argv[0], "destroy!");
    if (!st.store.alive(e)) j.janet_panic("fbl.ent/destroy!: unknown entity id");
    st.teardown(e);
    return j.janet_wrap_nil();
}

fn cfunRemoveByOrigin(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 1);
    const st = state();
    const origin = originOf(argv[0]);
    const o = st.store.origin_names.get(origin) orelse return j.janet_wrap_integer(0);
    var removed: usize = 0;
    var index: usize = 0;
    while (index < st.store.entries.items.len) {
        const entry = st.store.entries.items[index];
        if (entry.origin == o) {
            st.teardown(entry.id);
            removed += 1;
        } else {
            index += 1;
        }
    }
    return j.janet_wrap_integer(@intCast(removed));
}

fn transformOf(e: ecs.Entity, comptime fname: []const u8) *ecs.Transform {
    const st = state();
    return st.store.transform(e) orelse
        j.janet_panicf("fbl.ent/%s: unknown entity id", fname.ptr);
}

fn cfunSetPos(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 2);
    transformOf(idOf(argv[0], "set-pos!"), "set-pos!").pos = readVecN(argv[1], 3, "set-pos!", "pos");
    return j.janet_wrap_nil();
}

fn cfunGetPos(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 1);
    return tuple3(transformOf(idOf(argv[0], "get-pos"), "get-pos").pos);
}

fn cfunSetRot(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 2);
    transformOf(idOf(argv[0], "set-rot!"), "set-rot!").rot = readVecN(argv[1], 4, "set-rot!", "rot");
    return j.janet_wrap_nil();
}

fn cfunGetRot(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 1);
    return tuple4(transformOf(idOf(argv[0], "get-rot"), "get-rot").rot);
}

fn cfunSetScale(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 2);
    transformOf(idOf(argv[0], "set-scale!"), "set-scale!").scale = readVecN(argv[1], 3, "set-scale!", "scale");
    return j.janet_wrap_nil();
}

fn cfunGetScale(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 1);
    return tuple3(transformOf(idOf(argv[0], "get-scale"), "get-scale").scale);
}

fn readColor4(v: j.Janet, comptime fname: []const u8, what: []const u8) [4]f32 {
    const len = seqLen(v) orelse
        fbl.panicFmt(&msg_buf, "fbl.ent/{s}: {s} must be a number tuple", .{ fname, what });
    if (len != 3 and len != 4)
        fbl.panicFmt(&msg_buf, "fbl.ent/{s}: {s} must have 3 or 4 numbers", .{ fname, what });
    var out: [4]f32 = .{ 0, 0, 0, 1 };
    for (0..@intCast(len)) |i| {
        const item = j.janet_get(v, j.janet_wrap_integer(@intCast(i)));
        const n = fbl.finiteFloat(item) orelse
            fbl.panicFmt(&msg_buf, "fbl.ent/{s}: {s} entries must be finite numbers", .{ fname, what });
        if (n < 0 or n > 1)
            fbl.panicFmt(&msg_buf, "fbl.ent/{s}: {s} entries must be in 0..1", .{ fname, what });
        out[i] = n;
    }
    return out;
}

fn readColor3(v: j.Janet, comptime fname: []const u8, what: []const u8) [3]f32 {
    const c = readColor4(v, fname, what);
    return .{ c[0], c[1], c[2] };
}

fn readScalar01(v: j.Janet, comptime fname: []const u8, what: []const u8) f32 {
    const n = fbl.finiteFloat(v) orelse
        fbl.panicFmt(&msg_buf, "fbl.ent/{s}: :{s} must be a finite number", .{ fname, what });
    if (n < 0 or n > 1)
        fbl.panicFmt(&msg_buf, "fbl.ent/{s}: :{s} must be in 0..1", .{ fname, what });
    return n;
}

fn readMaterialPath(v: j.Janet, comptime fname: []const u8, what: []const u8) []const u8 {
    const path = fbl.valueName(v) orelse
        fbl.panicFmt(&msg_buf, "fbl.ent/{s}: :{s} must be a path string", .{ fname, what });
    if (path.len == 0 or std.mem.indexOfScalar(u8, path, 0) != null)
        fbl.panicFmt(&msg_buf, "fbl.ent/{s}: :{s} must be a nonempty path", .{ fname, what });
    return path;
}

fn setOwnedPath(st: *State, field: *?[]u8, value: ?[]const u8, comptime fname: []const u8) void {
    const next: ?[]u8 = if (value) |path|
        st.allocator.dupe(u8, path) catch fbl.panicFmt(&msg_buf, "fbl.ent/{s}: out of memory", .{fname})
    else
        null;
    if (field.*) |old| st.allocator.free(old);
    field.* = next;
}

const MapValue = union(enum) { path: []const u8, texture: u32 };

fn readMapValue(st: *State, v: j.Janet, comptime fname: []const u8, what: []const u8) MapValue {
    if (j.janet_checktype(v, j.JANET_NUMBER) != 0) {
        const n = j.janet_unwrap_number(v);
        if (!(n >= 1 and @floor(n) == n and n <= std.math.maxInt(u32)))
            fbl.panicFmt(&msg_buf, "fbl.ent/{s}: unknown texture handle for :{s}", .{ fname, what });
        const handle: u32 = @intFromFloat(n);
        if (!st.ui_state.isTextureHandle(handle))
            fbl.panicFmt(&msg_buf, "fbl.ent/{s}: unknown texture handle for :{s}", .{ fname, what });
        return .{ .texture = handle };
    }
    return .{ .path = readMaterialPath(v, fname, what) };
}

fn setMapValue(
    st: *State,
    path_field: *?[]u8,
    texture_field: *?u32,
    value: ?MapValue,
    comptime fname: []const u8,
    what: []const u8,
) void {
    if (value) |mv| switch (mv) {
        .path => |path| {
            setOwnedPath(st, path_field, path, fname);
            texture_field.* = null;
        },
        .texture => |handle| {
            setOwnedPath(st, path_field, null, fname);
            texture_field.* = handle;
        },
    } else {
        setOwnedPath(st, path_field, null, fname);
        texture_field.* = null;
    }
    _ = what;
}

fn applyMaterialProps(st: *State, e: ecs.Entity, props: j.Janet, comptime fname: []const u8) void {
    if (!fbl.isMap(props)) fbl.panicFmt(&msg_buf, "fbl.ent/{s}: props must be a table or struct", .{fname});
    st.materials.ensureUnusedCapacity(st.allocator, 1) catch
        fbl.panicFmt(&msg_buf, "fbl.ent/{s}: out of memory", .{fname});
    const slot = st.materials.getOrPutAssumeCapacity(e.id());
    if (!slot.found_existing) slot.value_ptr.* = .{};
    const m = slot.value_ptr;

    var key = j.janet_wrap_nil();
    while (true) {
        key = j.janet_next(props, key);
        if (j.janet_checktype(key, j.JANET_NIL) != 0) break;
        const name = fbl.valueName(key) orelse
            fbl.panicFmt(&msg_buf, "fbl.ent/{s}: material keys must be keywords or symbols", .{fname});
        const value = j.janet_get(props, key);
        const nil = j.janet_checktype(value, j.JANET_NIL) != 0 or
            (j.janet_checktype(value, j.JANET_BOOLEAN) != 0 and j.janet_truthy(value) == 0);
        if (std.mem.eql(u8, name, "tint")) {
            m.tint = if (nil) null else readColor4(value, fname, "tint");
        } else if (std.mem.eql(u8, name, "alpha")) {
            m.alpha = if (nil) null else readScalar01(value, fname, "alpha");
        } else if (std.mem.eql(u8, name, "emissive")) {
            m.emissive = if (nil) null else readColor3(value, fname, "emissive");
        } else if (std.mem.eql(u8, name, "roughness")) {
            m.roughness = if (nil) null else readScalar01(value, fname, "roughness");
        } else if (std.mem.eql(u8, name, "albedo-map")) {
            setMapValue(st, &m.albedo_map, &m.albedo_texture, if (nil) null else readMapValue(st, value, fname, "albedo-map"), fname, "albedo-map");
        } else if (std.mem.eql(u8, name, "normal-map")) {
            setMapValue(st, &m.normal_map, &m.normal_texture, if (nil) null else readMapValue(st, value, fname, "normal-map"), fname, "normal-map");
        } else if (std.mem.eql(u8, name, "emissive-map")) {
            setMapValue(st, &m.emissive_map, &m.emissive_texture, if (nil) null else readMapValue(st, value, fname, "emissive-map"), fname, "emissive-map");
        } else if (std.mem.eql(u8, name, "roughness-map")) {
            setMapValue(st, &m.roughness_map, &m.roughness_texture, if (nil) null else readMapValue(st, value, fname, "roughness-map"), fname, "roughness-map");
        } else if (std.mem.eql(u8, name, "shader")) {
            if (nil) {
                m.shader = null;
            } else {
                if (j.janet_checktype(value, j.JANET_NUMBER) == 0)
                    fbl.panicFmt(&msg_buf, "fbl.ent/{s}: :shader must be a shader handle", .{fname});
                const n = j.janet_unwrap_number(value);
                if (!(n >= 1 and @floor(n) == n and n <= std.math.maxInt(u32)))
                    fbl.panicFmt(&msg_buf, "fbl.ent/{s}: unknown shader handle", .{fname});
                const handle: u32 = @intFromFloat(n);
                if (!st.effects_state.existsShader(handle))
                    fbl.panicFmt(&msg_buf, "fbl.ent/{s}: unknown shader handle", .{fname});
                m.shader = handle;
            }
        } else {
            fbl.panicFmt(&msg_buf, "fbl.ent/{s}: unknown material key :{s}", .{ fname, name });
        }
    }
    if (m.isEmpty()) {
        freeOverride(st.allocator, m);
        _ = st.materials.remove(e.id());
    }
}

fn cfunSetTint(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 2);
    const st = state();
    const e = idOf(argv[0], "set-tint!");
    if (!st.store.alive(e)) j.janet_panic("fbl.ent/set-tint!: unknown entity id");
    st.materials.ensureUnusedCapacity(st.allocator, 1) catch j.janet_panic("fbl.ent/set-tint!: out of memory");
    const gop = st.materials.getOrPutAssumeCapacity(e.id());
    if (!gop.found_existing) gop.value_ptr.* = .{};
    gop.value_ptr.tint = readColor4(argv[1], "set-tint!", "color");
    return j.janet_wrap_nil();
}

fn cfunGetTint(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 1);
    const st = state();
    const e = idOf(argv[0], "get-tint");
    if (!st.store.alive(e)) j.janet_panic("fbl.ent/get-tint: unknown entity id");
    const tint: [4]f32 = if (st.materials.getPtr(e.id())) |m| (m.tint orelse .{ 1, 1, 1, 1 }) else .{ 1, 1, 1, 1 };
    return tuple4(tint);
}

fn cfunSetMaterial(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 2);
    const st = state();
    const e = idOf(argv[0], "set-material!");
    if (!st.store.alive(e)) j.janet_panic("fbl.ent/set-material!: unknown entity id");
    applyMaterialProps(st, e, argv[1], "set-material!");
    return j.janet_wrap_nil();
}

fn cfunClearMaterial(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 1);
    const st = state();
    const e = idOf(argv[0], "clear-material!");
    if (!st.store.alive(e)) j.janet_panic("fbl.ent/clear-material!: unknown entity id");
    if (st.materials.fetchRemove(e.id())) |entry| freeOverride(st.allocator, &entry.value);
    return j.janet_wrap_nil();
}

fn cfunData(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 1);
    const st = state();
    const e = idOf(argv[0], "data");
    if (st.data.get(e.id())) |bag| return bag;
    if (!st.store.alive(e)) j.janet_panic("fbl.ent/data: unknown entity id");

    st.data.ensureUnusedCapacity(st.allocator, 1) catch j.janet_panic("fbl.ent/data: out of memory");
    const bag = j.janet_wrap_table(j.janet_table(0));
    j.janet_gcroot(bag);
    st.data.putAssumeCapacity(e.id(), bag);
    return bag;
}

fn aliveEntity(st: *State, v: j.Janet, comptime fname: []const u8) ecs.Entity {
    const e = idOf(v, fname);
    if (!st.store.alive(e)) fbl.panicFmt(&msg_buf, "fbl.ent/{s}: unknown entity id", .{fname});
    return e;
}

fn entityMeshHandle(st: *State, e: ecs.Entity, comptime fname: []const u8) u32 {
    return st.meshes.get(e.id()) orelse
        fbl.panicFmt(&msg_buf, "fbl.ent/{s}: entity has no :mesh", .{fname});
}

fn clipIndexOf(v: j.Janet, comptime fname: []const u8) usize {
    if (j.janet_checktype(v, j.JANET_NUMBER) == 0)
        fbl.panicFmt(&msg_buf, "fbl.ent/{s}: clip must be a non-negative integer", .{fname});
    const n = j.janet_unwrap_number(v);
    if (!(n >= 0 and n <= std.math.maxInt(c_int) and @floor(n) == n))
        fbl.panicFmt(&msg_buf, "fbl.ent/{s}: clip must be a non-negative integer", .{fname});
    return @intFromFloat(n);
}

fn animOptNumber(props: j.Janet, key: [*:0]const u8, comptime fname: []const u8, min_value: f64) ?f64 {
    const value = j.janet_get(props, j.janet_ckeywordv(key));
    if (j.janet_checktype(value, j.JANET_NIL) != 0) return null;
    const n = fbl.finiteFloat(value) orelse
        fbl.panicFmt(&msg_buf, "fbl.ent/{s}: :{s} must be a finite number", .{ fname, key });
    if (@as(f64, n) < min_value)
        fbl.panicFmt(&msg_buf, "fbl.ent/{s}: :{s} must be >= {d}", .{ fname, key, min_value });
    return @floatCast(n);
}

fn cfunAnimPlay(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    if (argc != 2 and argc != 3) j.janet_arity(argc, 2, 3);
    const st = state();
    const e = aliveEntity(st, argv[0], "anim-play!");
    const handle = entityMeshHandle(st, e, "anim-play!");
    const clip = clipIndexOf(argv[1], "anim-play!");
    var opts = animation.PlayOptions{};
    if (argc == 3) {
        if (!fbl.isMap(argv[2])) j.janet_panic("fbl.ent/anim-play!: opts must be a table or struct");
        const props = argv[2];
        var key = j.janet_wrap_nil();
        while (true) {
            key = j.janet_next(props, key);
            if (j.janet_checktype(key, j.JANET_NIL) != 0) break;
            const name = fbl.valueName(key) orelse
                j.janet_panic("fbl.ent/anim-play!: opts keys must be keywords or symbols");
            const value = j.janet_get(props, key);
            if (std.mem.eql(u8, name, "loop")) {
                if (j.janet_checktype(value, j.JANET_BOOLEAN) == 0)
                    j.janet_panic("fbl.ent/anim-play!: :loop must be a boolean");
                opts.loop = j.janet_unwrap_boolean(value) != 0;
            } else if (std.mem.eql(u8, name, "speed")) {
                opts.speed = animOptNumber(props, "speed", "anim-play!", 0);
            } else if (std.mem.eql(u8, name, "fade")) {
                opts.fade = animOptNumber(props, "fade", "anim-play!", 0) orelse 0;
            } else if (std.mem.eql(u8, name, "start")) {
                opts.start = animOptNumber(props, "start", "anim-play!", 0) orelse 0;
            } else {
                fbl.panicFmt(&msg_buf, "fbl.ent/anim-play!: unknown option :{s}", .{name});
            }
        }
    }
    st.animations.play(e.id(), handle, clip, opts, st.assets) catch |err| switch (err) {
        error.UnknownClip => j.janet_panic("fbl.ent/anim-play!: unknown animation clip"),
        error.OutOfMemory => j.janet_panic("fbl.ent/anim-play!: out of memory"),
    };
    return j.janet_wrap_nil();
}

fn cfunAnimStop(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 1);
    const st = state();
    const e = aliveEntity(st, argv[0], "anim-stop!");
    st.animations.stop(e.id());
    return j.janet_wrap_nil();
}

fn cfunAnimSpeed(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 2);
    const st = state();
    const e = aliveEntity(st, argv[0], "anim-speed!");
    const handle = entityMeshHandle(st, e, "anim-speed!");
    const speed = fbl.finiteFloat(argv[1]) orelse
        j.janet_panic("fbl.ent/anim-speed!: speed must be a finite number");
    if (speed < 0) j.janet_panic("fbl.ent/anim-speed!: speed must be >= 0");
    st.animations.setSpeed(e.id(), handle, speed) catch j.janet_panic("fbl.ent/anim-speed!: out of memory");
    return j.janet_wrap_nil();
}

fn cfunAnimTime(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 1);
    const st = state();
    const e = aliveEntity(st, argv[0], "anim-time");
    const time = st.animations.timeOf(e.id()) orelse return j.janet_wrap_nil();
    return j.janet_wrap_number(time);
}

fn cfunAnimClip(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 1);
    const st = state();
    const e = aliveEntity(st, argv[0], "anim-clip");
    const clip = st.animations.clipOf(e.id()) orelse return j.janet_wrap_nil();
    return j.janet_wrap_integer(@intCast(clip));
}

fn cfunAnimEvents(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 1);
    const st = state();
    const e = aliveEntity(st, argv[0], "anim-events");
    const events = st.animations.eventsOf(e.id());
    const arr = j.janet_array(@intCast(events.len));
    const arr_value = j.janet_wrap_array(arr);
    j.janet_gcroot(arr_value);
    for (events) |name| {
        j.janet_array_push(arr, j.janet_keywordv(name.ptr, @as(i32, @intCast(name.len))));
    }
    _ = j.janet_gcunroot(arr_value);
    st.animations.clearEvents(e.id());
    return arr_value;
}

fn cfunAnimWeights(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 2);
    const st = state();
    const e = aliveEntity(st, argv[0], "anim-weights!");
    const handle = entityMeshHandle(st, e, "anim-weights!");
    const expected = st.assets.morphCount(handle);
    const len = seqLen(argv[1]) orelse
        j.janet_panic("fbl.ent/anim-weights!: weights must be a sequence of numbers");
    if (len != @as(i32, @intCast(expected)))
        fbl.panicFmt(&msg_buf, "fbl.ent/anim-weights!: expected {d} weights", .{expected});
    var stack_buf: [16]f32 = undefined;
    var heap: std.ArrayListUnmanaged(f32) = .empty;
    defer heap.deinit(st.allocator);
    const values: []f32 = if (expected <= stack_buf.len)
        stack_buf[0..expected]
    else blk: {
        heap.ensureTotalCapacity(st.allocator, expected) catch
            j.janet_panic("fbl.ent/anim-weights!: out of memory");
        break :blk heap.allocatedSlice()[0..expected];
    };
    for (values, 0..) |*slot, i| {
        const item = j.janet_get(argv[1], j.janet_wrap_integer(@intCast(i)));
        const n = fbl.finiteFloat(item) orelse
            j.janet_panic("fbl.ent/anim-weights!: weights must be finite numbers");
        slot.* = n;
    }
    st.animations.setWeights(e.id(), handle, values) catch
        j.janet_panic("fbl.ent/anim-weights!: out of memory");
    return j.janet_wrap_nil();
}

fn cfunAnimWeightsGet(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 1);
    const st = state();
    const e = aliveEntity(st, argv[0], "anim-weights");
    const handle = entityMeshHandle(st, e, "anim-weights");
    const count = st.assets.morphCount(handle);
    const weights = st.animations.weightsOf(e.id());
    const tuple = j.janet_tuple_begin(@intCast(count));
    for (0..count) |i| {
        const value: f32 = if (weights) |w| (if (i < w.len) w[i] else 0) else 0;
        tuple[@intCast(i)] = j.janet_wrap_number(value);
    }
    return j.janet_wrap_tuple(j.janet_tuple_end(tuple));
}

test "ent cfuns: spawn, data bag, transforms, teardown" {
    const engine = try @import("engine.zig").Engine.boot(.{});
    defer engine.shutdown();

    const id = try engine.eval(
        \\(do (def e (fbl.ent/new! :level {:pos [1 2 3] :hp 5}))
        \\     (def v (fbl.ent/get-pos e))
        \\     (put (fbl.ent/data e) :hp 6)
        \\     (if (and (= (v 0) 1) (= (get (fbl.ent/data e) :hp) 6))
        \\       e (error "ent round-trip failed")))
    );
    try std.testing.expectEqual(@as(c_int, 1), j.janet_unwrap_integer(id));

    // Scale/rot round-trip and the engine-managed keys stay off the bag.
    _ = try engine.eval(
        \\(do (def e (fbl.ent/new! :b {:scale [1 1 1] :mesh-tag :x}))
        \\     (fbl.ent/set-scale! e [3 3 3])
        \\     (if (and (= 3 (last (fbl.ent/get-scale e))) (nil? (get (fbl.ent/data e) :scale))
        \\              (= :x (get (fbl.ent/data e) :mesh-tag)))
        \\       nil (error "scale bag mismatch")))
    );

    // Bulk teardown keeps other origins.
    _ = try engine.eval("(fbl.ent/new! :b {:pos [0 0 1]})");
    const removed = try engine.eval("(fbl.ent/remove-by-origin! :b)");
    try std.testing.expectEqual(@as(c_int, 2), j.janet_unwrap_integer(removed));
    const alive = try engine.eval("(= (type (fbl.ent/data 1)) :table)");
    try std.testing.expectEqual(@as(c_int, 1), j.janet_truthy(alive));

    // Errors: bad origin, unknown ids, bad vector shapes.
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.ent/new!)"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.ent/new! 7 {})"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.ent/new! :invalid {:pos [1 2]})"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.ent/new! :invalid {:mesh 999})"));
    try std.testing.expect(try engine.evalBoolean("(= 0 (fbl.ent/remove-by-origin! :invalid))"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.ent/get-pos 42)"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.ent/set-pos! 1 [0 0])"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.ent/set-rot! 1 [1 2 3])"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.ent/destroy! 999)"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.ent/data 999)"));

    // destroy! clears the id; data reads fail afterwards.
    _ = try engine.eval("(fbl.ent/new! :c {})");
    _ = try engine.eval("(fbl.ent/destroy! 4)");
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.ent/get-pos 4)"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.ent/data 4)"));

    try std.testing.expectEqual(@as(u64, 0), engine.ent.mesh_revision);
    _ = try engine.eval(
        \\(fbl.ent/new! :mesh {:mesh (fbl.render/load-gltf "assets/test/gltf/waterfallGuide18.gltf")})
    );
    try std.testing.expectEqual(@as(u64, 1), engine.ent.mesh_revision);
    _ = try engine.eval("(fbl.ent/remove-by-origin! :mesh)");
    try std.testing.expectEqual(@as(u64, 2), engine.ent.mesh_revision);
}

test "ent animation cfuns drive per-entity playback, events, speed, and morph weights" {
    const engine = try @import("engine.zig").Engine.boot(.{});
    defer engine.shutdown();
    const st = engine.assets;
    const L = struct {
        fn load(_: *anyopaque, _: u32, _: [:0]const u8) bool {
            return true;
        }
        fn unload(_: *anyopaque, _: u32) void {}
    };
    st.setLoader(.{ .ctx = @ptrCast(st), .load = L.load, .unload = L.unload });
    const A = struct {
        fn count(_: *anyopaque, handle: u32) callconv(.c) c_int {
            return if (handle == 1) 4 else 0;
        }
        fn frame(_: *anyopaque, _: u32, _: c_int, _: f64) callconv(.c) void {}
        fn info(_: *anyopaque, handle: u32, anim: c_int, out: *render_assets.ClipInfo) bool {
            if (handle != 1 or anim < 0 or anim >= 4) return false;
            out.* = switch (anim) {
                0 => .{ .duration = 1.0, .pose_duration = 1.0 },
                1 => .{ .duration = 2.0, .pose_duration = 2.0 },
                2 => .{ .duration = 0.5, .pose_duration = 0.5 },
                else => .{ .duration = 0, .pose_duration = 0 },
            };
            return true;
        }
    };
    st.setAnimHooks(.{ .ctx = @ptrCast(st), .count = A.count, .frame = A.frame, .info = A.info });

    // Handle 1 is robot.glb (anim hooks), handle 2 is morph.glb (2 targets).
    _ = try engine.eval("(fbl.render/load-gltf \"assets/examples/robot.glb\")");
    _ = try engine.eval("(fbl.render/load-gltf \"assets/examples/morph.glb\")");
    try std.testing.expectEqual(@as(c_int, 2), j.janet_unwrap_integer(try engine.eval("(fbl.render/morph-count 2)")));

    _ = try engine.eval("(fbl.ent/new! :anim {:mesh 1})");
    _ = try engine.eval("(fbl.ent/new! :morph {:mesh 2})");
    _ = try engine.eval("(fbl.render/anim-events! 1 0 [{:time 0.25 :name :step} {:time 0.75 :name :step}])");

    // Two entities sharing handle 1 keep independent playback state.
    _ = try engine.eval("(fbl.ent/new! :anim {:mesh 1})");
    _ = try engine.eval("(fbl.ent/anim-play! 1 0 {:loop true :speed 2})");
    _ = try engine.eval("(fbl.ent/anim-play! 3 1 {:loop true :speed 0.5})");
    try std.testing.expectEqual(@as(c_int, 0), j.janet_unwrap_integer(try engine.eval("(fbl.ent/anim-clip 1)")));
    try std.testing.expectEqual(@as(c_int, 1), j.janet_unwrap_integer(try engine.eval("(fbl.ent/anim-clip 3)")));
    // Start event fires immediately and is drained.
    try std.testing.expectEqual(@as(c_int, 0), j.janet_unwrap_integer(try engine.eval("(length (fbl.ent/anim-events 1))")));
    try engine.runFrame(1.0 / 8.0);
    // 2x speed over 0.125 s: time 0.25, crossed :step.
    try std.testing.expectApproxEqAbs(@as(f64, 0.25), j.janet_unwrap_number(try engine.eval("(fbl.ent/anim-time 1)")), 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 0.0625), j.janet_unwrap_number(try engine.eval("(fbl.ent/anim-time 3)")), 1e-9);
    try std.testing.expect(try engine.evalBoolean("(= :step ((fbl.ent/anim-events 1) 0))"));
    try std.testing.expectEqual(@as(c_int, 0), j.janet_unwrap_integer(try engine.eval("(length (fbl.ent/anim-events 1))")));

    // Crossfade: clip 0 fades into clip 1; pose exposes previous + active.
    _ = try engine.eval("(fbl.ent/anim-play! 1 1 {:loop true :fade 0.5})");
    {
        const p = engine.ent.animPose(1).?;
        try std.testing.expectEqual(@as(usize, 0), p.a_anim);
        try std.testing.expectEqual(@as(?usize, 1), p.b_anim);
    }
    try engine.runFrame(0.25);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), engine.ent.animPose(1).?.blend, 1e-6);
    try engine.runFrame(0.25);
    try std.testing.expect(engine.ent.animPose(1).?.b_anim == null);

    // Speed control and stop.
    _ = try engine.eval("(fbl.ent/anim-speed! 1 0)");
    const frozen = j.janet_unwrap_number(try engine.eval("(fbl.ent/anim-time 1)"));
    try engine.runFrame(0.5);
    try std.testing.expectApproxEqAbs(frozen, j.janet_unwrap_number(try engine.eval("(fbl.ent/anim-time 1)")), 1e-9);
    _ = try engine.eval("(fbl.ent/anim-stop! 1)");
    try std.testing.expect(try engine.evalBoolean("(nil? (fbl.ent/anim-clip 1))"));
    try std.testing.expect(try engine.evalBoolean("(nil? (fbl.ent/anim-time 1))"));

    // Morph weights on the morph asset entity; defaults are zeros.
    try std.testing.expect(try engine.evalBoolean("(= [0 0] (fbl.ent/anim-weights 2))"));
    _ = try engine.eval("(fbl.ent/anim-weights! 2 [0.25 0.75])");
    try std.testing.expectEqualSlices(f32, &.{ 0.25, 0.75 }, engine.ent.animMorph(2).?);
    try std.testing.expect(try engine.evalBoolean("(= 0.75 ((fbl.ent/anim-weights 2) 1))"));
    // Validation errors.
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.ent/anim-play! 1 99 {})"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.ent/anim-play! 1 0 {:speed -1})"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.ent/anim-play! 1 0 {:blob 1})"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.ent/anim-play! 2 0 {})"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.ent/anim-weights! 2 [1])"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.ent/anim-weights! 1 [1 0])"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.ent/anim-speed! 1 -2)"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/anim-events! 1 9 [])"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/anim-events! 1 0 [{:time -1 :name :bad}])"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/anim-events! 1 0 [{:time 1}])"));

    // Destroying an entity frees its animation state.
    _ = try engine.eval("(fbl.ent/destroy! 2)");
    try std.testing.expect(engine.ent.animMorph(2) == null);
}

test "ent material cfuns override tint, alpha, maps, and clean up on destroy" {
    const engine = try @import("engine.zig").Engine.boot(.{});
    defer engine.shutdown();

    const id = try engine.eval("(fbl.ent/new! :mat {:tint [1 0.5 0.25 0.75]})");
    const id_num: u32 = @intFromFloat(j.janet_unwrap_number(id));
    const m = engine.ent.materialOf(id_num).?;
    try std.testing.expectEqual([4]f32{ 1, 0.5, 0.25, 0.75 }, m.tint.?);
    try std.testing.expectApproxEqAbs(@as(f32, 0.75), m.effectiveAlpha(), 0.0001);
    try std.testing.expect(try engine.evalBoolean("(= [1 0.5 0.25 0.75] (fbl.ent/get-tint 1))"));
    // Engine-managed tint stays off the private data bag.
    try std.testing.expect(try engine.evalBoolean("(nil? (get (fbl.ent/data 1) :tint))"));

    _ = try engine.eval(
        \\(fbl.ent/set-material! 1 {:alpha 0.4 :emissive [0.2 0.4 0.6]
        \\                       :roughness 0.25 :normal-map "n.png"
        \\                       :emissive-map "e.png" :roughness-map "r.png"})
    );
    const m2 = engine.ent.materialOf(id_num).?;
    try std.testing.expectApproxEqAbs(@as(f32, 0.3), m2.effectiveAlpha(), 0.0001);
    try std.testing.expectEqual([3]f32{ 0.2, 0.4, 0.6 }, m2.emissive.?);
    try std.testing.expectEqualStrings("n.png", m2.normal_map.?);
    try std.testing.expectEqualStrings("e.png", m2.emissive_map.?);
    try std.testing.expectEqualStrings("r.png", m2.roughness_map.?);
    try std.testing.expectApproxEqAbs(@as(f32, 0.25), m2.roughness.?, 0.0001);

    // nil clears one key; set-tint! replaces the tint; clear-material! drops all.
    _ = try engine.eval("(fbl.ent/set-material! 1 {:normal-map false :alpha false})");
    try std.testing.expect(engine.ent.materialOf(id_num).?.normal_map == null);
    try std.testing.expect(engine.ent.materialOf(id_num).?.alpha == null);
    _ = try engine.eval("(fbl.ent/set-tint! 1 [1 0 0 1])");
    try std.testing.expectEqual([4]f32{ 1, 0, 0, 1 }, engine.ent.materialOf(id_num).?.tint.?);
    _ = try engine.eval("(fbl.ent/clear-material! 1)");
    try std.testing.expect(engine.ent.materialOf(id_num) == null);
    try std.testing.expect(try engine.evalBoolean("(= [1 1 1 1] (fbl.ent/get-tint 1))"));

    // Destroying the entity frees its override; bad props throw.
    _ = try engine.eval("(fbl.ent/set-material! 1 {:tint [0.5 0.5 0.5 1]})");
    _ = try engine.eval("(fbl.ent/destroy! 1)");
    try std.testing.expect(engine.ent.materialOf(id_num) == null);
    _ = try engine.eval("(fbl.ent/new! :mat {})");
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.ent/set-tint! 2 [2 0 0])"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.ent/set-material! 2 {:alpha 1.5})"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.ent/set-material! 2 {:blob 1})"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.ent/set-material! 2 {:normal-map \"\"})"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.ent/set-material! 2 {:shader 99})"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.ent/set-material! 99 {:alpha 0.5})"));
}
