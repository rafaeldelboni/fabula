// combat as a pure Janet script over the shared host harness: the
// arena, player controller, enemy waves, sensors/triggers, turret and
// score HUD all live in scripts/main.janet over fbl.<ns> cfuns. The
// Zig side is this one harness call.
const host = @import("host");

pub fn main() void {
    host.run(.{
        .title = "fabula combat (protocol proof)",
        .scripts = "examples/combat/scripts",
        .camera_dist = 40,
        // Left-click fires the beam; right-hold orbits the camera.
        .orbit_button = 1,
        // The pointer aims: keep it in the window (Linux lets the real
        // cursor escape and the window stops feeding positions).
        .cursor_locked = true,
    }) catch
        @panic("combat: run failed");
}

fn emscriptenMain(argc: c_int, argv: [*][*:0]u8) callconv(.c) c_int {
    _ = argc;
    _ = argv;
    main();
    return 0;
}

comptime {
    @export(&emscriptenMain, .{ .name = "__main_argc_argv" });
}
