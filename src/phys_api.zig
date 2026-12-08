const std = @import("std");
const fbl = @import("fbl.zig");
const j = @import("janet_h.zig");
const physics = @import("physics.zig");
const ent_api = @import("ent_api.zig");
const zphy = @import("zjolt");

// The fbl.phys/ cfuns (docs/protocol.md phys/): builder-style props
// tables over the Jolt seam. Body/character ids are ECS entity ids —
// spawnLinked/spawnCharacter attach a body (or character) to an entity,
// so ent teardown, origin bulk cleanup and body-remove! all free the
// simulation side through the entity destroy hook.
//
// Stepping: the engine calls stepFrame from runFrame once per frame —
// fixed 1/60 with a 5-step catch-up cap (excess delta dropped);
// characters run their movement pass per step before the world step,
// and body transforms sync into the entity store each frame. Scripts
// never step physics.

var registered: ?*State = null;

pub fn register(env: [*c]j.JanetTable, s: *State) fbl.Error!void {
    registered = s;
    s.ent.on_destroy = .{ .ctx = @ptrCast(s), .call = &onEntityDestroyed };
    const mod = try fbl.module(env, "phys");
    j.janet_def(mod, "body-add!", j.janet_wrap_cfunction(&cfunBodyAdd), "(fbl.phys/body-add! props)\n\nSpawn a rigid body from a props table -> the entity id. Props: :origin (required), :shape (one of {:kind :box :size [hx hy hz]}, {:kind :sphere :size [r]}, {:kind :capsule :size [half-height r]}, {:kind :cylinder :size [half-height r]}), :pos [x y z], :rot [x y z w], :motion (:dynamic default | :static | :kinematic), :mass, :friction, :restitution, :angular-damping. Invalid props throw. Destroying the entity removes the body (fbl.phys/body-remove! or fbl.ent/destroy!).");
    j.janet_def(mod, "body-remove!", j.janet_wrap_cfunction(&cfunBodyRemove), "(fbl.phys/body-remove! id)\n\nRemove a body (and its entity). The id came from fbl.phys/body-add!.");
    j.janet_def(mod, "body-pos", j.janet_wrap_cfunction(&cfunBodyPos), "(fbl.phys/body-pos id) -> [x y z]");
    j.janet_def(mod, "body-rot", j.janet_wrap_cfunction(&cfunBodyRot), "(fbl.phys/body-rot id) -> [x y z w]");
    j.janet_def(mod, "body-velocity", j.janet_wrap_cfunction(&cfunBodyVelocity), "(fbl.phys/body-velocity id) -> [x y z]\n\nCurrent linear velocity (read side); set-velocity!/apply-impulse! write.");
    j.janet_def(mod, "set-pos!", j.janet_wrap_cfunction(&cfunSetPos), "(fbl.phys/set-pos! id [x y z])\n\nTeleport a body (activates it).");
    j.janet_def(mod, "set-velocity!", j.janet_wrap_cfunction(&cfunSetVelocity), "(fbl.phys/set-velocity! id [x y z])");
    j.janet_def(mod, "apply-impulse!", j.janet_wrap_cfunction(&cfunApplyImpulse), "(fbl.phys/apply-impulse! id [x y z])\n\nAdd an impulse (N*s) to a body; activates it first.");
    j.janet_def(mod, "set-gravity!", j.janet_wrap_cfunction(&cfunSetGravity), "(fbl.phys/set-gravity! [x y z])\n\nWorld gravity defaults to [0 -9.81 0].");
    j.janet_def(mod, "raycast", j.janet_wrap_cfunction(&cfunRaycast), "(fbl.phys/raycast from to)\n\nFirst hit along from -> to -> {:body :pos :normal :dist} or nil. Runs against the current world state, safe between steps.");
    j.janet_def(mod, "overlap-sphere", j.janet_wrap_cfunction(&cfunOverlapSphere), "(fbl.phys/overlap-sphere pos radius)\n\nEntity ids of bodies and characters whose bounds intersect the sphere at pos (bounds-accurate: shape AABBs, never exact hulls; includes statics — filter against your own id sets). Runs between steps like raycast. Sensor/trigger zones are script polls at a position + radius; every other contact question stays collision semantics (bodies solve it).");
    j.janet_def(mod, "character-new!", j.janet_wrap_cfunction(&cfunCharacterNew), "(fbl.phys/character-new! props)\n\nSpawn a character controller (CharacterVirtual) -> entity id. Props: :origin (required), :pos [x y z] (capsule center), :half-height, :radius, :max-slope-deg, :mass, :max-strength. The engine steps characters; scripts only set velocities.");
    j.janet_def(mod, "character-set-velocity!", j.janet_wrap_cfunction(&cfunCharacterSetVelocity), "(fbl.phys/character-set-velocity! id [x y z])");
    j.janet_def(mod, "character-velocity", j.janet_wrap_cfunction(&cfunCharacterVelocity), "(fbl.phys/character-velocity id) -> [x y z]");
    j.janet_def(mod, "character-on-ground?", j.janet_wrap_cfunction(&cfunCharacterOnGround), "(fbl.phys/character-on-ground? id) -> bool");
    j.janet_def(mod, "character-remove!", j.janet_wrap_cfunction(&cfunCharacterRemove), "(fbl.phys/character-remove! id)\n\nRemove a character (and its entity).");
    try fbl.merge(env, "phys");
}

