const std = @import("std");
const zphy = @import("zjolt");
const ecs = @import("ecs.zig");

// Jolt wiring behind one seam. Single-threaded
// (num_threads = 0, jobs run on the calling thread) for determinism and
// to keep the wasm target free of pthreads; Jolt's no-thread path
// executes jobs via barrier Wait().
//
// Layer model: two object layers (non-moving / moving) mapped to two
// broad-phase layers. Non-moving collides with moving only; moving
// collides with everything. Mirrors Jolt's own Hello World layers.
//
// Entity<->body sync: bodies created through spawnLinked carry an ECS
// entity; sync() writes body transforms back into the store every step
// or frame. The renderer reads the store, never the physics system.

pub const object_layers = struct {
    pub const non_moving: zphy.ObjectLayer = 0;
    pub const moving: zphy.ObjectLayer = 1;
    pub const len: u32 = 2;
};

pub const broad_phase_layers = struct {
    pub const non_moving: zphy.BroadPhaseLayer = 0;
    pub const moving: zphy.BroadPhaseLayer = 1;
    const len = broad_phase_layers_len;
};

const broad_phase_layers_len = 2;

/// Must outlive the PhysicsSystem it was registered with.
pub const BroadphaseLayerInterface = extern struct {
    interface: zphy.BroadPhaseLayerInterface = .init(@This()),
    object_to_broad_phase: [broad_phase_layers_len]zphy.BroadPhaseLayer = .{
        broad_phase_layers.non_moving,
        broad_phase_layers.moving,
    },

    pub fn getNumBroadPhaseLayers(interface: *const zphy.BroadPhaseLayerInterface) callconv(.c) u32 {
        _ = interface;
        return broad_phase_layers_len;
    }

    pub fn getBroadPhaseLayer(
        interface: *const zphy.BroadPhaseLayerInterface,
        layer: zphy.ObjectLayer,
    ) callconv(.c) zphy.BroadPhaseLayer {
        const self: *const BroadphaseLayerInterface = @alignCast(@fieldParentPtr("interface", interface));
        return self.object_to_broad_phase[@intCast(layer)];
    }
};

pub const ObjectVsBroadphaseFilter = extern struct {
    filter: zphy.ObjectVsBroadPhaseLayerFilter = .init(@This()),

    pub fn shouldCollide(
        _: *const zphy.ObjectVsBroadPhaseLayerFilter,
        layer1: zphy.ObjectLayer,
        layer2: zphy.BroadPhaseLayer,
    ) callconv(.c) bool {
        return switch (layer1) {
            object_layers.non_moving => layer2 == broad_phase_layers.moving,
            object_layers.moving => true,
            else => false,
        };
    }
};

pub const ObjectLayerPairFilter = extern struct {
    filter: zphy.ObjectLayerPairFilter = .init(@This()),

    pub fn shouldCollide(
        _: *const zphy.ObjectLayerPairFilter,
        object1: zphy.ObjectLayer,
        object2: zphy.ObjectLayer,
    ) callconv(.c) bool {
        return switch (object1) {
            object_layers.non_moving => object2 == object_layers.moving,
            object_layers.moving => true,
            else => false,
        };
    }
};

pub const Motion = zphy.MotionType;
pub const BodyId = zphy.BodyId;
pub const GroundState = zphy.CharacterGroundState;

// Re-exports so consumers (examples, later cfuns) never import ecs.zig
// through a second module root.
pub const Store = ecs.Store;
pub const Origin = ecs.Origin;
pub const Entity = ecs.Entity;
pub const Transform = ecs.Transform;
pub const toMat = ecs.toMat;

pub const Shape = union(enum) {
    box: [3]f32, // half extents
    sphere: f32,
    cylinder: struct { half_height: f32, radius: f32 },
    capsule: struct { half_height: f32, radius: f32 },
};

pub const BodyDesc = struct {
    shape: Shape,
    pos: [3]f32 = .{ 0, 0, 0 },
    motion: Motion = .dynamic,
    friction: f32 = 0.5,
    restitution: f32 = 0.2,
    // Override the body's mass (inertia from the shape). 0 keeps Jolt's
    // default density (1000 kg/m^3), which makes real-scale geometry
    // far too heavy for gameplay push interactions.
    mass: f32 = 0,
    // Angular damping: Jolt's default 0.05 lets nudged props spin for
    // ~20 s, which reads as glitchy; gameplay props want ~1.
    angular_damping: f32 = 0.05,
    // Rotation quaternion (x, y, z, w); upright when default.
    rot: [4]f32 = .{ 0, 0, 0, 1 },
};

