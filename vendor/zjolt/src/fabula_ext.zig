const zphy = @import("zphysics.zig");

// Fabula local extension bindings (see vendor/UPSTREAM).

pub const RayHit = extern struct {
    hit: i32,
    body_index: u32,
    sub_shape_id: u32,
    fraction: f32,
    pos: [3]f32,
};

pub const ShapeCastHit = extern struct {
    hit: i32,
    body_index: u32,
    fraction: f32,
    pos: [3]f32,
    normal: [3]f32,
};

pub extern fn Fabula_CastRay(
    query: *const anyopaque,
    from: *const [3]f32,
    to: *const [3]f32,
    layer_mask: u16,
    ignore_body: u32,
    skip_sensors: c_int,
    out_hit: *RayHit,
) void;

pub extern fn Fabula_CastShape(
    query: *const anyopaque,
    shape: *const anyopaque,
    from: *const [3]f32,
    rot: *const [4]f32,
    to: *const [3]f32,
    layer_mask: u16,
    ignore_body: u32,
    skip_sensors: c_int,
    out_hit: *ShapeCastHit,
) void;

pub extern fn Fabula_CreateFixedJoint(
    body1: *zphy.Body,
    body2: *zphy.Body,
    space: c_int,
    auto_detect: c_int,
    point1: *const [3]f32,
    point2: *const [3]f32,
) ?*zphy.Constraint;

pub extern fn Fabula_CreatePointJoint(
    body1: *zphy.Body,
    body2: *zphy.Body,
    space: c_int,
    point1: *const [3]f32,
    point2: *const [3]f32,
) ?*zphy.Constraint;

pub extern fn Fabula_CreateHingeJoint(
    body1: *zphy.Body,
    body2: *zphy.Body,
    space: c_int,
    point1: *const [3]f32,
    point2: *const [3]f32,
    axis1: *const [3]f32,
    axis2: *const [3]f32,
    normal1: *const [3]f32,
    normal2: *const [3]f32,
    limit_min: f32,
    limit_max: f32,
    max_friction_torque: f32,
) ?*zphy.Constraint;

pub extern fn Fabula_CreateSliderJoint(
    body1: *zphy.Body,
    body2: *zphy.Body,
    space: c_int,
    auto_detect: c_int,
    point1: *const [3]f32,
    point2: *const [3]f32,
    axis1: *const [3]f32,
    axis2: *const [3]f32,
    normal1: *const [3]f32,
    normal2: *const [3]f32,
    has_limits: c_int,
    limit_min: f32,
    limit_max: f32,
    max_friction_force: f32,
) ?*zphy.Constraint;

pub extern fn Fabula_CreateDistanceJoint(
    body1: *zphy.Body,
    body2: *zphy.Body,
    space: c_int,
    point1: *const [3]f32,
    point2: *const [3]f32,
    min_distance: f32,
    max_distance: f32,
) ?*zphy.Constraint;

pub extern fn Fabula_CreateConeJoint(
    body1: *zphy.Body,
    body2: *zphy.Body,
    space: c_int,
    point1: *const [3]f32,
    point2: *const [3]f32,
    twist_axis1: *const [3]f32,
    twist_axis2: *const [3]f32,
    half_cone_angle: f32,
) ?*zphy.Constraint;