pub fn clearRegistered(s: *State) void {
    if (registered == s) registered = null;
    // Detach only our own hook (the engine may have moved on).
    if (s.ent.on_destroy) |hook| {
        if (hook.ctx == @as(*anyopaque, @ptrCast(s))) s.ent.on_destroy = null;
    }
}

pub const State = struct {
    allocator: std.mem.Allocator,
    ent: *ent_api.State,
    world: *physics.World,
    fixed_dt: f64 = 1.0 / 60.0,
    max_catchup: usize = 5,
    accumulator: f64 = 0,

    pub const InitError = error{ OutOfMemory, PhysicsInitFailed };

    pub fn init(allocator: std.mem.Allocator, ent: *ent_api.State) InitError!State {
        physics.init(allocator) catch return error.PhysicsInitFailed;
        errdefer physics.deinit();
        const world = physics.World.create(allocator, 4096) catch |e| {
            return switch (e) {
                error.OutOfMemory => error.OutOfMemory,
            };
        };
        world.setGravity(.{ 0, -9.81, 0 });
        return .{ .allocator = allocator, .ent = ent, .world = world };
    }

    pub fn deinit(self: *State) void {
        self.world.destroy();
        physics.deinit();
    }

    // The engine's per-frame physics step: fixed timestep, catch-up
    // capped, transform sync every frame so scripts read fresh poses.
    pub fn stepFrame(self: *State, dt_raw: f64) void {
        self.accumulator += dt_raw;
        var steps: usize = 0;
        const dt: f32 = @floatCast(self.fixed_dt);
        while (self.accumulator >= self.fixed_dt) : (steps += 1) {
            if (steps >= self.max_catchup) {
                self.accumulator = 0; // excess delta is dropped, never one large step
                break;
            }
            for (self.world.characters.items) |character| character.update(dt);
            // Jolt's update only fails on invalid step settings; a
            // failure here keeps the loop alive (scripts never crash
            // the engine) at the cost of one unstepped tick.
            self.world.step(dt) catch {
                self.accumulator = 0;
                return;
            };
            self.accumulator -= self.fixed_dt;
        }
        self.world.sync(&self.ent.store);
        self.world.syncCharacters(&self.ent.store);
    }
};

fn state() *State {
    return registered orelse j.janet_panic("physics state not initialized");
}

var msg_buf: [256]u8 = undefined;

// Scratch for overlap-sphere (single caller per frame; cleared per call).
var overlaps: std.ArrayListUnmanaged(physics.Entity) = .empty;

fn numberAt(v: j.Janet, i: i32, comptime fname: []const u8, what: []const u8) f32 {
    const item = j.janet_get(v, j.janet_wrap_integer(i));
    if (j.janet_checktype(item, j.JANET_NUMBER) == 0)
        fbl.panicFmt(&msg_buf, "fbl.phys/{s}: {s} entries must be numbers", .{ fname, what });
    return @floatCast(j.janet_unwrap_number(item));
}