fn objectLayerFor(motion: Motion) zphy.ObjectLayer {
    return switch (motion) {
        .static => object_layers.non_moving,
        .kinematic, .dynamic => object_layers.moving,
    };
}

fn makeShape(desc: Shape) !*zphy.Shape {
    const settings = switch (desc) {
        .box => |he| (try zphy.BoxShapeSettings.create(he)).asShapeSettings(),
        .sphere => |r| (try zphy.SphereShapeSettings.create(r)).asShapeSettings(),
        .cylinder => |d| (try zphy.CylinderShapeSettings.create(d.half_height, d.radius)).asShapeSettings(),
        .capsule => |d| (try zphy.CapsuleShapeSettings.create(d.half_height, d.radius)).asShapeSettings(),
    };
    defer settings.release();
    return settings.createShape();
}

pub fn init(allocator: std.mem.Allocator) !void {
    // num_threads = 0: no worker threads; jobs execute on the calling
    // thread during barrier waits (sequential, deterministic). On wasm
    // Jolt ignores the thread count entirely when built without pthreads.
    try zphy.init(allocator, .{ .num_threads = 0 });
}

pub fn deinit() void {
    zphy.deinit();
}

pub const Link = struct {
    body: zphy.BodyId,
    entity: ecs.Entity,
};

fn quatRotate(q: [4]f32, v: [3]f32) [3]f32 {
    // Jolt quat convention x,y,z,w.
    const u = [3]f32{ q[0], q[1], q[2] };
    const t = [3]f32{
        2 * (u[1] * v[2] - u[2] * v[1]),
        2 * (u[2] * v[0] - u[0] * v[2]),
        2 * (u[0] * v[1] - u[1] * v[0]),
    };
    return .{
        v[0] + q[3] * t[0] + (u[1] * t[2] - u[2] * t[1]),
        v[1] + q[3] * t[1] + (u[2] * t[0] - u[0] * t[2]),
        v[2] + q[3] * t[2] + (u[0] * t[1] - u[1] * t[0]),
    };
}

fn quatRotateInv(q: [4]f32, v: [3]f32) [3]f32 {
    return quatRotate(.{ -q[0], -q[1], -q[2], q[3] }, v);
}

fn sphereVsAabb(c: [3]f32, r2: f32, min_b: anytype, max_b: anytype) bool {
    var d2: f32 = 0;
    inline for (0..3) |i| {
        const dmin = c[i] - min_b[i];
        if (dmin < 0) {
            d2 += dmin * dmin;
        } else {
            const dmax = c[i] - max_b[i];
            if (dmax > 0) d2 += dmax * dmax;
        }
    }
    return d2 <= r2;
}

