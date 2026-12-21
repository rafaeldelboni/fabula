const std = @import("std");

const animation_demo = @import("animation-demo/main.zig");
const asset_demo = @import("asset-demo/main.zig");
const audio_demo = @import("audio-demo/main.zig");
const batch_view = @import("batch-view/main.zig");
const effects_demo = @import("effects-demo/main.zig");
const feles_level = @import("feles-level/main.zig");
const first_person_maze = @import("first-person-maze/main.zig");
const gltf_view = @import("gltf-view/main.zig");
const hello_main = @import("hello-main/main.zig");
const input_demo = @import("input-demo/main.zig");
const nav_agents = @import("nav-agents/main.zig");
const nav_physics = @import("nav-physics/main.zig");
const physics_hooks = @import("physics-hooks/main.zig");
const physics_shapes = @import("physics-shapes/main.zig");
const robot_arena = @import("robot-arena/main.zig");
const save_demo = @import("save-demo/main.zig");
const shadow_boxes = @import("shadow-boxes/main.zig");
const shadowmap = @import("shadowmap/main.zig");
const time_demo = @import("time-demo/main.zig");
const ui_demo = @import("ui-demo/main.zig");

const Entry = struct {
    name: []const u8,
    run: *const fn () void,
};

const entries = [_]Entry{
    .{ .name = "animation-demo", .run = animation_demo.run },
    .{ .name = "asset-demo", .run = asset_demo.run },
    .{ .name = "audio-demo", .run = audio_demo.run },
    .{ .name = "batch-view", .run = batch_view.run },
    .{ .name = "effects-demo", .run = effects_demo.run },
    .{ .name = "feles-level", .run = feles_level.run },
    .{ .name = "first-person-maze", .run = first_person_maze.run },
    .{ .name = "gltf-view", .run = gltf_view.run },
    .{ .name = "hello-main", .run = hello_main.run },
    .{ .name = "input-demo", .run = input_demo.run },
    .{ .name = "nav-agents", .run = nav_agents.run },
    .{ .name = "nav-physics", .run = nav_physics.run },
    .{ .name = "physics-hooks", .run = physics_hooks.run },
    .{ .name = "physics-shapes", .run = physics_shapes.run },
    .{ .name = "robot-arena", .run = robot_arena.run },
    .{ .name = "save-demo", .run = save_demo.run },
    .{ .name = "shadow-boxes", .run = shadow_boxes.run },
    .{ .name = "shadowmap", .run = shadowmap.run },
    .{ .name = "time-demo", .run = time_demo.run },
    .{ .name = "ui-demo", .run = ui_demo.run },
};

pub fn run(name: []const u8) bool {
    for (entries) |entry| {
        if (std.mem.eql(u8, entry.name, name)) {
            entry.run();
            return true;
        }
    }
    return false;
}
