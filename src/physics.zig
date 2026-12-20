const std = @import("std");
const zphy = @import("zjolt");
const ecs = @import("ecs.zig");

// Jolt wiring behind one seam. Single-threaded
// (num_threads = 0, jobs run on the calling thread) for determinism and
// to keep the wasm target free of pthreads; Jolt's no-thread path
// executes jobs via barrier Wait().
//
// Layer model: 8 gameplay collision layers with per-body masks; the
// motion class (non-moving vs moving) rides the low object-layer bit.
// Non-moving collides with moving only, matching the original
// Hello World two-layer setup for bodies on layer 0 with a full mask.
//
// Entity<->body sync: bodies created through spawnLinked carry an ECS
// entity; sync() writes body transforms back into the store every step
// or frame. The renderer reads the store, never the physics system.

// Collision layers: 8 gameplay layers (0..7) with a per-body 8-bit
// mask of layers it collides with. Jolt's object layer packs the mask
// in the high byte, the layer id in bits 1..3 and the moving flag in
// bit 0; the broad phase layer mirrors the low byte (16 layers) so
// static-static pairs stay filtered without losing mask precision.
pub const collision_layer_count = 8;
pub const collision_layer_mask_all: u8 = 0xFF;
pub const broad_phase_layers_len = collision_layer_count * 2;

pub fn layerOf(layer: zphy.ObjectLayer) u8 {
    return @intCast((layer >> 1) & 0x7);
}

pub fn maskOf(layer: zphy.ObjectLayer) u8 {
    return @intCast((layer >> 8) & 0xFF);
}

fn movingOf(layer: zphy.ObjectLayer) bool {
    return (layer & 1) != 0;
}

fn encodeObjectLayer(layer: u8, mask: u8, motion: Motion) zphy.ObjectLayer {
    const moving: u16 = if (motion == .static) 0 else 1;
    return @intCast((@as(u16, mask) << 8) | (@as(u16, layer & 0x7) << 1) | moving);
}

pub const BroadphaseLayerInterface = extern struct {
    interface: zphy.BroadPhaseLayerInterface = .init(@This()),

    pub fn getNumBroadPhaseLayers(interface: *const zphy.BroadPhaseLayerInterface) callconv(.c) u32 {
        _ = interface;
        return broad_phase_layers_len;
    }

    pub fn getBroadPhaseLayer(
        interface: *const zphy.BroadPhaseLayerInterface,
        layer: zphy.ObjectLayer,
    ) callconv(.c) zphy.BroadPhaseLayer {
        _ = interface;
        return @intCast(layer & 0xFF);
    }
};

pub const ObjectVsBroadphaseFilter = extern struct {
    filter: zphy.ObjectVsBroadPhaseLayerFilter = .init(@This()),

    pub fn shouldCollide(
        _: *const zphy.ObjectVsBroadPhaseLayerFilter,
        layer1: zphy.ObjectLayer,
        layer2: zphy.BroadPhaseLayer,
    ) callconv(.c) bool {
        const mask = maskOf(layer1);
        const other_layer = @as(u8, @intCast((layer2 >> 1) & 0x7));
        if (!movingOf(layer1) and (layer2 & 1) == 0) return false;
        return ((mask >> @as(u3, @intCast(other_layer))) & 1) != 0;
    }
};