pub const World = struct {
    allocator: std.mem.Allocator,
    physics: *zphy.PhysicsSystem,
    body_iface: *zphy.BodyInterface,
    layer_interface: BroadphaseLayerInterface,
    vs_broadphase: ObjectVsBroadphaseFilter,
    layer_pair: ObjectLayerPairFilter,
    links: std.ArrayListUnmanaged(Link) = .empty,
    characters: std.ArrayListUnmanaged(*Character) = .empty,

    pub fn create(allocator: std.mem.Allocator, max_bodies: u32) !*World {
        const self = try allocator.create(World);
        errdefer allocator.destroy(self);
        self.* = .{
            .allocator = allocator,
            .physics = undefined,
            .body_iface = undefined,
            .layer_interface = .{},
            .vs_broadphase = .{},
            .layer_pair = .{},
        };
        self.physics = try zphy.PhysicsSystem.create(
            @ptrCast(&self.layer_interface),
            @ptrCast(&self.vs_broadphase),
            @ptrCast(&self.layer_pair),
            .{ .max_bodies = max_bodies },
        );
        self.body_iface = @constCast(self.physics.getBodyInterface());
        return self;
    }

    pub fn destroy(self: *World) void {
        const allocator = self.allocator;
        for (self.characters.items) |character| {
            character.impl.destroy();
            allocator.destroy(character);
        }
        self.characters.deinit(allocator);
        self.physics.destroy();
        self.links.deinit(allocator);
        allocator.destroy(self);
    }

    pub fn setGravity(self: *World, gravity: [3]f32) void {
        self.physics.setGravity(gravity);
    }

    pub fn addBody(self: *World, desc: BodyDesc) !zphy.BodyId {
        const shape = try makeShape(desc.shape);
        defer shape.release();
        var settings = zphy.BodyCreationSettings{};
        settings.shape = shape;
        settings.position = .{ desc.pos[0], desc.pos[1], desc.pos[2], 0 };
        settings.motion_type = desc.motion;
        settings.object_layer = objectLayerFor(desc.motion);
        settings.friction = desc.friction;
        settings.restitution = desc.restitution;
        settings.angular_damping = desc.angular_damping;
        settings.rotation = .{ desc.rot[0], desc.rot[1], desc.rot[2], desc.rot[3] };
        if (desc.mass > 0) {
            settings.override_mass_properties = .calc_inertia;
            settings.mass_properties_override.mass = desc.mass;
        }
        return self.body_iface.createAndAddBody(
            settings,
            if (desc.motion == .static) .dont_activate else .activate,
        ) catch |e| switch (e) {
            error.FailedToCreateBody => error.BodyCreationFailed,
        };
    }

    pub fn removeBody(self: *World, body: zphy.BodyId) void {
        self.body_iface.removeAndDestroyBody(body);
        for (self.links.items, 0..) |link, i| {
            if (link.body == body) {
                _ = self.links.swapRemove(i);
                break;
            }
        }
    }

    // Spawns an entity and a rigid body linked to it. The entity holds
    // an identity transform; sync() keeps it true while the body moves.
    pub fn spawnLinked(
        self: *World,
        store: *ecs.Store,
        origin: ecs.Origin,
        desc: BodyDesc,
    ) !Link {
        const body = try self.addBody(desc);
        errdefer self.removeBody(body);
        const entity = try store.spawn(origin);
        store.transform(entity).?.pos = desc.pos;
        const link = Link{ .body = body, .entity = entity };
        try self.links.append(self.allocator, link);
        return link;
    }

    // Spawns an entity plus a CharacterVirtual (no rigid body). The
    // entity transform is set once; syncCharacters keeps it true.
    pub fn spawnCharacter(
        self: *World,
        store: *ecs.Store,
        origin: ecs.Origin,
        desc: CharacterDesc,
    ) !*Character {
        const shape = try makeShape(.{ .capsule = .{ .half_height = desc.half_height, .radius = desc.radius } });
        defer shape.release();
        const settings = try zphy.CharacterVirtualSettings.create();
        defer settings.release();
        // The mirror assignment bypasses RefConst refcounting; give the
        // settings object its own shape reference so deleting it after
        // create does not free the shape under the character.
        shape.addRef();
        settings.shape = shape;
        settings.max_slope_angle = std.math.degreesToRadians(desc.max_slope_deg);
        settings.mass = desc.mass;
        settings.max_strength = desc.max_strength;
        const impl = try zphy.CharacterVirtual.create(
            settings,
            desc.pos,
            .{ 0, 0, 0, 1 },
            self.physics,
        );
        errdefer impl.destroy();
        const entity = try store.spawn(origin);
        store.transform(entity).?.pos = desc.pos;
        const character = try self.allocator.create(Character);
        errdefer self.allocator.destroy(character);
        character.* = .{
            .world = self,
            .entity = entity,
            .impl = impl,
            .half_height = desc.half_height,
            .radius = desc.radius,
        };
        try self.characters.append(self.allocator, character);
        return character;
    }

    pub fn removeCharacter(self: *World, character: *Character) void {
        for (self.characters.items, 0..) |c, i| {
            if (c == character) {
                _ = self.characters.swapRemove(i);
                break;
            }
        }
        character.impl.destroy();
        self.allocator.destroy(character);
    }

    // Writes each character's position into its linked entity transform.
    pub fn syncCharacters(self: *World, store: *ecs.Store) void {
        for (self.characters.items) |character| character.syncEntity(store);
    }

    // Sphere overlap against the current world state (between steps,
    // like raycast): linked bodies by shape AABB, characters by capsule
    // AABB. Overlapping entity ids append to `out` — broad query; the
    // caller filters (sensor/trigger logic is script-side).
    pub fn overlapSphere(
        self: *World,
        center: [3]f32,
        radius: f32,
        out: *std.ArrayListUnmanaged(ecs.Entity),
        allocator: std.mem.Allocator,
    ) !void {
        const r2 = radius * radius;
        for (self.links.items) |link| {
            var lock: zphy.BodyLockRead = .{};
            zphy.BodyLockRead.lock(&lock, self.physics.getBodyLockInterface(), link.body);
            defer zphy.BodyLockRead.unlock(&lock);
            const body = lock.body orelse continue;
            if (sphereVsAabb(center, r2, body.bounds_min, body.bounds_max))
                try out.append(allocator, link.entity);
        }
        for (self.characters.items) |character| {
            const p = character.pos();
            const rr = character.radius;
            const hh = character.half_height;
            const min: [3]f32 = .{ p[0] - rr, p[1] - (hh + rr), p[2] - rr };
            const max: [3]f32 = .{ p[0] + rr, p[1] + (hh + rr), p[2] + rr };
            if (sphereVsAabb(center, r2, min, max))
                try out.append(allocator, character.entity);
        }
    }

    pub fn characterCount(self: *const World) usize {
        return self.characters.items.len;
    }

    pub fn bodyOfEntity(self: *const World, entity: ecs.Entity) ?zphy.BodyId {
        for (self.links.items) |link| {
            if (link.entity == entity) return link.body;
        }
        return null;
    }

    pub fn entityOfBody(self: *const World, body: zphy.BodyId) ?ecs.Entity {
        for (self.links.items) |link| {
            if (link.body == body) return link.entity;
        }
        return null;
    }

    pub fn characterOfEntity(self: *World, entity: ecs.Entity) ?*Character {
        for (self.characters.items) |character| {
            if (character.entity == entity) return character;
        }
        return null;
    }

    pub fn setBodyPos(self: *World, body: zphy.BodyId, pos: [3]f32) void {
        self.body_iface.setPosition(body, pos, .activate);
    }

    pub fn setBodyRot(self: *World, body: zphy.BodyId, rot: [4]f32) void {
        self.body_iface.setRotation(body, rot, .activate);
    }

    pub fn step(self: *World, dt: f32) !void {
        try self.physics.update(dt, .{ .collision_steps = 1 });
    }

    pub fn posOf(self: *const World, body: zphy.BodyId) [3]f32 {
        return self.body_iface.getPosition(body);
    }

    pub fn rotOf(self: *const World, body: zphy.BodyId) [4]f32 {
        return self.body_iface.getRotation(body);
    }

    pub fn setLinearVelocity(self: *World, body: zphy.BodyId, vel: [3]f32) void {
        self.body_iface.activate(body);
        self.body_iface.setLinearVelocity(body, vel);
    }

    // Shove a body (character pushing a crate); activates the body first.
    pub fn applyImpulse(self: *World, body: zphy.BodyId, impulse: [3]f32) void {
        self.body_iface.activate(body);
        self.body_iface.addImpulse(body, impulse);
    }

    pub fn linearVelocityOf(self: *const World, body: zphy.BodyId) [3]f32 {
        return self.body_iface.getLinearVelocity(body);
    }

    pub const RaycastHit = struct {
        body: zphy.BodyId,
        pos: [3]f32,
        normal: [3]f32,
        fraction: f32,
    };

    // First hit along from -> to against the current world state
    // (query runs outside the update loop; safe between steps).
    // World-space normal follows Body::GetWorldSpaceSurfaceNormal:
    // local position is center-of-mass-relative, rotated back by the
    // body rotation.
    pub fn raycast(self: *World, from: [3]f32, to: [3]f32) ?RaycastHit {
        const dir = [3]f32{
            to[0] - from[0],
            to[1] - from[1],
            to[2] - from[2],
        };
        const query = self.physics.getNarrowPhaseQuery();
        const result = query.castRay(
            .{
                .origin = .{ from[0], from[1], from[2], 1 },
                .direction = .{ dir[0], dir[1], dir[2], 0 },
            },
            .{},
        );
        if (!result.has_hit) return null;
        const hit = result.hit;
        const pos = [3]f32{
            from[0] + dir[0] * hit.fraction,
            from[1] + dir[1] * hit.fraction,
            from[2] + dir[2] * hit.fraction,
        };
        var lock: zphy.BodyLockRead = .{};
        zphy.BodyLockRead.lock(&lock, self.physics.getBodyLockInterface(), hit.body_id);
        defer zphy.BodyLockRead.unlock(&lock);
        var normal = [3]f32{ 0, 1, 0 };
        if (lock.body) |body| {
            const com: [3]f32 = .{ body.position[0], body.position[1], body.position[2] };
            const local = quatRotateInv(
                body.rotation,
                .{ pos[0] - com[0], pos[1] - com[1], pos[2] - com[2] },
            );
            normal = quatRotate(body.rotation, body.shape.getSurfaceNormal(hit.sub_shape_id, local));
        }
        return .{ .body = hit.body_id, .pos = pos, .normal = normal, .fraction = hit.fraction };
    }

    // Writes body transforms into the linked entities' transforms.
    pub fn sync(self: *World, store: *ecs.Store) void {
        for (self.links.items) |link| {
            const transform = store.transform(link.entity) orelse continue;
            transform.pos = self.posOf(link.body);
            transform.rot = self.rotOf(link.body);
        }
    }

    pub fn linkCount(self: *const World) usize {
        return self.links.items.len;
    }
};