fn readVecN(v: j.Janet, comptime n: usize, comptime fname: []const u8, comptime what: []const u8) [n]f32 {
    if (j.janet_checktype(v, j.JANET_TUPLE) == 0 and j.janet_checktype(v, j.JANET_ARRAY) == 0)
        fbl.panicFmt(&msg_buf, "fbl.phys/{s}: {s} must be a number tuple", .{ fname, what });
    const len = j.janet_length(v);
    if (len != @as(i32, n))
        fbl.panicFmt(&msg_buf, "fbl.phys/{s}: {s} must have {d} numbers", .{ fname, what, n });
    var out: [n]f32 = undefined;
    inline for (0..n) |i| out[i] = numberAt(v, @intCast(i), fname, what);
    return out;
}

// Optional props vector (:pos / :rot may be omitted).
fn readVecOpt(props: j.Janet, comptime name: [:0]const u8, comptime n: usize, comptime fname: []const u8, default: [n]f32) [n]f32 {
    if (!hasKey(props, name)) return default;
    return readVecN(j.janet_get(props, j.janet_ckeywordv(name)), n, fname, ":" ++ name);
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

// Number id -> ECS entity (bodies and characters share the id space).
fn idOf(v: j.Janet, comptime fname: []const u8) physics.Entity {
    if (j.janet_checktype(v, j.JANET_NUMBER) == 0)
        j.janet_panicf("fbl.phys/%s expects an entity id", fname.ptr);
    const n = j.janet_unwrap_number(v);
    if (!(n >= 1 and @floor(n) == n and n <= std.math.maxInt(u32)))
        j.janet_panicf("fbl.phys/%s: unknown id", fname.ptr);
    return @enumFromInt(@as(u32, @intFromFloat(n)));
}

fn hasKey(v: j.Janet, name: [*:0]const u8) bool {
    const got = j.janet_get(v, j.janet_ckeywordv(name));
    return j.janet_checktype(got, j.JANET_NIL) == 0;
}

fn numOpt(v: j.Janet, name: [*:0]const u8, default: f32) f32 {
    if (!hasKey(v, name)) return default;
    const n = j.janet_get(v, j.janet_ckeywordv(name));
    if (j.janet_checktype(n, j.JANET_NUMBER) == 0)
        fbl.panicFmt(&msg_buf, "fbl.phys: :{s} must be a number", .{name});
    return @floatCast(j.janet_unwrap_number(n));
}

fn shapeOf(v: j.Janet, comptime fname: []const u8) physics.Shape {
    const is_dict = j.janet_checktype(v, j.JANET_TABLE) != 0 or
        j.janet_checktype(v, j.JANET_STRUCT) != 0;
    if (!is_dict)
        fbl.panicFmt(&msg_buf, "fbl.phys/{s}: :shape must be a map {{:kind ... :size [...]}}", .{fname});
    const name = fbl.valueName(j.janet_get(v, j.janet_ckeywordv("kind"))) orelse
        j.janet_panic("fbl.phys: :shape :kind must be a keyword");
    if (std.mem.eql(u8, name, "mesh")) {
        fbl.panicFmt(&msg_buf, "fbl.phys/{s}: mesh shapes are not supported yet; use a :box level collider for now", .{fname});
    }
    const size = j.janet_get(v, j.janet_ckeywordv("size"));
    if (std.mem.eql(u8, name, "box")) {
        return .{ .box = readVecN(size, 3, fname, ":size") };
    }
    if (std.mem.eql(u8, name, "sphere")) {
        return .{ .sphere = readVecN(size, 1, fname, ":size")[0] };
    }
    if (std.mem.eql(u8, name, "capsule")) {
        const hr = readVecN(size, 2, fname, ":size");
        return .{ .capsule = .{ .half_height = hr[0], .radius = hr[1] } };
    }
    if (std.mem.eql(u8, name, "cylinder")) {
        const hr = readVecN(size, 2, fname, ":size");
        return .{ .cylinder = .{ .half_height = hr[0], .radius = hr[1] } };
    }
    fbl.panicFmt(&msg_buf, "fbl.phys/{s}: unknown :shape :kind :{s}", .{ fname, name });
}

fn originOfRequired(props: j.Janet, comptime fname: []const u8) []const u8 {
    if (!hasKey(props, "origin"))
        fbl.panicFmt(&msg_buf, "fbl.phys/{s}: :origin is required", .{fname});
    const o = j.janet_get(props, j.janet_ckeywordv("origin"));
    return fbl.valueName(o) orelse
        j.janet_panic("fbl.phys: :origin must be a keyword, symbol or string");
}

fn motionOf(v: j.Janet) physics.Motion {
    const name = fbl.valueName(v) orelse
        j.janet_panic("fbl.phys: :motion must be a keyword");
    if (std.mem.eql(u8, name, "dynamic")) return .dynamic;
    if (std.mem.eql(u8, name, "static")) return .static;
    if (std.mem.eql(u8, name, "kinematic")) return .kinematic;
    fbl.panicFmt(&msg_buf, "fbl.phys: unknown :motion :{s}", .{name});
}

// Entity destroy hook: entity teardown frees the linked body and/or
// character. fbl.ent/remove-by-origin! and destroy! both reach this.
fn onEntityDestroyed(ctx: *anyopaque, e: physics.Entity) void {
    const st: *State = @ptrCast(@alignCast(ctx));
    if (st.world.bodyOfEntity(e)) |body| st.world.removeBody(body);
    if (st.world.characterOfEntity(e)) |character| st.world.removeCharacter(character);
}

fn cfunBodyAdd(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 1);
    const st = state();
    const props = argv[0];
    if (j.janet_checktype(props, j.JANET_TABLE) == 0 and j.janet_checktype(props, j.JANET_STRUCT) == 0)
        j.janet_panic("fbl.phys/body-add!: props must be a table or struct");

    const desc = physics.BodyDesc{
        .shape = shapeOf(j.janet_get(props, j.janet_ckeywordv("shape")), "body-add!"),
        .pos = readVecOpt(props, "pos", 3, "body-add!", @splat(0)),
        .rot = readVecOpt(props, "rot", 4, "body-add!", .{ 0, 0, 0, 1 }),
        .mass = numOpt(props, "mass", 0),
        .friction = numOpt(props, "friction", 0.5),
        .restitution = numOpt(props, "restitution", 0.2),
        .angular_damping = numOpt(props, "angular-damping", 0.05),
        .motion = if (hasKey(props, "motion")) motionOf(j.janet_get(props, j.janet_ckeywordv("motion"))) else .dynamic,
    };
    const origin = st.ent.store.intern(originOfRequired(props, "body-add!")) catch
        j.janet_panic("fbl.phys/body-add!: out of memory");
    const link = st.world.spawnLinked(&st.ent.store, origin, desc) catch
        j.janet_panic("fbl.phys/body-add!: body creation failed");
    return j.janet_wrap_integer(@intCast(link.entity.id()));
}

