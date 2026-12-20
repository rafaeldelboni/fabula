const std = @import("std");
const fbl = @import("fbl.zig");
const j = @import("janet_h.zig");
const physics = @import("physics.zig");
const ent_api = @import("ent_api.zig");
const assets = @import("render_assets.zig");
const assets_api = @import("render_assets_api.zig");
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
    j.janet_def(mod, "body-add!", j.janet_wrap_cfunction(&cfunBodyAdd), "(fbl.phys/body-add! props)\n\nSpawn a rigid body and return its entity id. Requires :origin and :shape. Shapes: {:kind :box :size [hx hy hz]}, {:kind :sphere :size [r]}, {:kind :capsule :size [half-height r]}, {:kind :tapered-capsule :size [half-height top-radius bottom-radius]}, {:kind :cylinder :size [half-height r]}, {:kind :hull :points [[x y z] ...]}, or {:kind :mesh :mesh source} (static only). Other props: :pos, :rot, :motion (:dynamic default | :static | :kinematic), :mass, :friction, :restitution, :angular-damping, :sensor (default false), :layer (0..7, default 0) and :mask (8-bit mask or list of layers, default all). Destroying the entity removes its body.");
    j.janet_def(mod, "body-remove!", j.janet_wrap_cfunction(&cfunBodyRemove), "(fbl.phys/body-remove! id)\n\nRemove a body (and its entity). The id came from fbl.phys/body-add!.");
    j.janet_def(mod, "body-pos", j.janet_wrap_cfunction(&cfunBodyPos), "(fbl.phys/body-pos id) -> [x y z]");
    j.janet_def(mod, "body-rot", j.janet_wrap_cfunction(&cfunBodyRot), "(fbl.phys/body-rot id) -> [x y z w]");
    j.janet_def(mod, "set-pos!", j.janet_wrap_cfunction(&cfunSetPos), "(fbl.phys/set-pos! id [x y z])\n\nTeleport a body (activates it).");
    j.janet_def(mod, "set-rot!", j.janet_wrap_cfunction(&cfunSetRot), "(fbl.phys/set-rot! id [x y z w])\n\nSet a body rotation quaternion (normalized; activates the body).");
    j.janet_def(mod, "set-velocity!", j.janet_wrap_cfunction(&cfunSetVelocity), "(fbl.phys/set-velocity! id [x y z])");
    j.janet_def(mod, "set-layer!", j.janet_wrap_cfunction(&cfunSetLayer), "(fbl.phys/set-layer! id layer mask?)\n\nChange a body collision layer (0..7) and optional mask. Omit mask to keep the current mask.");
    j.janet_def(mod, "apply-impulse!", j.janet_wrap_cfunction(&cfunApplyImpulse), "(fbl.phys/apply-impulse! id [x y z])\n\nAdd an impulse (N*s) to a body; activates it first.");
    j.janet_def(mod, "set-gravity!", j.janet_wrap_cfunction(&cfunSetGravity), "(fbl.phys/set-gravity! [x y z])\n\nWorld gravity defaults to [0 -9.81 0].");
    j.janet_def(mod, "raycast", j.janet_wrap_cfunction(&cfunRaycast), "(fbl.phys/raycast from to opts?)\n\nFirst hit along from -> to -> {:body :pos :normal :dist} or nil. Optional opts map: :mask (8-bit layer mask or list of layers), :ignore (entity id to skip) and :sensors (default true; false skips sensor bodies). Runs against the current world state, safe between steps.");
    j.janet_def(mod, "shape-cast", j.janet_wrap_cfunction(&cfunShapeCast), "(fbl.phys/shape-cast props)\n\nSweep a convex shape from :from to :to without rotation change -> {:body :pos :normal :dist :fraction} or nil. Props: :shape (same forms as body-add!, except :mesh), :from, :to, optional :rot, :mask, :ignore and :sensors. The returned :pos is the contact point on the hit body and :normal points out of it.");
    j.janet_def(mod, "contact-events", j.janet_wrap_cfunction(&cfunContactEvents), "(fbl.phys/contact-events)\n\nDrain contact events since the last call -> array of {:type (:added | :removed) :a entity :b entity :sensor bool :pos [x y z] :normal [x y z]}. Sensor contacts report :sensor true. Removed events carry the last contact pose when known.");
    j.janet_def(mod, "joint-add!", j.janet_wrap_cfunction(&cfunJointAdd), "(fbl.phys/joint-add! props) -> joint id\n\nAdd a joint between body :a and optional body :b (missing or nil attaches to the world). :kind is :fixed, :point, :hinge, :slider, :distance or :cone. Common props: :space (:world default | :local), :point [x y z] (or :point-a / :point-b), :auto-detect bool. Hinge/slider/cone use :axis; hinge/slider use :normal and :limits [min max] (radians for hinge, meters for slider); :friction sets max friction torque/force. Distance uses :min / :max distances; cone uses :half-angle radians.");
    j.janet_def(mod, "joint-remove!", j.janet_wrap_cfunction(&cfunJointRemove), "(fbl.phys/joint-remove! id) -> bool\n\nRemove a joint. Returns true when it existed. Removing either body also removes its joints.");
    j.janet_def(mod, "character-new!", j.janet_wrap_cfunction(&cfunCharacterNew), "(fbl.phys/character-new! props)\n\nSpawn a character controller (CharacterVirtual) -> entity id. Props: :origin (required), :pos [x y z] (capsule center), :half-height, :radius, :max-slope-deg, :mass, :max-strength, :layer (0..7) and :mask (8-bit mask or layer list). The engine steps characters; scripts only set velocities.");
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
        var dropped_time = false;
        const dt: f32 = @floatCast(self.fixed_dt);
        while (self.accumulator >= self.fixed_dt) : (steps += 1) {
            if (steps >= self.max_catchup) {
                self.accumulator = 0; // excess delta is dropped, never one large step
                dropped_time = true;
                break;
            }
            for (self.world.characters.items) |character| character.update(dt);
            self.world.step(dt) catch |err| {
                var buf: [128]u8 = undefined;
                const msg = std.mem.printSentinel(&buf, "fabula: physics step: {s}\n", .{@errorName(err)}, 0) catch
                    "fabula: physics step failed\n";
                fbl.logLine(msg);
                self.accumulator = 0;
                dropped_time = true;
                break;
            };
            self.accumulator -= self.fixed_dt;
        }
        const alpha: f32 = @floatCast(self.accumulator / self.fixed_dt);
        self.world.syncInterpolated(&self.ent.store, alpha, dropped_time);
        if (dropped_time) {
            for (self.world.characters.items) |character| character.previous_pos = character.pos();
        }
        self.world.syncCharacters(&self.ent.store, alpha);
    }
};

fn state() *State {
    return registered orelse j.janet_panic("physics state not initialized");
}

var msg_buf: [256]u8 = undefined;

fn numberAt(v: j.Janet, i: i32, comptime fname: []const u8, what: []const u8) f32 {
    const item = j.janet_get(v, j.janet_wrap_integer(i));
    return fbl.finiteFloat(item) orelse
        fbl.panicFmt(&msg_buf, "fbl.phys/{s}: {s} entries must be finite numbers", .{ fname, what });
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
    return @fromBackingInt(@intCast(@as(u32, @intFromFloat(n))));
}