pub const CharacterDesc = struct {
    half_height: f32, // cylinder part of the capsule
    radius: f32,
    pos: [3]f32 = .{ 0, 0, 0 }, // capsule center; feet at pos.y - (half_height + radius)
    max_slope_deg: f32 = 50,
    mass: f32 = 70,
    max_strength: f32 = 100,
};

/// CharacterVirtual wrapper: kinematic movement with capsule shape,
/// ground state and velocity; no rigid body in the world. `update`
/// does the per-step movement pass against the current broadphase.
pub const Character = struct {
    world: *World,
    entity: ecs.Entity,
    impl: *zphy.CharacterVirtual,
    // Capsule dims kept for overlap queries (the impl shape is opaque).
    half_height: f32,
    radius: f32,

    pub fn destroy(self: *Character) void {
        self.world.removeCharacter(self);
    }

    pub fn update(self: *Character, dt: f32) void {
        const g = self.world.physics.getGravity();
        const g2 = g[0] * g[0] + g[1] * g[1] + g[2] * g[2];
        if (g2 > 0) {
            var v = self.velocity();
            const gn = .{ g[0], g[1], g[2] };
            const inv_len = 1.0 / @sqrt(g2);
            const n = .{ gn[0] * inv_len, gn[1] * inv_len, gn[2] * inv_len };
            const along = v[0] * n[0] + v[1] * n[1] + v[2] * n[2];
            if (self.isOnGround() and along >= 0) {
                // Moving into (or resting on) the ground: cancel our
                // gravity-axis velocity and take the ground's motion, so
                // gravity does not accumulate while standing.
                const gv = self.impl.getGroundVelocity();
                const g_along = gv[0] * n[0] + gv[1] * n[1] + gv[2] * n[2];
                v[0] += n[0] * (g_along - along);
                v[1] += n[1] * (g_along - along);
                v[2] += n[2] * (g_along - along);
                self.setVelocity(v);
            } else {
                v[0] += g[0] * dt;
                v[1] += g[1] * dt;
                v[2] += g[2] * dt;
                self.setVelocity(v);
            }
        }
        self.impl.update(dt, g, .{});
    }

    pub fn pos(self: *const Character) [3]f32 {
        return self.impl.getPosition();
    }

    pub fn setPos(self: *Character, p: [3]f32) void {
        self.impl.setPosition(p);
    }

    pub fn velocity(self: *const Character) [3]f32 {
        return self.impl.getLinearVelocity();
    }

    pub fn setVelocity(self: *Character, v: [3]f32) void {
        self.impl.setLinearVelocity(v);
    }

    pub fn groundState(self: *const Character) GroundState {
        return self.impl.getGroundState();
    }

    pub fn isOnGround(self: *const Character) bool {
        return self.impl.getGroundState() == .on_ground;
    }

    pub fn syncEntity(self: *const Character, store: *ecs.Store) void {
        const t = store.transform(self.entity) orelse return;
        t.pos = self.pos();
    }
};