fn bodyFor(e: physics.Entity, comptime fname: []const u8) zphy.BodyId {
    return state().world.bodyOfEntity(e) orelse
        fbl.panicFmt(&msg_buf, "fbl.phys/{s}: id has no body (unknown or already removed)", .{fname});
}

fn cfunBodyRemove(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 1);
    const st = state();
    const e = idOf(argv[0], "body-remove!");
    if (!st.ent.store.alive(e) or st.world.bodyOfEntity(e) == null)
        j.janet_panic("fbl.phys/body-remove!: unknown body id");
    st.ent.destroyEntity(e);
    return j.janet_wrap_nil();
}

fn cfunBodyPos(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 1);
    const e = idOf(argv[0], "body-pos");
    return tuple3(state().world.posOf(bodyFor(e, "body-pos")));
}

fn cfunBodyRot(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 1);
    const e = idOf(argv[0], "body-rot");
    return tuple4(state().world.rotOf(bodyFor(e, "body-rot")));
}
fn cfunBodyVelocity(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 1);
    const e = idOf(argv[0], "body-velocity");
    return tuple3(state().world.linearVelocityOf(bodyFor(e, "body-velocity")));
}

fn cfunSetPos(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 2);
    const e = idOf(argv[0], "set-pos!");
    state().world.setBodyPos(bodyFor(e, "set-pos!"), readVecN(argv[1], 3, "set-pos!", "pos"));
    return j.janet_wrap_nil();
}

fn cfunSetVelocity(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 2);
    const e = idOf(argv[0], "set-velocity!");
    state().world.setLinearVelocity(bodyFor(e, "set-velocity!"), readVecN(argv[1], 3, "set-velocity!", "velocity"));
    return j.janet_wrap_nil();
}

fn cfunApplyImpulse(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 2);
    const e = idOf(argv[0], "apply-impulse!");
    state().world.applyImpulse(bodyFor(e, "apply-impulse!"), readVecN(argv[1], 3, "apply-impulse!", "impulse"));
    return j.janet_wrap_nil();
}

