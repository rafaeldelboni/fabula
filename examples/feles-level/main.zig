const host = @import("host");

pub fn run() void {
    host.run(.{
        .title = "Feles Tales",
        .scripts = "examples/feles-level/scripts",
        .show_fps = true,
        .clear_color = .{ .r = 13, .g = 19, .b = 27, .a = 255 },
    }) catch @panic("feles-level: run failed");
}
