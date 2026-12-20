const host = @import("host");

pub fn run() void {
    host.run(.{
        .title = "Fabula Physics Hooks",
        .scripts = "examples/physics-hooks/scripts",
        .width = 1100,
        .height = 700,
        .clear_color = .{ .r = 14, .g = 22, .b = 30, .a = 255 },
    }) catch @panic("physics-hooks: run failed");
}