fn hasKey(v: j.Janet, name: [*:0]const u8) bool {
    const got = j.janet_get(v, j.janet_ckeywordv(name));
    return j.janet_checktype(got, j.JANET_NIL) == 0;
}

fn numOpt(v: j.Janet, name: [*:0]const u8, default: f32) f32 {
    if (!hasKey(v, name)) return default;
    const n = j.janet_get(v, j.janet_ckeywordv(name));
    return fbl.finiteFloat(n) orelse
        fbl.panicFmt(&msg_buf, "fbl.phys: :{s} must be a finite number", .{name});
}
fn boolOpt(v: j.Janet, name: [*:0]const u8, default: bool) bool {
    if (!hasKey(v, name)) return default;
    const item = j.janet_get(v, j.janet_ckeywordv(name));
    if (j.janet_checktype(item, j.JANET_BOOLEAN) == 0)
        fbl.panicFmt(&msg_buf, "fbl.phys: :{s} must be a boolean", .{name});
    return j.janet_truthy(item) != 0;
}

fn layerValue(v: j.Janet, comptime fname: []const u8) u8 {
    const n = fbl.finiteFloat(v) orelse
        fbl.panicFmt(&msg_buf, "fbl.phys/{s}: :layer must be an integer from 0 to 7", .{fname});
    if (!(n >= 0 and @floor(n) == n and n < physics.collision_layer_count))
        fbl.panicFmt(&msg_buf, "fbl.phys/{s}: :layer must be an integer from 0 to 7", .{fname});
    return @intFromFloat(n);
}

fn maskValue(v: j.Janet, comptime fname: []const u8) u8 {
    if (j.janet_checktype(v, j.JANET_NUMBER) != 0) {
        const n = fbl.finiteFloat(v) orelse
            fbl.panicFmt(&msg_buf, "fbl.phys/{s}: :mask must be an 8-bit mask or a list of layers", .{fname});
        if (!(n >= 0 and @floor(n) == n and n <= 255))
            fbl.panicFmt(&msg_buf, "fbl.phys/{s}: :mask must be an 8-bit mask or a list of layers", .{fname});
        return @intFromFloat(n);
    }
    if (j.janet_checktype(v, j.JANET_TUPLE) != 0 or j.janet_checktype(v, j.JANET_ARRAY) != 0) {
        var mask: u8 = 0;
        const len = j.janet_length(v);
        var i: i32 = 0;
        while (i < len) : (i += 1) {
            const layer = layerValue(j.janet_get(v, j.janet_wrap_integer(i)), fname);
            mask |= @as(u8, 1) << @as(u3, @intCast(layer));
        }
        return mask;
    }
    fbl.panicFmt(&msg_buf, "fbl.phys/{s}: :mask must be an 8-bit mask or a list of layers", .{fname});
}

fn layerOpt(props: j.Janet, comptime fname: []const u8) u8 {
    if (!hasKey(props, "layer")) return 0;
    return layerValue(j.janet_get(props, j.janet_ckeywordv("layer")), fname);
}

fn maskOpt(props: j.Janet, comptime fname: []const u8) u8 {
    if (!hasKey(props, "mask")) return physics.collision_layer_mask_all;
    return maskValue(j.janet_get(props, j.janet_ckeywordv("mask")), fname);
}

fn queryOptsOf(props: j.Janet, comptime fname: []const u8) physics.QueryOpts {
    var opts = physics.QueryOpts{};
    if (hasKey(props, "mask")) opts.layer_mask = maskValue(j.janet_get(props, j.janet_ckeywordv("mask")), fname);
    opts.skip_sensors = !boolOpt(props, "sensors", true);
    if (hasKey(props, "ignore")) {
        const ignore = j.janet_get(props, j.janet_ckeywordv("ignore"));
        if (j.janet_checktype(ignore, j.JANET_NIL) == 0) {
            opts.ignore = bodyFor(idOf(ignore, fname), fname);
        }
    }
    return opts;
}

fn vecOpt(props: j.Janet, comptime name: [:0]const u8, comptime fname: []const u8, default: [3]f32) [3]f32 {
    if (!hasKey(props, name)) return default;
    return readVecN(j.janet_get(props, j.janet_ckeywordv(name)), 3, fname, ":" ++ name);
}

const ParsedShape = struct {
    shape: physics.Shape,
    hull_points: ?[]f32 = null,

    fn deinit(self: *ParsedShape) void {
        if (self.hull_points) |points| fbl.allocator.free(points);
        self.hull_points = null;
    }
};

fn readHullPoints(v: j.Janet, comptime fname: []const u8) []f32 {
    if (j.janet_checktype(v, j.JANET_TUPLE) == 0 and j.janet_checktype(v, j.JANET_ARRAY) == 0)
        fbl.panicFmt(&msg_buf, "fbl.phys/{s}: :hull :points must be a sequence of [x y z] points", .{fname});
    const count = j.janet_length(v);
    if (count < 4 or count > 256)
        fbl.panicFmt(&msg_buf, "fbl.phys/{s}: :hull needs between 4 and 256 points", .{fname});
    const points = fbl.allocator.alloc(f32, @intCast(count * 3)) catch
        j.janet_panic("fbl.phys: out of memory");
    var ok = true;
    var i: i32 = 0;
    while (i < count) : (i += 1) {
        const point = j.janet_get(v, j.janet_wrap_integer(i));
        if ((j.janet_checktype(point, j.JANET_TUPLE) == 0 and j.janet_checktype(point, j.JANET_ARRAY) == 0) or
            j.janet_length(point) != 3)
        {
            ok = false;
            break;
        }
        inline for (0..3) |axis| {
            const value = fbl.finiteFloat(j.janet_get(point, j.janet_wrap_integer(@intCast(axis))));
            if (value == null) {
                ok = false;
            } else {
                points[@as(usize, @intCast(i)) * 3 + axis] = value.?;
            }
        }
        if (!ok) break;
    }
    if (!ok) {
        fbl.allocator.free(points);
        fbl.panicFmt(&msg_buf, "fbl.phys/{s}: :hull :points entries must be [x y z] finite numbers", .{fname});
    }
    return points;
}

