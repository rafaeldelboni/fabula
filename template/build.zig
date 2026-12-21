const std = @import("std");

// Pin glibc so Zig builds its own CRT (same fix the engine repo applies;
// see fabula build.zig).
const pinned_glibc = std.SemanticVersion{ .major = 2, .minor = 38, .patch = 0 };

fn resolveTarget(b: *std.Build) std.Build.ResolvedTarget {
    const target = b.standardTargetOptions(.{});
    if (target.query.abi == null and target.query.os_tag == null and target.query.cpu_arch == null) {
        if (b.graph.host.result.os.tag == .linux) {
            var query = target.query;
            query.abi = .gnu;
            query.glibc_version = pinned_glibc;
            return b.resolveTargetQuery(query);
        }
    }
    if (target.result.os.tag == .linux and target.result.abi.isGnu() and target.query.glibc_version == null) {
        var query = target.query;
        query.glibc_version = pinned_glibc;
        return b.resolveTargetQuery(query);
    }
    return target;
}

pub fn build(b: *std.Build) void {
    const zig_version = @import("builtin").zig_version;
    if (zig_version.major != 0 or zig_version.minor != 17) {
        std.debug.print("my-game requires Zig 0.17 (found {d}.{d}.{d})\n", .{
            zig_version.major,
            zig_version.minor,
            zig_version.patch,
        });
        std.process.exit(1);
    }

    const target = resolveTarget(b);
    const optimize = b.standardOptimizeOption(.{});
    const wasm_optimize = if (optimize == .debug and !b.user_input_options.contains("optimize"))
        .safe
    else
        optimize;

    // The netrepl server (+ the native hot-reload watcher) is dev
    // tooling: releases build with -Dnetrepl=false and compile zero
    // server code. Forwarded into the engine dependency.
    const netrepl = b.option(bool, "netrepl", "Include the netrepl server (dev tooling)") orelse true;
    const wasm_stack_size = b.option(u32, "wasm-stack-size", "Wasm stack size in bytes (default 1 MB)");

    // The engine dependency carries the engine + host modules and links
    // its vendored deps (janet, jolt, recast, raylib) itself.
    const fabula = b.dependency("fabula", .{
        .target = target,
        .optimize = optimize,
        .netrepl = netrepl,
    });

    const exe = b.addExecutable(.{
        .name = "my-game",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "host", .module = fabula.module("host") },
            },
        }),
    });
    const game_options = b.addOptions();
    game_options.addOptionPathDirectory("fbl_lib", fabula.path("scripts/lib"));
    exe.root_module.addOptions("game_options", game_options);
    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    const run_step = b.step("run", "Run the game");
    run_step.dependOn(&run_cmd.step);

    // The wasm bundle: the engine owns the wasm build + bundle
    // contracts (scripts/wasm-build + its bundle contract checks); this repo
    // carries no wasm tooling, only game content under scripts/. The
    // wasm netrepl is always off; --release also strips the script
    // hot-reload poller (a released page should not poll its sources).
    const wasm_step = b.step("wasm", "Build the wasm bundle (game + contracts)");
    const wasm_cmd = b.addSystemCommand(&.{"bash"});
    wasm_cmd.addFileArg(fabula.path("scripts/wasm-build"));
    wasm_cmd.addArgs(&.{ "--name", "my-game", "--optimize", @tagName(wasm_optimize) });
    // Remove unused features here to reduce the .wasm binary size.
    wasm_cmd.addArgs(&.{ "--features", "phys,nav" });
    if (!netrepl) {
        wasm_cmd.addArg("--release");
    }
    if (wasm_stack_size) |size| {
        wasm_cmd.addArgs(&.{ "--stack-size", b.fmt("{d}", .{size}) });
    }
    wasm_step.dependOn(&wasm_cmd.step);

    // Bootstrap Emscripten into the shared cache for machines with no
    // engine checkout (the emsdk is not packaged; Zig comes from PATH).
    const install_tools = b.step("install-tools", "Bootstrap emsdk (~/.cache/fabula/tools)");
    const install_tools_cmd = b.addSystemCommand(&.{"bash"});
    install_tools_cmd.addFileArg(fabula.path("scripts/install-tools"));
    install_tools.dependOn(&install_tools_cmd.step);
}