fn cfunSetGravity(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 1);
    state().world.setGravity(readVecN(argv[0], 3, "set-gravity!", "gravity"));
    return j.janet_wrap_nil();
}

fn cfunRaycast(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 2);
    const st = state();
    const from = readVecN(argv[0], 3, "raycast", "from");
    const to = readVecN(argv[1], 3, "raycast", "to");
    const hit = st.world.raycast(from, to) orelse return j.janet_wrap_nil();
    const table = j.janet_wrap_table(j.janet_table(4));
    j.janet_gcroot(table);
    defer _ = j.janet_gcunroot(table);
    if (st.world.entityOfBody(hit.body)) |e| {
        j.janet_put(table, j.janet_ckeywordv("body"), j.janet_wrap_integer(@intCast(e.id())));
    } else {
        j.janet_put(table, j.janet_ckeywordv("body"), j.janet_wrap_nil());
    }
    j.janet_put(table, j.janet_ckeywordv("pos"), tuple3(hit.pos));
    j.janet_put(table, j.janet_ckeywordv("normal"), tuple3(hit.normal));
    const dx = to[0] - from[0];
    const dy = to[1] - from[1];
    const dz = to[2] - from[2];
    const dist = hit.fraction * @sqrt(dx * dx + dy * dy + dz * dz);
    j.janet_put(table, j.janet_ckeywordv("dist"), j.janet_wrap_number(dist));
    return table;
}

fn cfunOverlapSphere(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 2);
    const st = state();
    const pos = readVecN(argv[0], 3, "overlap-sphere", "pos");
    if (j.janet_checktype(argv[1], j.JANET_NUMBER) == 0)
        j.janet_panic("fbl.phys/overlap-sphere: radius must be a number");
    const radius: f32 = @floatCast(j.janet_unwrap_number(argv[1]));
    if (!(radius > 0)) j.janet_panic("fbl.phys/overlap-sphere: radius must be positive");
    overlaps.clearRetainingCapacity();
    st.world.overlapSphere(pos, radius, &overlaps, st.allocator) catch
        j.janet_panic("fbl.phys/overlap-sphere: out of memory");
    const arr = j.janet_array(@intCast(overlaps.items.len));
    for (overlaps.items) |e|
        j.janet_array_push(arr, j.janet_wrap_integer(@intCast(e.id())));
    return j.janet_wrap_array(arr);
}

fn cfunCharacterNew(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 1);
    const st = state();
    const props = argv[0];
    if (j.janet_checktype(props, j.JANET_TABLE) == 0 and j.janet_checktype(props, j.JANET_STRUCT) == 0)
        j.janet_panic("fbl.phys/character-new!: props must be a table or struct");
    if (!hasKey(props, "half-height")) j.janet_panic("fbl.phys/character-new!: :half-height is required");
    if (!hasKey(props, "radius")) j.janet_panic("fbl.phys/character-new!: :radius is required");
    const desc = physics.CharacterDesc{
        .half_height = numOpt(props, "half-height", 0),
        .radius = numOpt(props, "radius", 0),
        .pos = readVecOpt(props, "pos", 3, "character-new!", @splat(0)),
        .max_slope_deg = numOpt(props, "max-slope-deg", 50),
        .mass = numOpt(props, "mass", 70),
        .max_strength = numOpt(props, "max-strength", 100),
    };
    const origin = st.ent.store.intern(originOfRequired(props, "character-new!")) catch
        j.janet_panic("fbl.phys/character-new!: out of memory");
    const character = st.world.spawnCharacter(&st.ent.store, origin, desc) catch
        j.janet_panic("fbl.phys/character-new!: character creation failed");
    return j.janet_wrap_integer(@intCast(character.entity.id()));
}

fn characterFor(e: physics.Entity, comptime fname: []const u8) *physics.Character {
    return state().world.characterOfEntity(e) orelse
        fbl.panicFmt(&msg_buf, "fbl.phys/{s}: id is not a character (unknown or already removed)", .{fname});
}

fn cfunCharacterSetVelocity(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 2);
    const e = idOf(argv[0], "character-set-velocity!");
    characterFor(e, "character-set-velocity!").setVelocity(readVecN(argv[1], 3, "character-set-velocity!", "velocity"));
    return j.janet_wrap_nil();
}