fn shapeOf(v: j.Janet, comptime fname: []const u8) ParsedShape {
    const is_dict = j.janet_checktype(v, j.JANET_TABLE) != 0 or
        j.janet_checktype(v, j.JANET_STRUCT) != 0;
    if (!is_dict)
        fbl.panicFmt(&msg_buf, "fbl.phys/{s}: :shape must be a map {{:kind ... :size [...]}}", .{fname});
    const name = fbl.valueName(j.janet_get(v, j.janet_ckeywordv("kind"))) orelse
        j.janet_panic("fbl.phys: :shape :kind must be a keyword");
    if (std.mem.eql(u8, name, "hull")) {
        const points = readHullPoints(j.janet_get(v, j.janet_ckeywordv("points")), fname);
        return .{ .shape = .{ .convex_hull = points }, .hull_points = points };
    }
    const size = j.janet_get(v, j.janet_ckeywordv("size"));
    if (std.mem.eql(u8, name, "box")) {
        return .{ .shape = .{ .box = readVecN(size, 3, fname, ":size") } };
    }
    if (std.mem.eql(u8, name, "sphere")) {
        return .{ .shape = .{ .sphere = readVecN(size, 1, fname, ":size")[0] } };
    }
    if (std.mem.eql(u8, name, "capsule")) {
        const hr = readVecN(size, 2, fname, ":size");
        return .{ .shape = .{ .capsule = .{ .half_height = hr[0], .radius = hr[1] } } };
    }
    if (std.mem.eql(u8, name, "tapered-capsule")) {
        const hr = readVecN(size, 3, fname, ":size");
        return .{ .shape = .{ .tapered_capsule = .{
            .half_height = hr[0],
            .top_radius = hr[1],
            .bottom_radius = hr[2],
        } } };
    }
    if (std.mem.eql(u8, name, "cylinder")) {
        const hr = readVecN(size, 2, fname, ":size");
        return .{ .shape = .{ .cylinder = .{ .half_height = hr[0], .radius = hr[1] } } };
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

fn spawnMesh(st: *State, origin: physics.Origin, desc: physics.BodyDesc, ref: j.Janet) !physics.Link {
    const mesh = assets_api.meshRef(ref) orelse return error.InvalidMesh;
    var geometry: assets.Geometry = .{};
    defer geometry.deinit(st.allocator);
    try st.ent.assets.appendGeometry(mesh.handle, mesh.node, st.allocator, &geometry);
    var body = desc;
    body.shape = .{ .mesh = .{ .verts = geometry.verts.items, .tris = geometry.tris.items } };
    return st.world.spawnLinked(&st.ent.store, origin, body);
}

fn cfunBodyAdd(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 1);
    const st = state();
    const props = argv[0];
    if (j.janet_checktype(props, j.JANET_TABLE) == 0 and j.janet_checktype(props, j.JANET_STRUCT) == 0)
        j.janet_panic("fbl.phys/body-add!: props must be a table or struct");

    const shape = j.janet_get(props, j.janet_ckeywordv("shape"));
    const kind = if (fbl.isMap(shape)) fbl.valueName(j.janet_get(shape, j.janet_ckeywordv("kind"))) else null;
    const is_mesh = std.mem.eql(u8, kind orelse "", "mesh");
    var parsed: ParsedShape = .{ .shape = .{ .mesh = .{ .verts = &.{}, .tris = &.{} } } };
    defer if (!is_mesh) parsed.deinit();
    if (!is_mesh) parsed = shapeOf(shape, "body-add!");
    const desc = physics.BodyDesc{
        .shape = parsed.shape,
        .pos = readVecOpt(props, "pos", 3, "body-add!", @splat(0)),
        .rot = readVecOpt(props, "rot", 4, "body-add!", .{ 0, 0, 0, 1 }),
        .mass = numOpt(props, "mass", 0),
        .friction = numOpt(props, "friction", 0.5),
        .restitution = numOpt(props, "restitution", 0.2),
        .angular_damping = numOpt(props, "angular-damping", 0.05),
        .motion = if (hasKey(props, "motion")) motionOf(j.janet_get(props, j.janet_ckeywordv("motion"))) else .dynamic,
        .layer = layerOpt(props, "body-add!"),
        .mask = maskOpt(props, "body-add!"),
        .sensor = boolOpt(props, "sensor", false),
    };
    const origin = st.ent.store.intern(originOfRequired(props, "body-add!")) catch
        j.janet_panic("fbl.phys/body-add!: out of memory");
    if (is_mesh and desc.motion != .static) j.janet_panic("fbl.phys/body-add!: mesh shapes require :motion :static");
    const link = (if (is_mesh)
        spawnMesh(st, origin, desc, j.janet_get(shape, j.janet_ckeywordv("mesh")))
    else
        st.world.spawnLinked(&st.ent.store, origin, desc)) catch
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
    j.janet_arity(argc, 2, 3);
    const st = state();
    const from = readVecN(argv[0], 3, "raycast", "from");
    const to = readVecN(argv[1], 3, "raycast", "to");
    var opts = physics.QueryOpts{};
    if (argc == 3) {
        if (!fbl.isMap(argv[2])) j.janet_panic("fbl.phys/raycast: opts must be a map");
        opts = queryOptsOf(argv[2], "raycast");
    }
    const hit = st.world.raycastFiltered(from, to, opts) orelse return j.janet_wrap_nil();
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

fn cfunSetRot(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 2);
    const e = idOf(argv[0], "set-rot!");
    const rot = readVecN(argv[1], 4, "set-rot!", "rot");
    var length_sq: f64 = 0;
    for (rot) |component| length_sq += @as(f64, component) * component;
    if (!(length_sq > 0) or !std.math.isFinite(length_sq))
        j.janet_panic("fbl.phys/set-rot!: rot must be a non-zero quaternion");
    state().world.setBodyRot(bodyFor(e, "set-rot!"), rot);
    return j.janet_wrap_nil();
}

fn cfunSetLayer(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_arity(argc, 2, 3);
    const e = idOf(argv[0], "set-layer!");
    const layer = layerValue(argv[1], "set-layer!");
    var mask: ?u8 = null;
    if (argc == 3 and j.janet_checktype(argv[2], j.JANET_NIL) == 0)
        mask = maskValue(argv[2], "set-layer!");
    state().world.setBodyLayer(bodyFor(e, "set-layer!"), layer, mask);
    return j.janet_wrap_nil();
}

fn cfunContactEvents(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    _ = argv;
    j.janet_fixarity(argc, 0);
    const st = state();
    const events = st.world.takeContactEvents();
    const arr = j.janet_array(@intCast(events.len));
    const arr_value = j.janet_wrap_array(arr);
    j.janet_gcroot(arr_value);
    defer _ = j.janet_gcunroot(arr_value);
    for (events) |event| {
        const table = j.janet_wrap_table(j.janet_table(6));
        j.janet_gcroot(table);
        j.janet_put(table, j.janet_ckeywordv("type"), j.janet_ckeywordv(if (event.kind == .added) "added" else "removed"));
        if (event.a) |a| {
            j.janet_put(table, j.janet_ckeywordv("a"), j.janet_wrap_integer(@intCast(a.id())));
        } else {
            j.janet_put(table, j.janet_ckeywordv("a"), j.janet_wrap_nil());
        }
        if (event.b) |b| {
            j.janet_put(table, j.janet_ckeywordv("b"), j.janet_wrap_integer(@intCast(b.id())));
        } else {
            j.janet_put(table, j.janet_ckeywordv("b"), j.janet_wrap_nil());
        }
        j.janet_put(table, j.janet_ckeywordv("sensor"), j.janet_wrap_boolean(@as(c_int, if (event.sensor) 1 else 0)));
        if (event.has_pose) {
            j.janet_put(table, j.janet_ckeywordv("pos"), tuple3(event.pos));
            j.janet_put(table, j.janet_ckeywordv("normal"), tuple3(event.normal));
        } else {
            j.janet_put(table, j.janet_ckeywordv("pos"), j.janet_wrap_nil());
            j.janet_put(table, j.janet_ckeywordv("normal"), j.janet_wrap_nil());
        }
        j.janet_array_push(arr, table);
        _ = j.janet_gcunroot(table);
    }
    st.world.clearContactEvents();
    return arr_value;
}

fn cfunShapeCast(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 1);
    const st = state();
    const props = argv[0];
    if (!fbl.isMap(props)) j.janet_panic("fbl.phys/shape-cast: props must be a table or struct");
    const shape_v = j.janet_get(props, j.janet_ckeywordv("shape"));
    const kind = if (fbl.isMap(shape_v)) fbl.valueName(j.janet_get(shape_v, j.janet_ckeywordv("kind"))) else null;
    if (std.mem.eql(u8, kind orelse "", "mesh"))
        j.janet_panic("fbl.phys/shape-cast: :mesh shapes are not supported");
    var parsed = shapeOf(shape_v, "shape-cast");
    defer parsed.deinit();
    const from = readVecN(j.janet_get(props, j.janet_ckeywordv("from")), 3, "shape-cast", ":from");
    const to = readVecN(j.janet_get(props, j.janet_ckeywordv("to")), 3, "shape-cast", ":to");
    const rot = readVecOpt(props, "rot", 4, "shape-cast", .{ 0, 0, 0, 1 });
    const opts = queryOptsOf(props, "shape-cast");
    const hit = st.world.castShape(parsed.shape, from, to, rot, opts) catch
        j.janet_panic("fbl.phys/shape-cast: invalid shape or cast");
    const found = hit orelse return j.janet_wrap_nil();
    const table = j.janet_table(5);
    const tv = j.janet_wrap_table(table);
    j.janet_gcroot(tv);
    defer _ = j.janet_gcunroot(tv);
    if (st.world.entityOfBody(found.body)) |e| {
        j.janet_put(tv, j.janet_ckeywordv("body"), j.janet_wrap_integer(@intCast(e.id())));
    } else {
        j.janet_put(tv, j.janet_ckeywordv("body"), j.janet_wrap_nil());
    }
    j.janet_put(tv, j.janet_ckeywordv("pos"), tuple3(found.pos));
    j.janet_put(tv, j.janet_ckeywordv("normal"), tuple3(found.normal));
    const dx = to[0] - from[0];
    const dy = to[1] - from[1];
    const dz = to[2] - from[2];
    j.janet_put(tv, j.janet_ckeywordv("dist"), j.janet_wrap_number(found.fraction * @sqrt(dx * dx + dy * dy + dz * dz)));
    j.janet_put(tv, j.janet_ckeywordv("fraction"), j.janet_wrap_number(found.fraction));
    return tv;
}

