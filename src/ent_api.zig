const std = @import("std");
const fbl = @import("fbl.zig");
const j = @import("janet_h.zig");
const jz = @import("jz.zig");
const ecs = @import("ecs.zig");
const render_assets = @import("render_assets.zig");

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
    j.janet_def(mod, "new!", j.janet_wrap_cfunction(&cfunNew), "(fbl.ent/new! origin props)\n\nSpawn an entity with the given origin (keyword/symbol/string) and props table/struct -> the entity id. Engine-managed prop keys: :mesh (a mesh handle from fbl.render/load-gltf), :pos [x y z], :rot [x y z w], :scale [x y z]. Any other keys become the entity's private data (see fbl.ent/data).");
    j.janet_def(mod, "destroy!", j.janet_wrap_cfunction(&cfunDestroy), "(fbl.ent/destroy! id)\n\nDestroy one entity. Mesh references release; GPU resources free when a handle's last user goes.");
    j.janet_def(mod, "alive?", j.janet_wrap_cfunction(&cfunAlive), "(fbl.ent/alive? id)\n\nTrue while the entity exists. The guard for script-side id lists: teardowns are immediate (body-remove!, destroy!, origin cleanup, a netrepl client on the live game), so filter lists before any ent-state read — calls on dead ids throw.");
    j.janet_def(mod, "remove-by-origin!", j.janet_wrap_cfunction(&cfunRemoveByOrigin), "(fbl.ent/remove-by-origin! origin)\n\nBulk teardown of every entity with the given origin -> count removed. One call reloads a level or clears a group.");
    j.janet_def(mod, "set-pos!", j.janet_wrap_cfunction(&cfunSetPos), "(fbl.ent/set-pos! id [x y z])");
    j.janet_def(mod, "get-pos", j.janet_wrap_cfunction(&cfunGetPos), "(fbl.ent/get-pos id) -> [x y z]");
    j.janet_def(mod, "set-rot!", j.janet_wrap_cfunction(&cfunSetRot), "(fbl.ent/set-rot! id [x y z w])\n\nRotation quaternion.");
    j.janet_def(mod, "get-rot", j.janet_wrap_cfunction(&cfunGetRot), "(fbl.ent/get-rot id) -> [x y z w]");
    j.janet_def(mod, "set-scale!", j.janet_wrap_cfunction(&cfunSetScale), "(fbl.ent/set-scale! id [x y z])");
    j.janet_def(mod, "get-scale", j.janet_wrap_cfunction(&cfunGetScale), "(fbl.ent/get-scale id) -> [x y z]");
    j.janet_def(mod, "data", j.janet_wrap_cfunction(&cfunData), "(fbl.ent/data id)\n\nThe per-entity mutable table (FSM state, timers, counters). Engine-owned; seeded from the spawn props' script keys. Keep immutable values inside and swap whole values — no per-frame allocation. Unknown ids throw.");
    try fbl.merge(env, "ent");
}

pub fn clearRegistered(s: *State) void {
    if (registered == s) registered = null;
}

pub const OnDestroy = struct {
    ctx: *anyopaque,
    call: *const fn (*anyopaque, ecs.Entity) void,
};

pub const State = struct {
    allocator: std.mem.Allocator,
    store: ecs.Store,
    // Wired at boot (engine owns both): mesh handle bookkeeping.
    assets: *render_assets.State,
    // Optional teardown hook, set by phys_api: entity destruction also
    // frees the linked rigid body / character.
    on_destroy: ?OnDestroy = null,
    // entity id -> GC-rooted props/data table
    data: std.AutoHashMapUnmanaged(u32, j.Janet) = .empty,
    // entity id -> mesh handle (engine-managed prop, drawn by the host)
    meshes: std.AutoHashMapUnmanaged(u32, u32) = .empty,

    pub fn init(allocator: std.mem.Allocator, assets: *render_assets.State) State {
        return .{ .allocator = allocator, .store = ecs.Store.init(allocator), .assets = assets };
    }

    pub fn deinit(self: *State) void {
        for (self.store.entries.items) |entry| self.release(entry.id.id());
        self.data.deinit(self.allocator);
        self.meshes.deinit(self.allocator);
        self.store.deinit();
        self.* = undefined;
    }

    fn release(self: *State, id: u32) void {
        if (self.meshes.get(id)) |h| {
            self.assets.release(h);
            _ = self.meshes.remove(id);
        }
        if (self.data.get(id)) |d| {
            _ = j.janet_gcunroot(d);
            _ = self.data.remove(id);
        }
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
    return @enumFromInt(@as(u32, @intFromFloat(n)));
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
            j.janet_equals(key, j.janet_ckeywordv("scale")) != 0) continue;
        const value = j.janet_get(props, key);
        j.janet_put(bag, key, value);
    }
    return bag;
}