// --- tests ---

const testing = std.testing;

test "layer filters" {
    const bpi = BroadphaseLayerInterface{};
    try testing.expectEqual(broad_phase_layers_len, BroadphaseLayerInterface.getNumBroadPhaseLayers(&bpi.interface));
    try testing.expectEqual(broad_phase_layers.non_moving, BroadphaseLayerInterface.getBroadPhaseLayer(&bpi.interface, object_layers.non_moving));
    try testing.expectEqual(broad_phase_layers.moving, BroadphaseLayerInterface.getBroadPhaseLayer(&bpi.interface, object_layers.moving));

    const vbp = ObjectVsBroadphaseFilter{};
    try testing.expect(ObjectVsBroadphaseFilter.shouldCollide(&vbp.filter, object_layers.moving, broad_phase_layers.non_moving));
    try testing.expect(ObjectVsBroadphaseFilter.shouldCollide(&vbp.filter, object_layers.moving, broad_phase_layers.moving));
    try testing.expect(!ObjectVsBroadphaseFilter.shouldCollide(&vbp.filter, object_layers.non_moving, broad_phase_layers.non_moving));
    try testing.expect(ObjectVsBroadphaseFilter.shouldCollide(&vbp.filter, object_layers.non_moving, broad_phase_layers.moving));

    const pair = ObjectLayerPairFilter{};
    try testing.expect(ObjectLayerPairFilter.shouldCollide(&pair.filter, object_layers.moving, object_layers.moving));
    try testing.expect(ObjectLayerPairFilter.shouldCollide(&pair.filter, object_layers.moving, object_layers.non_moving));
    try testing.expect(!ObjectLayerPairFilter.shouldCollide(&pair.filter, object_layers.non_moving, object_layers.non_moving));
    try testing.expect(ObjectLayerPairFilter.shouldCollide(&pair.filter, object_layers.non_moving, object_layers.moving));

    try testing.expectEqual(object_layers.non_moving, objectLayerFor(.static));
    try testing.expectEqual(object_layers.moving, objectLayerFor(.dynamic));
    try testing.expectEqual(object_layers.moving, objectLayerFor(.kinematic));
}