fn perpendicularTo(axis: [3]f32) [3]f32 {
    const reference: [3]f32 = if (@abs(axis[1]) > 0.9) .{ 1, 0, 0 } else .{ 0, 1, 0 };
    var out = [3]f32{
        axis[1] * reference[2] - axis[2] * reference[1],
        axis[2] * reference[0] - axis[0] * reference[2],
        axis[0] * reference[1] - axis[1] * reference[0],
    };
    const len = @sqrt(out[0] * out[0] + out[1] * out[1] + out[2] * out[2]);
    if (len > 1e-6) {
        out[0] /= len;
        out[1] /= len;
        out[2] /= len;
    }
    return out;
}

fn jointKindOf(v: j.Janet, comptime fname: []const u8) physics.JointKind {
    const name = fbl.valueName(v) orelse
        fbl.panicFmt(&msg_buf, "fbl.phys/{s}: :kind must be a keyword", .{fname});
    if (std.mem.eql(u8, name, "fixed")) return .fixed;
    if (std.mem.eql(u8, name, "point")) return .point;
    if (std.mem.eql(u8, name, "hinge")) return .hinge;
    if (std.mem.eql(u8, name, "slider")) return .slider;
    if (std.mem.eql(u8, name, "distance")) return .distance;
    if (std.mem.eql(u8, name, "cone")) return .cone;
    fbl.panicFmt(&msg_buf, "fbl.phys/{s}: unknown joint :kind :{s}", .{ fname, name });
}

fn cfunJointAdd(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 1);
    const st = state();
    const props = argv[0];
    const fname = "joint-add!";
    if (!fbl.isMap(props)) j.janet_panic("fbl.phys/joint-add!: props must be a table or struct");
    const kind = jointKindOf(j.janet_get(props, j.janet_ckeywordv("kind")), fname);
    if (!hasKey(props, "a")) j.janet_panic("fbl.phys/joint-add!: :a is required");
    const a = bodyFor(idOf(j.janet_get(props, j.janet_ckeywordv("a")), fname), fname);
    var b: ?zphy.BodyId = null;
    if (hasKey(props, "b")) {
        const bv = j.janet_get(props, j.janet_ckeywordv("b"));
        if (j.janet_checktype(bv, j.JANET_NIL) == 0) b = bodyFor(idOf(bv, fname), fname);
    }
    var local_space = false;
    if (hasKey(props, "space")) {
        const space = fbl.valueName(j.janet_get(props, j.janet_ckeywordv("space"))) orelse
            j.janet_panic("fbl.phys/joint-add!: :space must be :world or :local");
        if (std.mem.eql(u8, space, "local")) {
            local_space = true;
        } else if (!std.mem.eql(u8, space, "world")) {
            fbl.panicFmt(&msg_buf, "fbl.phys/joint-add!: unknown :space :{s}", .{space});
        }
    }
    const has_point = hasKey(props, "point") or hasKey(props, "point-a") or hasKey(props, "point-b");
    var auto_detect = switch (kind) {
        .fixed => true,
        .slider => !has_point,
        else => false,
    };
    if (hasKey(props, "auto-detect")) auto_detect = boolOpt(props, "auto-detect", auto_detect);
    const base_point: [3]f32 = if (local_space) .{ 0, 0, 0 } else st.world.posOf(a);
    var point_a = base_point;
    var point_b = base_point;
    if (hasKey(props, "point")) {
        const p = readVecN(j.janet_get(props, j.janet_ckeywordv("point")), 3, fname, ":point");
        point_a = p;
        point_b = p;
    }
    if (hasKey(props, "point-a")) point_a = readVecN(j.janet_get(props, j.janet_ckeywordv("point-a")), 3, fname, ":point-a");
    if (hasKey(props, "point-b")) point_b = readVecN(j.janet_get(props, j.janet_ckeywordv("point-b")), 3, fname, ":point-b");
    if (hasKey(props, "point-a") and !hasKey(props, "point") and !hasKey(props, "point-b")) point_b = point_a;
    if (hasKey(props, "point-b") and !hasKey(props, "point") and !hasKey(props, "point-a")) point_a = point_b;
    var axis: [3]f32 = switch (kind) {
        .slider => .{ 1, 0, 0 },
        .cone => .{ 0, 1, 0 },
        else => .{ 0, 1, 0 },
    };
    if (hasKey(props, "axis")) axis = readVecN(j.janet_get(props, j.janet_ckeywordv("axis")), 3, fname, ":axis");
    const axis_len = @sqrt(axis[0] * axis[0] + axis[1] * axis[1] + axis[2] * axis[2]);
    if (!(axis_len > 1e-6)) j.janet_panic("fbl.phys/joint-add!: :axis must be non-zero");
    var normal = perpendicularTo(axis);
    if (hasKey(props, "normal")) normal = readVecN(j.janet_get(props, j.janet_ckeywordv("normal")), 3, fname, ":normal");
    var desc = physics.JointDesc{
        .kind = kind,
        .a = a,
        .b = b,
        .local_space = local_space,
        .auto_detect = auto_detect,
        .point_a = point_a,
        .point_b = point_b,
        .axis_a = axis,
        .axis_b = axis,
        .normal_a = normal,
        .normal_b = normal,
        .twist_a = axis,
        .twist_b = axis,
    };
    if (hasKey(props, "limits")) {
        const limits = readVecN(j.janet_get(props, j.janet_ckeywordv("limits")), 2, fname, ":limits");
        if (limits[0] > limits[1]) j.janet_panic("fbl.phys/joint-add!: :limits min must be <= max");
        switch (kind) {
            .hinge => {
                if (limits[0] < -std.math.pi or limits[1] > std.math.pi or limits[0] > 0 or limits[1] < 0)
                    j.janet_panic("fbl.phys/joint-add!: hinge :limits must be within [-pi, 0] and [0, pi]");
                desc.limit_min = limits[0];
                desc.limit_max = limits[1];
            },
            .slider => {
                desc.has_limits = true;
                desc.limit_min = limits[0];
                desc.limit_max = limits[1];
            },
            else => j.janet_panic("fbl.phys/joint-add!: :limits is only valid for :hinge and :slider"),
        }
    }
    if (kind == .hinge) {
        if (!hasKey(props, "limits")) {
            desc.limit_min = -std.math.pi;
            desc.limit_max = std.math.pi;
        }
        desc.friction = numOpt(props, "friction", 0);
        if (desc.friction < 0) j.janet_panic("fbl.phys/joint-add!: :friction must be >= 0");
    } else if (kind == .slider) {
        desc.friction = numOpt(props, "friction", 0);
        if (desc.friction < 0) j.janet_panic("fbl.phys/joint-add!: :friction must be >= 0");
    } else if (kind == .distance) {
        desc.min_distance = numOpt(props, "min", -1);
        desc.max_distance = numOpt(props, "max", -1);
        if (desc.min_distance >= 0 and desc.max_distance >= 0 and desc.min_distance > desc.max_distance)
            j.janet_panic("fbl.phys/joint-add!: distance :min must be <= :max");
    } else if (kind == .cone) {
        desc.half_cone_angle = numOpt(props, "half-angle", 0);
        if (desc.half_cone_angle < 0 or desc.half_cone_angle > std.math.pi)
            j.janet_panic("fbl.phys/joint-add!: :half-angle must be in [0, pi]");
    }
    const id = st.world.addJoint(desc) catch |err| switch (err) {
        error.InvalidBody => j.janet_panic("fbl.phys/joint-add!: :a or :b is not a body"),
        error.InvalidJoint => j.janet_panic("fbl.phys/joint-add!: invalid joint props"),
        error.JointCreationFailed => j.janet_panic("fbl.phys/joint-add!: joint creation failed"),
        error.OutOfMemory => j.janet_panic("fbl.phys/joint-add!: out of memory"),
    };
    return j.janet_wrap_integer(@intCast(id));
}