pub const ObjectLayerPairFilter = extern struct {
    filter: zphy.ObjectLayerPairFilter = .init(@This()),

    pub fn shouldCollide(
        _: *const zphy.ObjectLayerPairFilter,
        layer1: zphy.ObjectLayer,
        layer2: zphy.ObjectLayer,
    ) callconv(.c) bool {
        if (!movingOf(layer1) and !movingOf(layer2)) return false;
        const l1 = layerOf(layer1);
        const l2 = layerOf(layer2);
        if (((maskOf(layer1) >> @as(u3, @intCast(l2))) & 1) == 0) return false;
        if (((maskOf(layer2) >> @as(u3, @intCast(l1))) & 1) == 0) return false;
        return true;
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
    tapered_capsule: struct { half_height: f32, top_radius: f32, bottom_radius: f32 },
    convex_hull: []const f32, // flat xyz points
    mesh: struct { verts: []const f32, tris: []const u32 },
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
    layer: u8 = 0,
    mask: u8 = collision_layer_mask_all,
    sensor: bool = false,
};

fn positive(value: f32) bool {
    return std.math.isFinite(value) and value > 0;
}

fn makeShape(desc: Shape) !*zphy.Shape {
    const valid = switch (desc) {
        .box => |he| positive(he[0]) and positive(he[1]) and positive(he[2]),
        .sphere => |radius| positive(radius),
        .cylinder => |d| positive(d.half_height) and positive(d.radius),
        .capsule => |d| std.math.isFinite(d.half_height) and d.half_height >= 0 and positive(d.radius),
        .tapered_capsule => |d| std.math.isFinite(d.half_height) and d.half_height >= 0 and
            positive(d.top_radius) and positive(d.bottom_radius),
        .convex_hull => |points| points.len >= 12 and points.len % 3 == 0 and points.len / 3 <= 256,
        .mesh => |mesh| mesh.verts.len >= 9 and mesh.verts.len % 3 == 0 and mesh.verts.len / 3 <= std.math.maxInt(u32) and
            mesh.tris.len >= 3 and mesh.tris.len % 3 == 0 and mesh.tris.len <= std.math.maxInt(u32),
    };
    if (!valid) return error.InvalidShape;
    const settings = switch (desc) {
        .box => |he| (try zphy.BoxShapeSettings.create(he)).asShapeSettings(),
        .sphere => |r| (try zphy.SphereShapeSettings.create(r)).asShapeSettings(),
        .cylinder => |d| (try zphy.CylinderShapeSettings.create(d.half_height, d.radius)).asShapeSettings(),
        .capsule => |d| (try zphy.CapsuleShapeSettings.create(d.half_height, d.radius)).asShapeSettings(),
        .tapered_capsule => |d| (try zphy.TaperedCapsuleShapeSettings.create(d.half_height, d.top_radius, d.bottom_radius)).asShapeSettings(),
        .convex_hull => |points| blk: {
            for (points) |value| if (!std.math.isFinite(value)) return error.InvalidShape;
            const settings = zphy.ConvexHullShapeSettings.create(
                points.ptr,
                @intCast(points.len / 3),
                @sizeOf([3]f32),
            ) catch return error.InvalidShape;
            break :blk settings.asShapeSettings();
        },
        .mesh => |mesh| blk: {
            const vertex_count = mesh.verts.len / 3;
            for (mesh.verts) |value| if (!std.math.isFinite(value)) return error.InvalidShape;
            for (mesh.tris) |index| if (index >= vertex_count) return error.InvalidShape;
            const settings = try zphy.MeshShapeSettings.create(mesh.verts.ptr, @intCast(vertex_count), @sizeOf([3]f32), mesh.tris);
            settings.sanitize();
            break :blk settings.asShapeSettings();
        },
    };
    defer settings.release();
    return settings.createShape() catch error.InvalidShape;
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
    previous_pos: ?[3]f32 = null,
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
fn normalizeQuat(q: [4]f32) ?[4]f32 {
    var length_sq: f64 = 0;
    for (q) |component| {
        if (!std.math.isFinite(component)) return null;
        length_sq += @as(f64, component) * component;
    }
    if (!(length_sq > 0) or !std.math.isFinite(length_sq)) return null;
    const inverse: f32 = @floatCast(1.0 / @sqrt(length_sq));
    var out = q;
    for (&out) |*component| component.* *= inverse;
    return out;
}

pub const ContactKind = enum { added, removed };

pub const ContactEvent = struct {
    kind: ContactKind,
    a: ?ecs.Entity,
    b: ?ecs.Entity,
    sensor: bool,
    has_pose: bool,
    pos: [3]f32,
    normal: [3]f32,
};

const ActiveContact = struct {
    a: zphy.BodyId,
    b: zphy.BodyId,
    sensor: bool,
    pos: [3]f32,
    normal: [3]f32,
};

const max_contact_events = 2048;

const ContactCallbacks = struct {
    pub fn onContactValidate(
        _: *zphy.ContactListener,
        _: *const zphy.Body,
        _: *const zphy.Body,
        _: *const [3]f32,
        _: *const zphy.CollideShapeResult,
    ) callconv(.c) zphy.ValidateResult {
        return .accept_all_contacts;
    }

    pub fn onContactAdded(
        self: *zphy.ContactListener,
        body1: *const zphy.Body,
        body2: *const zphy.Body,
        manifold: *const zphy.ContactManifold,
        settings: *zphy.ContactSettings,
    ) callconv(.c) void {
        const world: *World = @fieldParentPtr("contact_listener", self);
        const base = manifold.base_offset;
        var pos = [3]f32{ base[0], base[1], base[2] };
        if (manifold.shape1_relative_contact.num_points > 0) {
            const point = manifold.shape1_relative_contact.points[0];
            pos[0] += point[0];
            pos[1] += point[1];
            pos[2] += point[2];
        }
        const normal = [3]f32{ manifold.normal[0], manifold.normal[1], manifold.normal[2] };
        const a = body1.id;
        const b = body2.id;
        world.pushContactEvent(.{
            .kind = .added,
            .a = world.entityOfBody(a),
            .b = world.entityOfBody(b),
            .sensor = settings.is_sensor,
            .has_pose = true,
            .pos = pos,
            .normal = normal,
        });
        world.rememberContact(a, b, settings.is_sensor, pos, normal);
    }

    pub fn onContactPersisted(
        _: *zphy.ContactListener,
        _: *const zphy.Body,
        _: *const zphy.Body,
        _: *const zphy.ContactManifold,
        _: *zphy.ContactSettings,
    ) callconv(.c) void {}

    pub fn onContactRemoved(
        self: *zphy.ContactListener,
        pair: *const zphy.SubShapeIdPair,
    ) callconv(.c) void {
        const world: *World = @fieldParentPtr("contact_listener", self);
        const a = pair.first.body_id;
        const b = pair.second.body_id;
        var sensor = false;
        var pos = [3]f32{ 0, 0, 0 };
        var normal = [3]f32{ 0, 1, 0 };
        var has_pose = false;
        for (world.active_contacts.items, 0..) |active, i| {
            if ((active.a == a and active.b == b) or (active.a == b and active.b == a)) {
                sensor = active.sensor;
                pos = active.pos;
                normal = active.normal;
                has_pose = true;
                _ = world.active_contacts.swapRemove(i);
                break;
            }
        }
        world.pushContactEvent(.{
            .kind = .removed,
            .a = world.entityOfBody(a),
            .b = world.entityOfBody(b),
            .sensor = sensor,
            .has_pose = has_pose,
            .pos = pos,
            .normal = normal,
        });
    }
};

pub const QueryOpts = struct {
    layer_mask: u8 = collision_layer_mask_all,
    ignore: ?zphy.BodyId = null,
    skip_sensors: bool = false,
};

pub const ShapeCastHit = struct {
    body: zphy.BodyId,
    pos: [3]f32,
    normal: [3]f32,
    fraction: f32,
};

pub const JointKind = enum { fixed, point, hinge, slider, distance, cone };

pub const JointDesc = struct {
    kind: JointKind,
    a: zphy.BodyId,
    b: ?zphy.BodyId = null,
    local_space: bool = false,
    auto_detect: bool = false,
    point_a: [3]f32 = .{ 0, 0, 0 },
    point_b: [3]f32 = .{ 0, 0, 0 },
    axis_a: [3]f32 = .{ 0, 1, 0 },
    axis_b: [3]f32 = .{ 0, 1, 0 },
    normal_a: [3]f32 = .{ 1, 0, 0 },
    normal_b: [3]f32 = .{ 1, 0, 0 },
    twist_a: [3]f32 = .{ 0, 1, 0 },
    twist_b: [3]f32 = .{ 0, 1, 0 },
    has_limits: bool = false,
    limit_min: f32 = 0,
    limit_max: f32 = 0,
    friction: f32 = 0,
    min_distance: f32 = -1,
    max_distance: f32 = -1,
    half_cone_angle: f32 = 0,
};

const Joint = struct {
    id: u32,
    constraint: *zphy.Constraint,
    a: zphy.BodyId,
    b: ?zphy.BodyId,
};

pub const World = struct {
    allocator: std.mem.Allocator,
    physics: *zphy.PhysicsSystem,
    body_iface: *zphy.BodyInterface,
    layer_interface: BroadphaseLayerInterface,
    vs_broadphase: ObjectVsBroadphaseFilter,
    layer_pair: ObjectLayerPairFilter,
    links: std.ArrayListUnmanaged(Link) = .empty,
    characters: std.ArrayListUnmanaged(*Character) = .empty,
    contact_listener: zphy.ContactListener,
    events: std.ArrayListUnmanaged(ContactEvent) = .empty,
    active_contacts: std.ArrayListUnmanaged(ActiveContact) = .empty,
    joints: std.ArrayListUnmanaged(Joint) = .empty,
    next_joint_id: u32 = 1,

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
            .contact_listener = zphy.ContactListener.init(ContactCallbacks),
        };
        self.physics = try zphy.PhysicsSystem.create(
            @ptrCast(&self.layer_interface),
            @ptrCast(&self.vs_broadphase),
            @ptrCast(&self.layer_pair),
            .{ .max_bodies = max_bodies },
        );
        self.body_iface = @constCast(self.physics.getBodyInterface());
        self.physics.setContactListener(@ptrCast(&self.contact_listener));
        return self;
    }

    pub fn destroy(self: *World) void {
        const allocator = self.allocator;
        for (self.joints.items) |joint| {
            self.physics.removeConstraint(joint.constraint);
            joint.constraint.release();
        }
        self.joints.deinit(allocator);
        for (self.characters.items) |character| {
            character.impl.destroy();
            allocator.destroy(character);
        }
        self.characters.deinit(allocator);
        self.physics.destroy();
        self.links.deinit(allocator);
        self.events.deinit(allocator);
        self.active_contacts.deinit(allocator);
        allocator.destroy(self);
    }

    fn pushContactEvent(self: *World, event: ContactEvent) void {
        if (self.events.items.len >= max_contact_events) return;
        self.events.append(self.allocator, event) catch {};
    }

    fn rememberContact(self: *World, a: zphy.BodyId, b: zphy.BodyId, sensor: bool, pos: [3]f32, normal: [3]f32) void {
        for (self.active_contacts.items) |*active| {
            if ((active.a == a and active.b == b) or (active.a == b and active.b == a)) {
                active.sensor = sensor;
                active.pos = pos;
                active.normal = normal;
                return;
            }
        }
        self.active_contacts.append(self.allocator, .{ .a = a, .b = b, .sensor = sensor, .pos = pos, .normal = normal }) catch {};
    }

    pub fn takeContactEvents(self: *World) []ContactEvent {
        return self.events.items;
    }

    pub fn clearContactEvents(self: *World) void {
        self.events.clearRetainingCapacity();
    }

    pub fn setGravity(self: *World, gravity: [3]f32) void {
        self.physics.setGravity(gravity);
    }

    pub fn addBody(self: *World, desc: BodyDesc) !zphy.BodyId {
        if (desc.shape == .mesh and desc.motion != .static) return error.InvalidShape;
        for (desc.pos) |coordinate| if (!std.math.isFinite(coordinate)) return error.InvalidBody;
        if (desc.layer >= collision_layer_count) return error.InvalidBody;
        var rotation_length_sq: f64 = 0;
        for (desc.rot) |component| rotation_length_sq += @as(f64, component) * component;
        if (!std.math.isFinite(rotation_length_sq) or rotation_length_sq <= 0) return error.InvalidBody;
        const rotation_length = @sqrt(rotation_length_sq);
        const shape = try makeShape(desc.shape);
        defer shape.release();
        var settings = zphy.BodyCreationSettings{};
        settings.shape = shape;
        settings.position = .{ desc.pos[0], desc.pos[1], desc.pos[2], 0 };
        settings.motion_type = desc.motion;
        settings.object_layer = encodeObjectLayer(desc.layer, desc.mask, desc.motion);
        settings.is_sensor = desc.sensor;
        settings.friction = desc.friction;
        settings.restitution = desc.restitution;
        settings.angular_damping = desc.angular_damping;
        for (desc.rot, 0..) |component, i| settings.rotation[i] = @floatCast(component / rotation_length);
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
        self.removeJointsForBody(body);
        self.body_iface.removeAndDestroyBody(body);
        var i: usize = self.active_contacts.items.len;
        while (i > 0) {
            i -= 1;
            const active = self.active_contacts.items[i];
            if (active.a == body or active.b == body) _ = self.active_contacts.swapRemove(i);
        }
        for (self.links.items, 0..) |link, j| {
            if (link.body == body) {
                _ = self.links.swapRemove(j);
                break;
            }
        }
    }

    pub fn removeJointsForBody(self: *World, body: zphy.BodyId) void {
        var i: usize = self.joints.items.len;
        while (i > 0) {
            i -= 1;
            const joint = self.joints.items[i];
            if (joint.a == body or (joint.b != null and joint.b.? == body)) {
                self.physics.removeConstraint(joint.constraint);
                joint.constraint.release();
                self.body_iface.activate(joint.a);
                if (joint.b) |b| self.body_iface.activate(b);
                _ = self.joints.swapRemove(i);
            }
        }
    }

    pub fn jointCount(self: *const World) usize {
        return self.joints.items.len;
    }

    pub fn addJoint(self: *World, desc: JointDesc) !u32 {
        for ([_][3]f32{ desc.point_a, desc.point_b, desc.axis_a, desc.axis_b, desc.normal_a, desc.normal_b, desc.twist_a, desc.twist_b }) |vector| {
            for (vector) |value| if (!std.math.isFinite(value)) return error.InvalidJoint;
        }
        if (!std.math.isFinite(desc.friction) or !std.math.isFinite(desc.half_cone_angle) or
            !std.math.isFinite(desc.limit_min) or !std.math.isFinite(desc.limit_max) or
            !std.math.isFinite(desc.min_distance) or !std.math.isFinite(desc.max_distance))
            return error.InvalidJoint;
        const axis_vectors = [_][3]f32{ desc.axis_a, desc.axis_b, desc.normal_a, desc.normal_b, desc.twist_a, desc.twist_b };
        for (axis_vectors) |vector| {
            const len = vector[0] * vector[0] + vector[1] * vector[1] + vector[2] * vector[2];
            if (!(len > 1e-12)) return error.InvalidJoint;
        }
        var lock_a: zphy.BodyLockWrite = .{};
        zphy.BodyLockWrite.lock(&lock_a, self.physics.getBodyLockInterface(), desc.a);
        defer zphy.BodyLockWrite.unlock(&lock_a);
        const body_a = lock_a.body orelse return error.InvalidBody;
        if (desc.b) |b_id| {
            if (b_id == desc.a) return self.finishJoint(desc, body_a, body_a);
            var lock_b: zphy.BodyLockWrite = .{};
            zphy.BodyLockWrite.lock(&lock_b, self.physics.getBodyLockInterface(), b_id);
            defer zphy.BodyLockWrite.unlock(&lock_b);
            const body_b = lock_b.body orelse return error.InvalidBody;
            return self.finishJoint(desc, body_a, body_b);
        }
        return self.finishJoint(desc, body_a, zphy.Body.getFixedToWorld());
    }

    fn finishJoint(self: *World, desc: JointDesc, body_a: *zphy.Body, body_b: *zphy.Body) !u32 {
        const space: c_int = if (desc.local_space) 1 else 0;
        const constraint: ?*zphy.Constraint = switch (desc.kind) {
            .fixed => zphy.fabula_ext.Fabula_CreateFixedJoint(
                body_a,
                body_b,
                space,
                @intFromBool(desc.auto_detect),
                &desc.point_a,
                &desc.point_b,
            ),
            .point => zphy.fabula_ext.Fabula_CreatePointJoint(body_a, body_b, space, &desc.point_a, &desc.point_b),
            .hinge => zphy.fabula_ext.Fabula_CreateHingeJoint(
                body_a,
                body_b,
                space,
                &desc.point_a,
                &desc.point_b,
                &desc.axis_a,
                &desc.axis_b,
                &desc.normal_a,
                &desc.normal_b,
                desc.limit_min,
                desc.limit_max,
                desc.friction,
            ),
            .slider => zphy.fabula_ext.Fabula_CreateSliderJoint(
                body_a,
                body_b,
                space,
                @intFromBool(desc.auto_detect),
                &desc.point_a,
                &desc.point_b,
                &desc.axis_a,
                &desc.axis_b,
                &desc.normal_a,
                &desc.normal_b,
                @intFromBool(desc.has_limits),
                desc.limit_min,
                desc.limit_max,
                desc.friction,
            ),
            .distance => zphy.fabula_ext.Fabula_CreateDistanceJoint(
                body_a,
                body_b,
                space,
                &desc.point_a,
                &desc.point_b,
                desc.min_distance,
                desc.max_distance,
            ),
            .cone => zphy.fabula_ext.Fabula_CreateConeJoint(
                body_a,
                body_b,
                space,
                &desc.point_a,
                &desc.point_b,
                &desc.twist_a,
                &desc.twist_b,
                desc.half_cone_angle,
            ),
        };
        const created = constraint orelse return error.JointCreationFailed;
        errdefer created.release();
        try self.joints.ensureUnusedCapacity(self.allocator, 1);
        if (self.next_joint_id == std.math.maxInt(u32)) return error.JointCreationFailed;
        const id = self.next_joint_id;
        self.physics.addConstraint(created);
        self.joints.appendAssumeCapacity(.{ .id = id, .constraint = created, .a = desc.a, .b = desc.b });
        self.next_joint_id += 1;
        return id;
    }

    pub fn removeJoint(self: *World, id: u32) bool {
        for (self.joints.items, 0..) |joint, i| {
            if (joint.id != id) continue;
            self.physics.removeConstraint(joint.constraint);
            joint.constraint.release();
            self.body_iface.activate(joint.a);
            if (joint.b) |b| self.body_iface.activate(b);
            _ = self.joints.swapRemove(i);
            return true;
        }
        return false;
    }

    // Spawns an entity and a rigid body linked to it. The entity holds
    // an identity transform; sync() keeps it true while the body moves.
    pub fn spawnLinked(
        self: *World,
        store: *ecs.Store,
        origin: ecs.Origin,
        desc: BodyDesc,
    ) !Link {
        try self.links.ensureUnusedCapacity(self.allocator, 1);
        const body = try self.addBody(desc);
        errdefer self.removeBody(body);
        const entity = try store.spawn(origin);
        store.transform(entity).?.pos = desc.pos;
        const link = Link{
            .body = body,
            .entity = entity,
            .previous_pos = if (desc.motion == .static) null else desc.pos,
        };
        self.links.appendAssumeCapacity(link);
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
        for (desc.pos) |coordinate| if (!std.math.isFinite(coordinate)) return error.InvalidCharacter;
        if (desc.layer >= collision_layer_count) return error.InvalidCharacter;
        try self.characters.ensureUnusedCapacity(self.allocator, 1);
        const character = try self.allocator.create(Character);
        errdefer self.allocator.destroy(character);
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
        character.* = .{ .world = self, .entity = entity, .impl = impl, .previous_pos = desc.pos, .layer = desc.layer, .mask = desc.mask };
        self.characters.appendAssumeCapacity(character);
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
    pub fn syncCharacters(self: *World, store: *ecs.Store, alpha: f32) void {
        for (self.characters.items) |character| character.syncEntity(store, alpha);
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
        for (self.links.items) |*link| {
            if (link.body != body) continue;
            if (link.previous_pos != null) link.previous_pos = pos;
            break;
        }
    }

    pub fn setBodyRot(self: *World, body: zphy.BodyId, rot: [4]f32) void {
        const normalized = normalizeQuat(rot) orelse return;
        self.body_iface.setRotation(body, normalized, .activate);
    }

    pub fn setBodyLayer(self: *World, body: zphy.BodyId, layer: u8, mask: ?u8) void {
        if (layer >= collision_layer_count) return;
        const motion = self.body_iface.getMotionType(body);
        const current = self.body_iface.getObjectLayer(body);
        const final_mask = mask orelse maskOf(current);
        self.body_iface.setObjectLayer(body, encodeObjectLayer(layer, final_mask, motion));
    }

    pub fn step(self: *World, dt: f32) !void {
        for (self.links.items) |*link| {
            if (link.previous_pos != null) link.previous_pos = self.posOf(link.body);
        }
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
        return self.raycastFiltered(from, to, .{});
    }

    pub fn raycastFiltered(self: *World, from: [3]f32, to: [3]f32, opts: QueryOpts) ?RaycastHit {
        var raw: zphy.fabula_ext.RayHit = undefined;
        const ignore_raw: u32 = if (opts.ignore) |id| @backingInt(id) else 0xFFFFFFFF;
        zphy.fabula_ext.Fabula_CastRay(
            @ptrCast(self.physics.getNarrowPhaseQuery()),
            &from,
            &to,
            opts.layer_mask,
            ignore_raw,
            @intFromBool(opts.skip_sensors),
            &raw,
        );
        if (raw.hit == 0) return null;
        const body_id: zphy.BodyId = @fromBackingInt(@intCast(raw.body_index));
        var lock: zphy.BodyLockRead = .{};
        zphy.BodyLockRead.lock(&lock, self.physics.getBodyLockInterface(), body_id);
        defer zphy.BodyLockRead.unlock(&lock);
        var normal = [3]f32{ 0, 1, 0 };
        if (lock.body) |body| {
            const com: [3]f32 = .{ body.position[0], body.position[1], body.position[2] };
            const local = quatRotateInv(
                body.rotation,
                .{ raw.pos[0] - com[0], raw.pos[1] - com[1], raw.pos[2] - com[2] },
            );
            const sub_shape_id: zphy.SubShapeId = @fromBackingInt(@intCast(raw.sub_shape_id));
            normal = quatRotate(body.rotation, body.shape.getSurfaceNormal(sub_shape_id, local));
        }
        return .{ .body = body_id, .pos = raw.pos, .normal = normal, .fraction = raw.fraction };
    }

    pub fn castShape(
        self: *World,
        shape: Shape,
        from: [3]f32,
        to: [3]f32,
        rot: [4]f32,
        opts: QueryOpts,
    ) !?ShapeCastHit {
        if (shape == .mesh) return error.InvalidShape;
        for ([_][3]f32{ from, to }) |vector| {
            for (vector) |value| if (!std.math.isFinite(value)) return error.InvalidShape;
        }
        const normalized = normalizeQuat(rot) orelse return error.InvalidShape;
        const created = try makeShape(shape);
        defer created.release();
        var raw: zphy.fabula_ext.ShapeCastHit = undefined;
        const ignore_raw: u32 = if (opts.ignore) |id| @backingInt(id) else 0xFFFFFFFF;
        zphy.fabula_ext.Fabula_CastShape(
            @ptrCast(self.physics.getNarrowPhaseQuery()),
            @ptrCast(created),
            &from,
            &normalized,
            &to,
            opts.layer_mask,
            ignore_raw,
            @intFromBool(opts.skip_sensors),
            &raw,
        );
        if (raw.hit == 0) return null;
        return .{
            .body = @fromBackingInt(@intCast(raw.body_index)),
            .pos = raw.pos,
            .normal = raw.normal,
            .fraction = raw.fraction,
        };
    }

    // Writes body transforms into the linked entities' transforms.
    pub fn sync(self: *World, store: *ecs.Store) void {
        self.syncInterpolated(store, 1, false);
    }

    pub fn syncInterpolated(self: *World, store: *ecs.Store, alpha: f32, reset: bool) void {
        for (self.links.items) |*link| {
            const transform = store.transform(link.entity) orelse continue;
            transform.pos = self.posOf(link.body);
            transform.rot = self.rotOf(link.body);
            if (link.previous_pos != null) {
                if (reset) link.previous_pos = transform.pos;
                transform.render_pos = lerpPos(link.previous_pos.?, transform.pos, alpha);
            }
        }
    }

    pub fn linkCount(self: *const World) usize {
        return self.links.items.len;
    }
};

fn lerpPos(previous: [3]f32, current: [3]f32, alpha: f32) [3]f32 {
    var result: [3]f32 = undefined;
    for (&result, previous, current) |*axis, prev, curr| axis.* = prev + (curr - prev) * alpha;
    return result;
}

pub const CharacterDesc = struct {
    half_height: f32, // cylinder part of the capsule
    radius: f32,
    pos: [3]f32 = .{ 0, 0, 0 }, // capsule center; feet at pos.y - (half_height + radius)
    max_slope_deg: f32 = 50,
    mass: f32 = 70,
    max_strength: f32 = 100,
    layer: u8 = 0,
    mask: u8 = collision_layer_mask_all,
};

var active_character_layer: u8 = 0;
var active_character_mask: u8 = collision_layer_mask_all;

const CharacterObjectFilter = struct {
    pub fn shouldCollide(_: *const zphy.ObjectLayerFilter, layer: zphy.ObjectLayer) callconv(.c) bool {
        const other_layer = layerOf(layer);
        if (((active_character_mask >> @as(u3, @intCast(other_layer))) & 1) == 0) return false;
        return ((maskOf(layer) >> @as(u3, @intCast(active_character_layer))) & 1) != 0;
    }
};

const SensorBodyFilter = struct {
    pub fn shouldCollide(_: *const zphy.BodyFilter, _: *const zphy.BodyId) callconv(.c) bool {
        return true;
    }

    pub fn shouldCollideLocked(_: *const zphy.BodyFilter, body: *const zphy.Body) callconv(.c) bool {
        return !zphy.Body.isSensor(body);
    }
};

const character_object_filter = zphy.ObjectLayerFilter.init(CharacterObjectFilter);
const character_body_filter = zphy.BodyFilter.init(SensorBodyFilter);

/// CharacterVirtual wrapper: kinematic movement with capsule shape,
/// ground state and velocity; no rigid body in the world. `update`
/// does the per-step movement pass against the current broadphase.
pub const Character = struct {
    world: *World,
    entity: ecs.Entity,
    impl: *zphy.CharacterVirtual,
    previous_pos: [3]f32,
    layer: u8 = 0,
    mask: u8 = collision_layer_mask_all,

    pub fn destroy(self: *Character) void {
        self.world.removeCharacter(self);
    }

    pub fn update(self: *Character, dt: f32) void {
        self.previous_pos = self.pos();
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
        active_character_layer = self.layer;
        active_character_mask = self.mask;
        self.impl.update(dt, g, .{
            .object_layer_filter = &character_object_filter,
            .body_filter = &character_body_filter,
        });
    }

    pub fn pos(self: *const Character) [3]f32 {
        return self.impl.getPosition();
    }

    pub fn setPos(self: *Character, p: [3]f32) void {
        self.impl.setPosition(p);
        self.previous_pos = p;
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

    pub fn syncEntity(self: *const Character, store: *ecs.Store, alpha: f32) void {
        const t = store.transform(self.entity) orelse return;
        t.pos = self.pos();
        t.render_pos = lerpPos(self.previous_pos, t.pos, alpha);
    }
};

// --- tests ---

const testing = std.testing;

test "layer filters" {
    const bpi = BroadphaseLayerInterface{};
    try testing.expectEqual(broad_phase_layers_len, BroadphaseLayerInterface.getNumBroadPhaseLayers(&bpi.interface));
    const moving_default = encodeObjectLayer(0, collision_layer_mask_all, .dynamic);
    const static_default = encodeObjectLayer(0, collision_layer_mask_all, .static);
    try testing.expectEqual(@as(u8, 0), layerOf(moving_default));
    try testing.expectEqual(collision_layer_mask_all, maskOf(moving_default));
    try testing.expectEqual(@as(zphy.BroadPhaseLayer, 1), BroadphaseLayerInterface.getBroadPhaseLayer(&bpi.interface, moving_default));
    try testing.expectEqual(@as(zphy.BroadPhaseLayer, 0), BroadphaseLayerInterface.getBroadPhaseLayer(&bpi.interface, static_default));

    const vbp = ObjectVsBroadphaseFilter{};
    try testing.expect(ObjectVsBroadphaseFilter.shouldCollide(&vbp.filter, moving_default, @intCast(static_default & 0xFF)));
    try testing.expect(ObjectVsBroadphaseFilter.shouldCollide(&vbp.filter, moving_default, @intCast(moving_default & 0xFF)));
    try testing.expect(!ObjectVsBroadphaseFilter.shouldCollide(&vbp.filter, static_default, @intCast(static_default & 0xFF)));

    const pair = ObjectLayerPairFilter{};
    try testing.expect(ObjectLayerPairFilter.shouldCollide(&pair.filter, moving_default, moving_default));
    try testing.expect(ObjectLayerPairFilter.shouldCollide(&pair.filter, moving_default, static_default));
    try testing.expect(!ObjectLayerPairFilter.shouldCollide(&pair.filter, static_default, static_default));
    try testing.expect(ObjectLayerPairFilter.shouldCollide(&pair.filter, static_default, moving_default));

    // Per-body masks must agree in both directions.
    const layer1_masks_2 = encodeObjectLayer(1, 1 << 2, .dynamic);
    const layer2_masks_1 = encodeObjectLayer(2, 1 << 1, .dynamic);
    const layer2_mask_none = encodeObjectLayer(2, 0, .dynamic);
    try testing.expect(ObjectLayerPairFilter.shouldCollide(&pair.filter, layer1_masks_2, layer2_masks_1));
    try testing.expect(!ObjectLayerPairFilter.shouldCollide(&pair.filter, layer1_masks_2, layer2_mask_none));
    // Static bodies are always filtered against each other, even with masks.
    try testing.expect(!ObjectLayerPairFilter.shouldCollide(
        &pair.filter,
        encodeObjectLayer(1, collision_layer_mask_all, .static),
        encodeObjectLayer(2, collision_layer_mask_all, .static),
    ));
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
    world.syncCharacters(&store, 1);
    try testing.expectApproxEqAbs(landed[1], store.transform(character.entity).?.pos[1], 0.001);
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
