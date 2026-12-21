const host = @import("host");

pub fn run() void {
    host.run(.{
        .title = "Fabula Asset Demo",
        .scripts = "examples/asset-demo/scripts",
        .width = 1100,
        .height = 720,
        .clear_color = .{ .r = 16, .g = 22, .b = 30, .a = 255 },
        .resizable = true,
    }) catch @panic("asset-demo: run failed");
}