fn cfunJointRemove(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 1);
    if (j.janet_checktype(argv[0], j.JANET_NUMBER) == 0)
        j.janet_panic("fbl.phys/joint-remove!: expects a joint id");
    const n = j.janet_unwrap_number(argv[0]);
    if (!(n >= 1 and @floor(n) == n and n <= std.math.maxInt(u32)))
        j.janet_panic("fbl.phys/joint-remove!: unknown joint id");
    const removed = state().world.removeJoint(@intCast(@as(u64, @intFromFloat(n))));
    return j.janet_wrap_boolean(@as(c_int, if (removed) 1 else 0));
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
        .layer = layerOpt(props, "character-new!"),
        .mask = maskOpt(props, "character-new!"),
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
    _ = try engine.eval("(put (fbl.ent/data 2) :health 3)");
    try testing.expect(try engine.evalBoolean("(= ((fbl.ent/data 2) :health) 3)"));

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
        const e2: @import("physics.zig").Entity = @fromBackingInt(@intCast(2));
        const v = world.linearVelocityOf(world.bodyOfEntity(e2).?);
        try testing.expectApproxEqAbs(@as(f32, 1), v[0], 0.2);
    }
    _ = try engine.eval("(fbl.phys/body-remove! 2)");
    try testing.expectEqual(@as(usize, 1), world.linkCount());
    try testing.expectError(error.EvalFailed, engine.eval("(fbl.ent/get-pos 2)"));
    try testing.expectError(error.EvalFailed, engine.eval("(fbl.ent/data 2)"));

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

test "character views and follow camera interpolate across uneven frames" {
    const engine = try test_engine.Engine.boot(.{});
    defer engine.shutdown();
    _ = try engine.eval(
        \\(fbl.phys/set-gravity! [0 0 0])
        \\(def player (fbl.phys/character-new! {:origin :player :half-height 0.5 :radius 0.3}))
        \\(fbl.ent/new! :view {:position-source player :pos [0 -0.8 0]})
        \\(fbl.phys/character-set-velocity! player [3 0 0])
        \\(fbl.camera/set-mode! :follow {:target player :offset [0 5 5] :lerp 1000})
    );
    try engine.runFrame(1.0 / 60.0);
    engine.cam.tick(1.0 / 60.0);
    const store = &engine.ent.store;
    const player = store.transform(@fromBackingInt(@intCast(1))).?;
    const view = store.transform(@fromBackingInt(@intCast(2))).?;

    try engine.runFrame(0.0166);
    engine.cam.tick(0.0166);
    try testing.expectApproxEqAbs(@as(f32, 0.05), player.pos[0], 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 3 * 0.0166), store.renderTransform(view.*).pos[0], 0.0001);
    try testing.expectApproxEqAbs(store.renderTransform(view.*).pos[0], engine.cam.target[0], 0.0001);
    try testing.expectApproxEqAbs(@as(f32, -0.8), store.renderTransform(view.*).pos[1], 0.0001);

    try engine.runFrame(0.0168);
    engine.cam.tick(0.0168);
    try testing.expectApproxEqAbs(@as(f32, 0.15), player.pos[0], 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 3 * 0.0334), store.renderTransform(view.*).pos[0], 0.0001);
    try testing.expectApproxEqAbs(store.renderTransform(view.*).pos[0], engine.cam.target[0], 0.0001);

    try engine.runFrame(0.25);
    try testing.expectEqual(player.pos[0], store.renderTransform(view.*).pos[0]);
    try engine.runFrame(0.005);
    try testing.expectEqual(player.pos[0], store.renderTransform(view.*).pos[0]);

    _ = try engine.eval("(fbl.ent/remove-by-origin! :player)");
    const remaining_view = store.transform(@fromBackingInt(@intCast(2))).?;
    try testing.expectEqual(remaining_view.pos, store.renderTransform(remaining_view.*).pos);
}