fn cfunCharacterVelocity(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 1);
    const e = idOf(argv[0], "character-velocity");
    return tuple3(characterFor(e, "character-velocity").velocity());
}

fn cfunCharacterOnGround(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 1);
    const e = idOf(argv[0], "character-on-ground?");
    return j.janet_wrap_boolean(@as(c_int, if (characterFor(e, "character-on-ground?").isOnGround()) 1 else 0));
}

fn cfunCharacterRemove(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 1);
    const st = state();
    const e = idOf(argv[0], "character-remove!");
    if (!st.ent.store.alive(e) or st.world.characterOfEntity(e) == null)
        j.janet_panic("fbl.phys/character-remove!: unknown character id");
    st.ent.destroyEntity(e);
    return j.janet_wrap_nil();
}

// --- tests ---

const testing = std.testing;
const c = j;
const test_engine = @import("engine.zig");

test "phys cfuns: bodies spawn, step, sync and teardown" {
    const engine = try test_engine.Engine.boot(.{});
    defer engine.shutdown();
    const world = engine.phys.?.world;

    const floor = try engine.eval(
        "(fbl.phys/body-add! {:origin :level :shape {:kind :box :size [15 0.5 15]} :pos [0 -0.5 0] :motion :static :restitution 0})",
    );
    const box = try engine.eval(
        "(fbl.phys/body-add! {:origin :props :shape {:kind :box :size [0.5 0.5 0.5]} :pos [2 3 0] :restitution 0 :mass 4})",
    );
    try testing.expectEqual(@as(f64, 1), c.janet_unwrap_number(floor));
    try testing.expectEqual(@as(f64, 2), c.janet_unwrap_number(box));

    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.phys/set-velocity! 42 [0 0 0])"));
    // Shape props are maps; the old tuple variants throw.
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.phys/body-add! {:origin :level :shape [:box 1 1 1]})"));
    _ = try engine.eval("(fbl.phys/set-velocity! 2 [0 -5 0])");
    var i: usize = 0;
    while (i < 60) : (i += 1) try engine.runFrame(1.0 / 60.0);

    const pos = try engine.eval("(fbl.phys/body-pos 2)");
    const t = c.janet_unwrap_tuple(pos);
    try testing.expectApproxEqAbs(@as(f64, 2), c.janet_unwrap_number(t[0]), 0.2);
    try testing.expect(c.janet_unwrap_number(t[1]) < 0.6);
    // The entity store carries the synced pose too.
    const ent_pos = try engine.eval("(fbl.ent/get-pos 2)");
    const et = c.janet_unwrap_tuple(ent_pos);
    try testing.expectApproxEqAbs(@as(f64, 2), c.janet_unwrap_number(et[0]), 0.2);

    // Raycast down through the resting box.
    const hit = try engine.eval("(fbl.phys/raycast [2 10 0] [2 -10 0])");
    const body = c.janet_get(hit, c.janet_ckeywordv("body"));
    try testing.expectEqual(@as(f64, 2), c.janet_unwrap_number(body));
    const miss = try engine.eval("(fbl.phys/raycast [2 5 0] [2 20 0])");
    try testing.expect(c.janet_checktype(miss, c.JANET_NIL) != 0);

    // Gravity override reaches Jolt.
    _ = try engine.eval("(fbl.phys/set-gravity! [0 -3 0])");

    // Impulse shoves the mass-4 crate: 4 N*s -> 1 m/s along +x.
    _ = try engine.eval("(fbl.phys/apply-impulse! 2 [4 0 0])");
    {
        const e2: @import("physics.zig").Entity = @enumFromInt(2);
        const v = world.linearVelocityOf(world.bodyOfEntity(e2).?);
        try testing.expectApproxEqAbs(@as(f32, 1), v[0], 0.2);
    }
    _ = try engine.eval("(fbl.phys/body-remove! 2)");
    try testing.expectEqual(@as(usize, 1), world.linkCount());
    try testing.expectError(error.EvalFailed, engine.eval("(fbl.ent/get-pos 2)"));

    // fbl.ent teardown also removes the body (the destroy hook).
    _ = try engine.eval("(fbl.phys/body-add! {:origin :props :shape {:kind :sphere :size [0.3]}})");
    _ = try engine.eval("(fbl.ent/destroy! 3)");
    try testing.expectEqual(@as(usize, 1), world.linkCount());
}