test "drop a box onto a floor" {
    try init(testing.allocator);
    defer deinit();

    var store = ecs.Store.init(testing.allocator);
    defer store.deinit();

    const world = try World.create(testing.allocator, 1024);
    defer world.destroy();
    world.setGravity(.{ 0, -9.81, 0 });

    const origin = try store.intern("physics-shapes");
    _ = try world.spawnLinked(&store, origin, .{
        .shape = .{ .box = .{ 15, 0.5, 15 } },
        .pos = .{ 0, -0.5, 0 },
        .motion = .static,
        .restitution = 0,
    });
    const box = try world.spawnLinked(&store, origin, .{
        .shape = .{ .box = .{ 0.5, 0.5, 0.5 } },
        .pos = .{ 2, 3, 0 },
        .restitution = 0,
    });

    var i: usize = 0;
    while (i < 120) : (i += 1) try world.step(1.0 / 60.0);
    world.sync(&store);

    const pos = world.posOf(box.body);
    try testing.expectApproxEqAbs(@as(f32, 2.0), pos[0], 0.2);
    try testing.expect(pos[1] < 0.6); // resting on the floor
    try testing.expectApproxEqAbs(@as(f32, 0.0), pos[2], 0.2);

    const t = store.transform(box.entity).?;
    try testing.expectApproxEqAbs(@as(f32, 0.5), t.pos[1], 0.1);
    try testing.expectApproxEqAbs(@as(f32, 2.0), t.pos[0], 0.01);
    try testing.expectEqual(@as(usize, 2), world.linkCount());

    // Remove the box body; the link goes with it, the floor stays.
    world.removeBody(box.body);
    try testing.expectEqual(@as(usize, 1), world.linkCount());
    try testing.expectEqual(@as(u32, 1), world.physics.getNumBodies());
}