test "rigid body attachments interpolate and snap on teleport" {
    const engine = try test_engine.Engine.boot(.{});
    defer engine.shutdown();
    _ = try engine.eval(
        \\(fbl.phys/set-gravity! [0 0 0])
        \\(def body (fbl.phys/body-add! {:origin :body :shape {:kind :sphere :size [0.5]}}))
        \\(fbl.ent/new! :view {:position-source body :pos [0 1 0]})
        \\(fbl.phys/set-velocity! body [3 0 0])
    );
    const store = &engine.ent.store;
    const body = store.transform(@fromBackingInt(@intCast(1))).?;
    const view = store.transform(@fromBackingInt(@intCast(2))).?;

    try engine.runFrame(1.0 / 60.0);
    try engine.runFrame(0.0166);
    const first = store.renderTransform(view.*).pos;
    try testing.expect(first[0] < body.pos[0]);
    try testing.expectApproxEqAbs(body.pos[0] * (0.0166 * 60), first[0], 0.0001);
    try testing.expectEqual(@as(f32, 1), first[1]);
    try engine.runFrame(0.0168);
    try testing.expectApproxEqAbs(@as(f32, 0.10), store.renderTransform(view.*).pos[0], 0.001);
    try engine.runFrame(0.25);
    try testing.expectEqual(body.pos[0], store.renderTransform(view.*).pos[0]);
    _ = try engine.eval("(fbl.phys/set-pos! body [20 0 0])");
    try engine.runFrame(0.005);
    try testing.expectEqual(@as(f32, 20), store.renderTransform(view.*).pos[0]);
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
    _ = try engine.eval("(put (fbl.ent/data 2) :health 5)");
    try testing.expect(try engine.evalBoolean("(= ((fbl.ent/data 2) :health) 5)"));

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

test "phys cfuns: hull and tapered capsule shapes, rotation setter and set-layer" {
    const engine = try test_engine.Engine.boot(.{});
    defer engine.shutdown();
    _ = try engine.eval("(fbl.phys/set-gravity! [0 -9.81 0])");
    _ = try engine.eval("(fbl.phys/body-add! {:origin :level :shape {:kind :box :size [15 0.5 15]} :pos [0 -0.5 0] :motion :static :restitution 0})");
    _ = try engine.eval("(fbl.phys/body-add! {:origin :props :shape {:kind :tapered-capsule :size [0.5 0.3 0.2]} :pos [2 3 0] :mass 2 :restitution 0})");
    _ = try engine.eval("(fbl.phys/body-add! {:origin :props :shape {:kind :hull :points [[0 0 0] [1 0 0] [0 1 0] [0 0 1]]} :pos [-2 3 0] :mass 2 :restitution 0})");
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.phys/body-add! {:origin :props :shape {:kind :hull :points [[0 0 0] [1 0 0] [0 1 0]]}})"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.phys/body-add! {:origin :props :shape {:kind :box :size [1 1 1]} :layer 8})"));
    var i: usize = 0;
    while (i < 90) : (i += 1) try engine.runFrame(1.0 / 60.0);
    const capsule_y = try engine.eval("(get (fbl.phys/body-pos 2) 1)");
    const hull_y = try engine.eval("(get (fbl.phys/body-pos 3) 1)");
    try testing.expect(c.janet_unwrap_number(capsule_y) < 1.2);
    try testing.expect(c.janet_unwrap_number(hull_y) < 1.2);

    _ = try engine.eval("(fbl.phys/set-gravity! [0 0 0])");
    _ = try engine.eval("(def rb (fbl.phys/body-add! {:origin :props :shape {:kind :box :size [0.5 0.5 0.5]} :pos [5 1 0]}))");
    _ = try engine.eval("(fbl.phys/set-rot! rb [0 0 1 1])");
    try engine.runFrame(1.0 / 60.0);
    const body_rot = try engine.eval("(fbl.phys/body-rot 4)");
    const rt = c.janet_unwrap_tuple(body_rot);
    try testing.expectApproxEqAbs(@as(f64, 0.70710678), c.janet_unwrap_number(rt[3]), 0.001);
    const ent_rot = try engine.eval("(fbl.ent/get-rot 4)");
    const et = c.janet_unwrap_tuple(ent_rot);
    try testing.expectApproxEqAbs(@as(f64, 0.70710678), c.janet_unwrap_number(et[3]), 0.001);
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.phys/set-rot! 4 [0 0 0 0])"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.phys/set-layer! 4 8 [0])"));
    _ = try engine.eval("(fbl.phys/set-layer! 4 3 [0 3])");

    _ = try engine.eval("(fbl.phys/set-gravity! [0 -9.81 0])");
    _ = try engine.eval("(def faller (fbl.phys/body-add! {:origin :props :shape {:kind :box :size [0.3 0.3 0.3]} :pos [9 2 0]}))");
    _ = try engine.eval("(fbl.phys/set-layer! faller 0 0)");
    i = 0;
    while (i < 60) : (i += 1) try engine.runFrame(1.0 / 60.0);
    const fall_y = try engine.eval("(get (fbl.phys/body-pos faller) 1)");
    try testing.expect(c.janet_unwrap_number(fall_y) < 0.0);
}

test "phys cfuns: layers and masks filter body collisions" {
    const engine = try test_engine.Engine.boot(.{});
    defer engine.shutdown();
    _ = try engine.eval("(fbl.phys/body-add! {:origin :level :shape {:kind :box :size [15 0.5 15]} :pos [0 -0.5 0] :motion :static :restitution 0})");
    // Overlapping boxes on layers that do not include each other pass through.
    _ = try engine.eval("(fbl.phys/body-add! {:origin :props :shape {:kind :box :size [0.4 0.4 0.4]} :pos [0 2 0] :mass 1 :layer 1 :mask [0 1] :restitution 0})");
    _ = try engine.eval("(fbl.phys/body-add! {:origin :props :shape {:kind :box :size [0.4 0.4 0.4]} :pos [0 2 0] :mass 1 :layer 2 :mask [0 2] :restitution 0})");
    // Same-layer boxes on another x column collide and stack.
    _ = try engine.eval("(fbl.phys/body-add! {:origin :props :shape {:kind :box :size [0.4 0.4 0.4]} :pos [5 0.45 0] :mass 1 :layer 1 :mask 3 :restitution 0})");
    _ = try engine.eval("(fbl.phys/body-add! {:origin :props :shape {:kind :box :size [0.4 0.4 0.4]} :pos [5 3 0] :mass 1 :layer 1 :mask 3 :restitution 0})");
    var i: usize = 0;
    while (i < 120) : (i += 1) try engine.runFrame(1.0 / 60.0);
    const ay = c.janet_unwrap_number(try engine.eval("(get (fbl.phys/body-pos 2) 1)"));
    const by = c.janet_unwrap_number(try engine.eval("(get (fbl.phys/body-pos 3) 1)"));
    const cy = c.janet_unwrap_number(try engine.eval("(get (fbl.phys/body-pos 4) 1)"));
    const dy = c.janet_unwrap_number(try engine.eval("(get (fbl.phys/body-pos 5) 1)"));
    try testing.expect(ay < 0.7 and by < 0.7);
    try testing.expect(@abs(ay - by) < 0.15);
    try testing.expect(dy - cy > 0.6);
}