test "phys stepping: fixed timestep is display-rate independent" {
    const engine = try test_engine.Engine.boot(.{});
    defer engine.shutdown();
    const ph = engine.phys.?;

    // 120 fps display: dt 1/120 accumulates; exactly every OTHER frame
    // steps the 1/60 simulation.
    try engine.runFrame(1.0 / 120.0);
    try testing.expect(ph.accumulator > 0 and ph.accumulator < ph.fixed_dt);
    try engine.runFrame(1.0 / 120.0);
    try testing.expect(ph.accumulator < 0.0001);

    // A slow frame (dt 1/20) steps 3 times (catch-up capped at 5).
    try engine.runFrame(1.0 / 20.0);
    try testing.expect(ph.accumulator < 0.0001);
}

test "phys cfuns: character controller through the engine loop" {
    const engine = try test_engine.Engine.boot(.{});
    defer engine.shutdown();

    _ = try engine.eval(
        "(fbl.phys/body-add! {:origin :level :shape {:kind :box :size [15 0.5 15]} :pos [0 -0.5 0] :motion :static :restitution 0})",
    );
    const player = try engine.eval(
        "(fbl.phys/character-new! {:origin :player :pos [0 0.8 0] :half-height 0.5 :radius 0.3 :max-slope-deg 50 :mass 20})",
    );
    try testing.expectEqual(@as(f64, 2), c.janet_unwrap_number(player));

    try testing.expectError(error.EvalFailed, engine.eval("(fbl.phys/character-velocity 99)"));
    _ = try engine.eval("(fbl.phys/character-set-velocity! 2 [3 0 0])");
    var i: usize = 0;
    while (i < 90) : (i += 1) try engine.runFrame(1.0 / 60.0);
    // Walked along +x and stayed grounded (engine steps the character).
    try testing.expect(try engine.evalBoolean("(fbl.phys/character-on-ground? 2)"));
    const ent_pos = try engine.eval("(fbl.ent/get-pos 2)");
    const et = c.janet_unwrap_tuple(ent_pos);
    try testing.expectApproxEqAbs(@as(f64, 0.8), c.janet_unwrap_number(et[1]), 0.15);

    // character remove frees the entity too.
    _ = try engine.eval("(fbl.phys/character-remove! 2)");
    try testing.expectError(error.EvalFailed, engine.eval("(fbl.ent/get-pos 2)"));
}

test "phys overlap-sphere: ids, filtering and validation" {
    const engine = try test_engine.Engine.boot(.{});
    defer engine.shutdown();

    _ = try engine.eval(
        "(fbl.phys/body-add! {:origin :level :shape {:kind :box :size [15 0.5 15]} :pos [0 -0.5 0] :motion :static :restitution 0})",
    );
    _ = try engine.eval(
        "(fbl.phys/body-add! {:origin :props :shape {:kind :box :size [0.5 0.5 0.5]} :pos [3 0.5 0] :mass 4})",
    );
    _ = try engine.eval(
        "(fbl.phys/character-new! {:origin :player :pos [-3 0.8 0] :half-height 0.5 :radius 0.3 :mass 20})",
    );

    // Wide query: both bodies and the character, ids only.
    const hits = try engine.eval("(fbl.phys/overlap-sphere [0 1 0] 5)");
    try testing.expectEqual(@as(i32, 3), c.janet_length(hits));

    // The crate only: id 2 (player id 3).
    const crate_only = try engine.eval("(fbl.phys/overlap-sphere [3 0.5 0] 0.2)");
    try testing.expectEqual(@as(i32, 1), c.janet_length(crate_only));
    try testing.expectEqual(@as(f64, 2), c.janet_unwrap_number(c.janet_get(crate_only, c.janet_wrap_integer(0))));

    // Nothing up high.
    const high = try engine.eval("(fbl.phys/overlap-sphere [0 6 0] 1.5)");
    try testing.expectEqual(@as(i32, 0), c.janet_length(high));

    try testing.expectError(error.EvalFailed, engine.eval("(fbl.phys/overlap-sphere [0 0 0] 0)"));
    try testing.expectError(error.EvalFailed, engine.eval("(fbl.phys/overlap-sphere [0 0] 5)"));
}