fn cfunNew(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 2);
    const st = state();
    const origin = originOf(argv[0]);
    const e = st.store.spawnNamed(origin) catch
        j.janet_panic("fbl.ent/new!: out of memory");

    const props = argv[1];
    const bag = copyBag(props);

    // Transform seeds from the engine-managed keys.
    const t = st.store.transform(e).?;
    if (hasKey(props, "pos")) t.pos = readVecN(j.janet_get(props, j.janet_ckeywordv("pos")), 3, "new!", "pos");
    if (hasKey(props, "rot")) t.rot = readVecN(j.janet_get(props, j.janet_ckeywordv("rot")), 4, "new!", "rot");
    if (hasKey(props, "scale")) t.scale = readVecN(j.janet_get(props, j.janet_ckeywordv("scale")), 3, "new!", "scale");

    if (hasKey(props, "mesh")) {
        const mesh = j.janet_get(props, j.janet_ckeywordv("mesh"));
        if (j.janet_checktype(mesh, j.JANET_NUMBER) == 0)
            j.janet_panic("fbl.ent/new!: :mesh must be a mesh handle (fbl.render/load-gltf)");
        const n = j.janet_unwrap_number(mesh);
        if (!(n >= 1 and @floor(n) == n and n <= std.math.maxInt(u32))) {
            j.janet_panic("fbl.ent/new!: unknown mesh handle");
        }
        const handle: u32 = @intFromFloat(n);
        if (!st.assets.exists(handle)) j.janet_panic("fbl.ent/new!: unknown mesh handle");
        st.assets.retain(handle);
        st.meshes.put(st.allocator, e.id(), handle) catch j.janet_panic("fbl.ent/new!: out of memory");
    }

    st.data.put(st.allocator, e.id(), bag) catch j.janet_panic("fbl.ent/new!: out of memory");
    return j.janet_wrap_integer(@intCast(e.id()));
}

fn cfunDestroy(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 1);
    const st = state();
    const e = idOf(argv[0], "destroy!");
    if (!st.store.alive(e)) j.janet_panic("fbl.ent/destroy!: unknown entity id");
    st.teardown(e);
    return j.janet_wrap_nil();
}

fn cfunAlive(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 1);
    const st = state();
    const e = idOf(argv[0], "alive?");
    return j.janet_wrap_boolean(@as(c_int, if (st.store.alive(e)) 1 else 0));
}

fn cfunRemoveByOrigin(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 1);
    const st = state();
    const origin = originOf(argv[0]);
    const o = st.store.intern(origin) catch j.janet_panic("fbl.ent/new!: out of memory");
    var removed: usize = 0;
    for (st.store.entries.items) |entry| {
        if (entry.origin == o) {
            removed += 1;
            st.teardown(entry.id);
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

fn cfunData(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 1);
    const st = state();
    const e = idOf(argv[0], "data");
    // Bodies and characters spawn without a bag; materialize one on
    // demand so scripts can hang gameplay state on phys entities.
    if (st.data.get(e.id())) |existing| return existing;
    if (!st.store.alive(e)) j.janet_panic("fbl.ent/data: unknown entity id");
    const bag = j.janet_wrap_table(j.janet_table(8));
    j.janet_gcroot(bag);
    st.data.put(st.allocator, e.id(), bag) catch
        j.janet_panic("fbl.ent/data: out of memory");
    return bag;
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
}

test "ent alive? guards stale list ids" {
    const engine = try @import("engine.zig").Engine.boot(.{});
    defer engine.shutdown();

    const id = try engine.eval("(fbl.ent/new! :c {})");
    try std.testing.expectEqual(@as(c_int, 1), j.janet_unwrap_integer(id));
    try std.testing.expect(try engine.evalBoolean("(fbl.ent/alive? 1)"));

    _ = try engine.eval("(fbl.ent/destroy! 1)");
    try std.testing.expect(!try engine.evalBoolean("(fbl.ent/alive? 1)"));
    // A live entity spawned after the dead one stays positive.
    _ = try engine.eval("(fbl.ent/new! :c {})");
    try std.testing.expect(try engine.evalBoolean(
        "(and (fbl.ent/alive? 2) (not (fbl.ent/alive? 1)))",
    ));
}