test "phys cfuns: sensors emit contact events and do not block characters" {
    const engine = try test_engine.Engine.boot(.{});
    defer engine.shutdown();
    _ = try engine.eval("(fbl.phys/set-gravity! [0 0 0])");
    _ = try engine.eval("(fbl.phys/body-add! {:origin :level :shape {:kind :box :size [15 0.5 15]} :pos [0 -0.5 0] :motion :static})");
    _ = try engine.eval("(fbl.phys/body-add! {:origin :level :shape {:kind :box :size [1 1 1]} :pos [0 1 0] :motion :static :sensor true :layer 3 :mask [0 3]})");
    _ = try engine.eval("(fbl.phys/body-add! {:origin :props :shape {:kind :box :size [0.3 0.3 0.3]} :pos [0 1 0] :mass 1})");
    var i: usize = 0;
    while (i < 4) : (i += 1) try engine.runFrame(1.0 / 60.0);
    _ = try engine.eval("(var evs nil)");
    _ = try engine.eval("(set evs (fbl.phys/contact-events))");
    try testing.expect(try engine.evalBoolean(
        "(not (nil? (find |(and (= (get $ :type) :added) (= (get $ :sensor) true) (or (and (= (get $ :a) 2) (= (get $ :b) 3)) (and (= (get $ :a) 3) (= (get $ :b) 2)))) evs)))",
    ));
    try testing.expect(try engine.evalBoolean("(= 0 (length (fbl.phys/contact-events)))"));
    _ = try engine.eval("(fbl.phys/set-pos! 3 [5 1 0])");
    i = 0;
    while (i < 4) : (i += 1) try engine.runFrame(1.0 / 60.0);
    _ = try engine.eval("(set evs (fbl.phys/contact-events))");
    try testing.expect(try engine.evalBoolean(
        "(not (nil? (find |(and (= (get $ :type) :removed) (= (get $ :sensor) true) (or (and (= (get $ :a) 2) (= (get $ :b) 3)) (and (= (get $ :a) 3) (= (get $ :b) 2)))) evs)))",
    ));

    // Solid contacts report :sensor false.
    _ = try engine.eval("(fbl.phys/body-add! {:origin :props :shape {:kind :box :size [0.3 0.3 0.3]} :pos [0 -0.2 0] :mass 1})");
    i = 0;
    while (i < 4) : (i += 1) try engine.runFrame(1.0 / 60.0);
    _ = try engine.eval("(set evs (fbl.phys/contact-events))");
    try testing.expect(try engine.evalBoolean(
        "(not (nil? (find |(and (= (get $ :type) :added) (= (get $ :sensor) false) (or (and (= (get $ :a) 1) (= (get $ :b) 4)) (and (= (get $ :a) 4) (= (get $ :b) 1)))) evs)))",
    ));

    // A character walks through the sensor volume without being blocked.
    _ = try engine.eval("(fbl.phys/character-new! {:origin :player :pos [-3 0.8 0] :half-height 0.5 :radius 0.3})");
    _ = try engine.eval("(fbl.phys/character-set-velocity! 5 [3 0 0])");
    i = 0;
    while (i < 120) : (i += 1) try engine.runFrame(1.0 / 60.0);
    const x = c.janet_unwrap_number(try engine.eval("(get (fbl.ent/get-pos 5) 0)"));
    try testing.expect(x > 1.5);
}

test "phys cfuns: filtered raycast and shape cast" {
    const engine = try test_engine.Engine.boot(.{});
    defer engine.shutdown();
    _ = try engine.eval("(fbl.phys/body-add! {:origin :level :shape {:kind :box :size [15 0.5 15]} :pos [0 -0.5 0] :motion :static})");
    _ = try engine.eval("(fbl.phys/body-add! {:origin :level :shape {:kind :box :size [1 1 1]} :pos [0 1 0] :motion :static :sensor true :layer 3 :mask [0 3]})");
    _ = try engine.eval("(fbl.phys/body-add! {:origin :level :shape {:kind :box :size [0.5 0.5 0.5]} :pos [5 1 0] :motion :static})");

    try testing.expect(try engine.evalBoolean("(= 2 (get (fbl.phys/raycast [0 5 0] [0 -5 0]) :body))"));
    try testing.expect(try engine.evalBoolean("(= 1 (get (fbl.phys/raycast [0 5 0] [0 -5 0] {:mask [0]}) :body))"));
    try testing.expect(try engine.evalBoolean("(= 1 (get (fbl.phys/raycast [0 5 0] [0 -5 0] {:mask 1}) :body))"));
    try testing.expect(try engine.evalBoolean("(= 1 (get (fbl.phys/raycast [0 5 0] [0 -5 0] {:sensors false}) :body))"));
    try testing.expect(try engine.evalBoolean("(= 1 (get (fbl.phys/raycast [0 5 0] [0 -5 0] {:ignore 2}) :body))"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.phys/raycast [0 5 0] [0 -5 0] {:ignore 999})"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.phys/raycast [0 5 0] [0 -5 0] {:mask 999})"));

    const cast_hit = try engine.eval("(fbl.phys/shape-cast {:shape {:kind :sphere :size [0.5]} :from [0 5 0] :to [0 -5 0]})");
    try testing.expectEqual(@as(f64, 2), c.janet_unwrap_number(c.janet_get(cast_hit, c.janet_ckeywordv("body"))));
    try testing.expectApproxEqAbs(@as(f64, 0.25), c.janet_unwrap_number(c.janet_get(cast_hit, c.janet_ckeywordv("fraction"))), 0.001);
    const cast_pos = c.janet_unwrap_tuple(c.janet_get(cast_hit, c.janet_ckeywordv("pos")));
    try testing.expectApproxEqAbs(@as(f64, 2), c.janet_unwrap_number(cast_pos[1]), 0.001);
    const cast_normal = c.janet_unwrap_tuple(c.janet_get(cast_hit, c.janet_ckeywordv("normal")));
    try testing.expectApproxEqAbs(@as(f64, 1), c.janet_unwrap_number(cast_normal[1]), 0.01);

    try testing.expect(try engine.evalBoolean("(= 1 (get (fbl.phys/shape-cast {:shape {:kind :sphere :size [0.5]} :from [0 5 0] :to [0 -5 0] :mask [0]}) :body))"));
    try testing.expect(try engine.evalBoolean("(< (math/abs (- 0.45 (get (fbl.phys/shape-cast {:shape {:kind :sphere :size [0.5]} :from [0 5 0] :to [0 -5 0] :mask [0]}) :fraction))) 0.001)"));
    try testing.expect(try engine.evalBoolean("(nil? (fbl.phys/shape-cast {:shape {:kind :sphere :size [0.5]} :from [0 5 0] :to [0 -5 0] :mask [0] :ignore 1}))"));
    try testing.expect(try engine.evalBoolean("(nil? (fbl.phys/shape-cast {:shape {:kind :sphere :size [0.5]} :from [20 5 0] :to [20 -5 0]}))"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.phys/shape-cast {:shape {:kind :mesh :mesh 1} :from [0 5 0] :to [0 0 0]})"));
}