test "applyImpulse adds velocity to a resting body" {
    try init(testing.allocator);
    defer deinit();

    var store = ecs.Store.init(testing.allocator);
    defer store.deinit();

    const world = try World.create(testing.allocator, 1024);
    defer world.destroy();
    world.setGravity(.{ 0, -9.81, 0 });

    const origin = try store.intern("test");
    _ = try world.spawnLinked(&store, origin, .{
        .shape = .{ .box = .{ 10, 0.5, 10 } },
        .pos = .{ 0, -0.5, 0 },
        .motion = .static,
        .friction = 0.2,
    });
    const crate = try world.spawnLinked(&store, origin, .{
        .shape = .{ .box = .{ 0.4, 0.4, 0.4 } },
        .pos = .{ 0, 0.4, 0 },
        .restitution = 0,
        .mass = 4,
    });
    var i: usize = 0;
    while (i < 120) : (i += 1) try world.step(1.0 / 60.0);
    const v0 = world.linearVelocityOf(crate.body);
    try testing.expectApproxEqAbs(@as(f32, 0.0), v0[0], 0.05);

    // 4 kg crate: a 4 N*s shove adds 1 m/s along the impulse.
    world.applyImpulse(crate.body, .{ 4, 0, 0 });
    const v = world.linearVelocityOf(crate.body);
    try testing.expectApproxEqAbs(@as(f32, 1.0), v[0], 0.05);
    try testing.expectApproxEqAbs(@as(f32, 0.0), v[1], 0.05);
}

test "character lands, walks and jumps on a floor" {
    try init(testing.allocator);
    defer deinit();

    var store = ecs.Store.init(testing.allocator);
    defer store.deinit();

    const world = try World.create(testing.allocator, 1024);
    defer world.destroy();
    world.setGravity(.{ 0, -9.81, 0 });

    const origin = try store.intern("test");
    _ = try world.spawnLinked(&store, origin, .{
        .shape = .{ .box = .{ 15, 0.5, 15 } },
        .pos = .{ 0, -0.5, 0 },
        .motion = .static,
        .restitution = 0,
    });

    const character = try world.spawnCharacter(&store, origin, .{
        .half_height = 0.5,
        .radius = 0.3,
        .pos = .{ 0, 0.8, 0 }, // capsule center; feet touch at 0.0
    });
    defer character.destroy();
    try testing.expectEqual(@as(usize, 1), world.characterCount());

    const dt = 1.0 / 60.0;
    var i: usize = 0;
    while (!character.isOnGround() and i < 240) : (i += 1) {
        character.update(dt);
        try world.step(dt);
    }
    try testing.expect(character.isOnGround());
    const rest = character.pos();
    try testing.expectApproxEqAbs(@as(f32, 0.0), rest[0], 0.01);
    try testing.expectApproxEqAbs(@as(f32, 0.8), rest[1], 0.15);
    try testing.expectApproxEqAbs(@as(f32, 0.0), rest[2], 0.01);

    // Walk along +x while staying grounded.
    character.setVelocity(.{ 3, 0, 0 });
    i = 0;
    while (i < 30) : (i += 1) {
        character.update(dt);
        try world.step(dt);
    }
    try testing.expect(character.isOnGround());
    const walked = character.pos();
    try testing.expect(walked[0] > 1.0);
    try testing.expectApproxEqAbs(@as(f32, 0.8), walked[1], 0.15);

    // Jump: leaves the ground, then lands back on the floor.
    character.setVelocity(.{ 0, 5, 0 });
    var airborne = false;
    i = 0;
    while (i < 240) : (i += 1) {
        character.update(dt);
        try world.step(dt);
        if (character.groundState() == .in_air) airborne = true;
        if (airborne and character.isOnGround()) break;
    }
    try testing.expect(airborne);
    const landed = character.pos();
    try testing.expectApproxEqAbs(@as(f32, 0.8), landed[1], 0.15);
    try testing.expectApproxEqAbs(@as(f32, 0.0), landed[2], 0.01);

    // Teardown keeps the sync true; the character has no rigid body.
    try testing.expectEqual(@as(u32, 1), world.physics.getNumBodies());
    world.syncCharacters(&store);
    try testing.expectApproxEqAbs(landed[1], store.transform(character.entity).?.pos[1], 0.001);
}