test "phys cfuns: joints hold, limit and clean up with bodies" {
    const engine = try test_engine.Engine.boot(.{});
    defer engine.shutdown();
    _ = try engine.eval("(fbl.phys/body-add! {:origin :level :shape {:kind :box :size [30 0.5 30]} :pos [0 -0.5 0] :motion :static})");
    // Point joint holds a box in place; removing it lets the box fall.
    _ = try engine.eval("(def pbox (fbl.phys/body-add! {:origin :props :shape {:kind :box :size [0.5 0.5 0.5]} :pos [0 3 0] :mass 2}))");
    _ = try engine.eval("(def pj (fbl.phys/joint-add! {:kind :point :a pbox :point [0 3 0]}))");
    try testing.expectEqual(@as(usize, 1), engine.phys.?.world.jointCount());
    var i: usize = 0;
    while (i < 60) : (i += 1) try engine.runFrame(1.0 / 60.0);
    try testing.expect(try engine.evalBoolean("(< (math/abs (- (get (fbl.phys/body-pos pbox) 1) 3)) 0.2)"));
    try testing.expect(try engine.evalBoolean("(fbl.phys/joint-remove! pj)"));
    try testing.expect(try engine.evalBoolean("(not (fbl.phys/joint-remove! pj))"));
    i = 0;
    while (i < 60) : (i += 1) try engine.runFrame(1.0 / 60.0);
    try testing.expect(try engine.evalBoolean("(< (get (fbl.phys/body-pos pbox) 1) 2.5)"));

    // Distance joint keeps the body on a sphere of radius 2 around the world anchor.
    _ = try engine.eval("(def dbox (fbl.phys/body-add! {:origin :props :shape {:kind :box :size [0.2 0.2 0.2]} :pos [4 2 0] :mass 2}))");
    _ = try engine.eval("(def dj (fbl.phys/joint-add! {:kind :distance :a dbox :point [4 2 0] :point-b [4 0 0]}))");
    // Hinge at the top edge: box center stays 0.5 from the anchor.
    _ = try engine.eval("(def hbox (fbl.phys/body-add! {:origin :props :shape {:kind :box :size [0.5 0.5 0.5]} :pos [8 2 0] :mass 2}))");
    _ = try engine.eval("(def hj (fbl.phys/joint-add! {:kind :hinge :a hbox :point [8 2.5 0] :axis [0 0 1] :limits [-1 1]}))");
    // Fixed joint welds to the world at the current pose.
    _ = try engine.eval("(def fbox (fbl.phys/body-add! {:origin :props :shape {:kind :box :size [0.3 0.3 0.3]} :pos [12 2 0] :mass 2}))");
    _ = try engine.eval("(def fj (fbl.phys/joint-add! {:kind :fixed :a fbox}))");
    // Slider limits movement to the x axis around the start pose.
    _ = try engine.eval("(def sbox (fbl.phys/body-add! {:origin :props :shape {:kind :box :size [0.3 0.3 0.3]} :pos [16 2 0] :mass 2}))");
    _ = try engine.eval("(def sj (fbl.phys/joint-add! {:kind :slider :a sbox :axis [1 0 0] :limits [-1 1]}))");
    _ = try engine.eval("(fbl.phys/apply-impulse! sbox [0 8 8])");
    // Cone joint pins the body point.
    _ = try engine.eval("(def cbox (fbl.phys/body-add! {:origin :props :shape {:kind :box :size [0.3 0.3 0.3]} :pos [20 2 0] :mass 2}))");
    _ = try engine.eval("(def cj (fbl.phys/joint-add! {:kind :cone :a cbox :point [20 2 0] :axis [0 1 0] :half-angle 0.5}))");
    i = 0;
    while (i < 90) : (i += 1) try engine.runFrame(1.0 / 60.0);
    try testing.expect(try engine.evalBoolean(
        "(let [p (fbl.phys/body-pos dbox)] (< (math/abs (- (math/sqrt (+ (* (- (p 0) 4) (- (p 0) 4)) (* (p 1) (p 1)) (* (p 2) (p 2)))) 2)) 0.15))",
    ));
    try testing.expect(try engine.evalBoolean(
        "(let [p (fbl.phys/body-pos hbox)] (< (math/abs (- (math/sqrt (+ (* (- (p 0) 8) (- (p 0) 8)) (* (- (p 1) 2.5) (- (p 1) 2.5)) (* (p 2) (p 2)))) 0.5)) 0.1))",
    ));
    try testing.expect(try engine.evalBoolean("(< (math/abs (- (get (fbl.phys/body-pos fbox) 1) 2)) 0.05)"));
    try testing.expect(try engine.evalBoolean(
        "(let [p (fbl.phys/body-pos sbox)] (and (< (math/abs (- (p 1) 2)) 0.2) (< (math/abs (p 2)) 0.2) (>= (p 0) 14.9) (<= (p 0) 17.1)))",
    ));
    try testing.expect(try engine.evalBoolean("(< (math/abs (- (get (fbl.phys/body-pos cbox) 1) 2)) 0.2)"));

    // Removing an entity releases its joints.
    _ = try engine.eval("(def rbox (fbl.phys/body-add! {:origin :props :shape {:kind :box :size [0.3 0.3 0.3]} :pos [24 2 0] :mass 2}))");
    _ = try engine.eval("(def rj (fbl.phys/joint-add! {:kind :point :a rbox :point [24 2 0]}))");
    const before = engine.phys.?.world.jointCount();
    _ = try engine.eval("(fbl.ent/destroy! rbox)");
    try testing.expectEqual(before - 1, engine.phys.?.world.jointCount());
    try testing.expect(try engine.evalBoolean("(not (fbl.phys/joint-remove! rj))"));

    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.phys/joint-add! {:kind :point :a 999})"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.phys/joint-add! {:kind :nope :a 2})"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.phys/joint-add! {:kind :hinge :a 2 :limits [2 1]})"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.phys/joint-add! {:kind :point :a 2 :limits [-1 1]})"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.phys/joint-add! {:kind :cone :a 2 :half-angle 4})"));
}

test "phys cfuns: character layer masks filter collision" {
    const engine = try test_engine.Engine.boot(.{});
    defer engine.shutdown();
    _ = try engine.eval("(fbl.phys/body-add! {:origin :level :shape {:kind :box :size [15 0.5 15]} :pos [0 -0.5 0] :motion :static :restitution 0})");
    _ = try engine.eval("(fbl.phys/body-add! {:origin :level :shape {:kind :box :size [0.3 2 3]} :pos [0 1.5 0] :motion :static :layer 1 :mask [0 1]})");
    _ = try engine.eval("(fbl.phys/character-new! {:origin :player :pos [-3 0.8 0] :half-height 0.5 :radius 0.3 :mask [0]})");
    _ = try engine.eval("(fbl.phys/character-new! {:origin :player :pos [-3 0.8 2] :half-height 0.5 :radius 0.3 :mask [0 1]})");
    _ = try engine.eval("(fbl.phys/character-set-velocity! 3 [3 0 0])");
    _ = try engine.eval("(fbl.phys/character-set-velocity! 4 [3 0 0])");
    var i: usize = 0;
    while (i < 90) : (i += 1) try engine.runFrame(1.0 / 60.0);
    const pass_x = c.janet_unwrap_number(try engine.eval("(get (fbl.ent/get-pos 3) 0)"));
    const stop_x = c.janet_unwrap_number(try engine.eval("(get (fbl.ent/get-pos 4) 0)"));
    try testing.expect(pass_x > 0.5);
    try testing.expect(stop_x < -0.4);
}