test "overlap sphere finds bodies and characters by bounds" {
    try init(testing.allocator);
    defer deinit();

    var store = ecs.Store.init(testing.allocator);
    defer store.deinit();

    const world = try World.create(testing.allocator, 1024);
    defer world.destroy();
    world.setGravity(.{ 0, -9.81, 0 });

    const origin = try store.intern("test");
    const floor = try world.spawnLinked(&store, origin, .{
        .shape = .{ .box = .{ 15, 0.5, 15 } },
        .pos = .{ 0, -0.5, 0 },
        .motion = .static,
        .restitution = 0,
    });
    const crate = try world.spawnLinked(&store, origin, .{
        .shape = .{ .box = .{ 0.5, 0.5, 0.5 } },
        .pos = .{ 3, 0.5, 0 },
        .mass = 4,
        .restitution = 0,
    });
    const character = try world.spawnCharacter(&store, origin, .{
        .half_height = 0.5,
        .radius = 0.3,
        .pos = .{ -3, 0.8, 0 },
    });
    defer character.destroy();

    var hits: std.ArrayListUnmanaged(ecs.Entity) = .empty;
    defer hits.deinit(testing.allocator);

    // Whole arena: floor, crate and character all reach the region.
    try world.overlapSphere(.{ 0, 1.0, 0 }, 5, &hits, testing.allocator);
    try testing.expectEqual(@as(usize, 3), hits.items.len);

    // The crate only.
    hits.clearRetainingCapacity();
    try world.overlapSphere(.{ 3, 0.5, 0 }, 0.2, &hits, testing.allocator);
    try testing.expectEqual(@as(usize, 1), hits.items.len);
    try testing.expectEqual(crate.entity, hits.items[0]);

    // The character only (sphere at capsule height).
    hits.clearRetainingCapacity();
    try world.overlapSphere(.{ -3, 0.9, 0 }, 0.4, &hits, testing.allocator);
    try testing.expectEqual(@as(usize, 1), hits.items.len);
    try testing.expectEqual(character.entity, hits.items[0]);

    // High above: nothing (the floor slab is thin).
    hits.clearRetainingCapacity();
    try world.overlapSphere(.{ 0, 6.0, 0 }, 1.5, &hits, testing.allocator);
    try testing.expectEqual(@as(usize, 0), hits.items.len);

    // After the crate is removed it stops reporting.
    world.removeBody(floor.body);
    hits.clearRetainingCapacity();
    try world.overlapSphere(.{ 0, 1.0, 0 }, 5, &hits, testing.allocator);
    try testing.expectEqual(@as(usize, 2), hits.items.len);
}

test "raycast hits floor, sphere normal, misses upward" {
    try init(testing.allocator);
    defer deinit();

    var store = ecs.Store.init(testing.allocator);
    defer store.deinit();

    const world = try World.create(testing.allocator, 1024);
    defer world.destroy();

    const floor = try world.addBody(.{
        .shape = .{ .box = .{ 15, 0.5, 15 } },
        .pos = .{ 0, -0.5, 0 },
        .motion = .static,
        .restitution = 0,
    });
    const sphere = try world.addBody(.{
        .shape = .{ .sphere = 1 },
        .pos = .{ 2, 3, 0 },
    });

    // Straight down: first hit is the sphere top, normal +Y.
    const hit = world.raycast(.{ 2, 10, 0 }, .{ 2, -10, 0 }).?;
    try testing.expectEqual(sphere, hit.body);
    try testing.expectApproxEqAbs(@as(f32, 4.0), hit.pos[1], 0.001);
    try testing.expectApproxEqAbs(@as(f32, 2.0), hit.pos[0], 0.001);
    try testing.expectApproxEqAbs(@as(f32, 1.0), hit.normal[1], 0.001);
    try testing.expectApproxEqAbs(@as(f32, 0.0), hit.normal[0], 0.001);
    try testing.expectApproxEqAbs(@as(f32, 0.3), hit.fraction, 0.001);

    // Past the sphere down the same line: the floor, hit at y = 0,
    // body-origin == COM for a box at identity rotation.
    const floor_hit = world.raycast(.{ -2, 10, 0 }, .{ -2, -10, 0 }).?;
    try testing.expectEqual(floor, floor_hit.body);
    try testing.expectApproxEqAbs(@as(f32, 0.0), floor_hit.pos[1], 0.001);
    try testing.expectApproxEqAbs(@as(f32, 1.0), floor_hit.normal[1], 0.001);

    try testing.expect(world.raycast(.{ 2, 5, 0 }, .{ 2, 20, 0 }) == null);
}
