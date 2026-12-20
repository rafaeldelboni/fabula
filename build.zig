const std = @import("std");

// Pin glibc so Zig builds its own CRT: host crt1.o (GCC 16 .sframe sections)
// breaks this toolchain's linker.
const pinned_glibc = std.SemanticVersion{ .major = 2, .minor = 38, .patch = 0 };

fn resolveTarget(b: *std.Build) std.Build.ResolvedTarget {
    const target = b.standardTargetOptions(.{});
    if (target.query.abi == null and target.query.os_tag == null and target.query.cpu_arch == null) {
        // Only fix up the implicit native Linux target.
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

const raylib_sources = [_][]const u8{
    "src/rcore.c",
    "src/rshapes.c",
    "src/rmodels.c",
    "src/rtextures.c",
    "src/rtext.c",
    "src/raudio.c",
};

const raylib_flags = [_][]const u8{
    "-std=c99",
    "-fno-strict-aliasing",
    "-DPLATFORM_DESKTOP",
    "-DPLATFORM_DESKTOP_GLFW",
    "-DGRAPHICS_API_OPENGL_33",
};

// GLFW's X11 build needs headers the host dev packages may not provide;
// vendor/x11-compat carries the Xcursor header (libXcursor 1.2.3), and
// vendor/x11-headers covers XInput2.h/shape.h/Xresource.h.

pub fn addRaylib(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.Optimize) *std.Build.Step.Compile {
    const module = b.createModule(.{
        .target = target,
        .optimize = optimize,
    });
    const lib = b.addLibrary(.{
        .name = "raylib",
        .linkage = .static,
        .root_module = module,
    });
    module.link_libc = true;
    module.addIncludePath(b.path("vendor/raylib/src"));
    module.addIncludePath(b.path("vendor/raylib/src/external/glfw/include"));
    const glfw = b.path("vendor/raylib/src/rglfw.c");
    switch (target.result.os.tag) {
        .linux => {
            const flags = raylib_flags ++ [_][]const u8{ "-D_GLFW_X11", "-D_FORTIFY_SOURCE=0" };
            module.addIncludePath(b.path("vendor/x11-compat"));
            module.addSystemIncludePath(b.path("vendor/x11-headers"));
            module.addCSourceFiles(.{ .root = b.path("vendor/raylib"), .files = &raylib_sources, .flags = &flags });
            module.addCSourceFile(.{ .file = glfw, .flags = &flags });
            for ([_][]const u8{ "GL", "X11", "m", "pthread", "dl" }) |name| module.linkSystemLibrary(name, .{});
        },
        .macos => {
            module.addCSourceFiles(.{ .root = b.path("vendor/raylib"), .files = &raylib_sources, .flags = &raylib_flags });
            module.addCSourceFile(.{ .file = b.path("src/rglfw_macos.m"), .flags = &raylib_flags });
            for ([_][]const u8{ "OpenGL", "Cocoa", "IOKit", "CoreAudio", "CoreVideo", "QuartzCore" }) |name| module.linkFramework(name, .{});
        },
        else => @panic("Fabula native builds support Linux and macOS"),
    }
    addNativeLinkPaths(module, target);
    return lib;
}

fn addNativeLinkPaths(module: *std.Build.Module, target: std.Build.ResolvedTarget) void {
    const b = module.owner;
    if (target.result.os.tag == .macos) {
        const sdk = std.zig.system.darwin.getSdk(b.allocator, b.graph.io, &target.result) orelse
            @panic("macOS SDK not found; install the Xcode Command Line Tools with xcode-select --install");
        module.addSystemIncludePath(.{ .cwd_relative = b.pathJoin(&.{ sdk, "usr/include" }) });
        module.addLibraryPath(.{ .cwd_relative = b.pathJoin(&.{ sdk, "usr/lib" }) });
        module.addSystemFrameworkPath(.{ .cwd_relative = b.pathJoin(&.{ sdk, "System/Library/Frameworks" }) });
        return;
    }
    // Pinned glibc needs explicit paths, including multiarch on Debian/Ubuntu.
    module.addLibraryPath(.{ .cwd_relative = "/usr/lib" });
    const extra_dirs = if (target.result.cpu.arch == .aarch64)
        [_][]const u8{ "/usr/lib/aarch64-linux-gnu", "/lib/aarch64-linux-gnu" }
    else
        [_][]const u8{ "/usr/lib/x86_64-linux-gnu", "/lib/x86_64-linux-gnu" };
    for (extra_dirs) |dir| {
        if (std.Io.Dir.accessAbsolute(b.graph.io, dir, .{})) |_| {
            module.addLibraryPath(.{ .cwd_relative = dir });
        } else |_| {}
    }
}

pub fn build(b: *std.Build) void {
    const target = resolveTarget(b);
    const optimize = b.standardOptimizeOption(.{});

    // Engine + host modules are published under fixed names: a
    // downstream game's build.zig reaches them through its
    // build.zig.zon dependency (dep.module("engine") / dep.module("host")),
    // the engine-as-lib shape from architecture.md "Distribution".
    const engine_mod = b.addModule("engine", .{
        .root_source_file = b.path("src/engine.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    // One raylib_h module instance for the whole build: a file may root
    // only one module per compilation, so duplicate instances collide.
    const raylib_h_mod = b.createModule(.{
        .root_source_file = b.path("src/raylib_h.zig"),
    });
    const raymath_h_mod = b.createModule(.{
        .root_source_file = b.path("src/raymath_h.zig"),
    });
    engine_mod.addImport("raylib_h", raylib_h_mod);
    engine_mod.addImport("raymath", raymath_h_mod);

    // Comptime feature switches: native builds carry phys+nav; the wasm
    // script compiles script-only bundles with them off so those bundles
    // stay jolt/zrecast archive-free.
    const features = b.addOptions();
    features.addOption(bool, "phys", true);
    features.addOption(bool, "nav", true);
    // NetREPL is dev tooling: game releases build with -Dnetrepl=false
    // and compile zero server code.
    features.addOption(bool, "netrepl", b.option(bool, "netrepl", "Include the netrepl server") orelse true);
    engine_mod.addOptions("features", features);

    // Janet as a static lib out of the engine module: scripts/wasm links
    // an emcc-compiled janet object onto the engine zig object for web
    // bundles instead of carrying the janet.c source through zig.
    const janet_lib = b.addLibrary(.{
        .name = "janet",
        .linkage = .static,
        .root_module = b.createModule(.{
            .target = target,
            .optimize = optimize,
            .link_libc = true,
        }),
    });
    janet_lib.root_module.addIncludePath(b.path("vendor/janet"));
    janet_lib.root_module.addCSourceFile(.{ .file = b.path("vendor/janet/janet.c"), .flags = &.{} });
    engine_mod.linkLibrary(janet_lib);

    const exe = b.addExecutable(.{
        .name = "fabula",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "engine", .module = engine_mod },
            },
        }),
    });
    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    const run_step = b.step("run", "Run the fabula engine");
    run_step.dependOn(&run_cmd.step);

    const test_step = b.step("test", "Run engine tests");
    const tests = b.addTest(.{ .root_module = engine_mod });
    test_step.dependOn(&b.addRunArtifact(tests).step);

    // Vendored C++/C deps must always compile: pull their artifacts and run
    // their own test suites as part of the engine test step.
    const zjolt_dep = b.dependency("zjolt", .{ .target = target, .optimize = optimize });
    _ = zjolt_dep.artifact("joltc");
    test_step.dependOn(&zjolt_dep.builder.top_level_steps.get("test").?.step);

    // The engine physics module compiles + its tests run with the
    // engine suite (drops a box onto a floor and checks entity<->body sync).
    engine_mod.addImport("zjolt", zjolt_dep.module("root"));
    engine_mod.linkLibrary(zjolt_dep.artifact("joltc"));
    engine_mod.addIncludePath(b.path("vendor/zjolt/libs"));
    engine_mod.addIncludePath(b.path("vendor/zjolt/libs/JoltC"));
    engine_mod.addCSourceFile(.{
        .file = b.path("src/jolt_ext.cpp"),
        .flags = &.{
            "-std=c++17",
            "-fno-exceptions",
            "-fno-access-control",
            "-fno-sanitize=undefined",
            "-DJPH_CROSS_PLATFORM_DETERMINISTIC",
        },
    });

    const zrecast_dep = b.dependency("zrecast", .{ .target = target, .optimize = optimize });
    _ = zrecast_dep.artifact("zrecast");
    test_step.dependOn(&zrecast_dep.builder.top_level_steps.get("test").?.step);

    // The engine nav module compiles + its tests run with the
    // engine suite (bakes a floor + wall level and paths around it).
    engine_mod.addImport("zrecast", zrecast_dep.module("zrecast"));
    engine_mod.linkLibrary(zrecast_dep.artifact("zrecast"));

    // Renderer gate: raylib renders a triangle in a native window.
    const raylib_lib = addRaylib(b, target, optimize);
    const render_shadow_h_mod = b.createModule(.{
        .root_source_file = b.path("src/render_shadow.zig"),
    });
    render_shadow_h_mod.addImport("raylib_h", raylib_h_mod);
    render_shadow_h_mod.addImport("raymath", raymath_h_mod);

    const triangle_mod = b.createModule(.{
        .root_source_file = b.path("examples/triangle/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    triangle_mod.addImport("raylib_h", raylib_h_mod);
    triangle_mod.linkLibrary(raylib_lib);
    // The system library path must also be set on linkers pulling the libs.
    addNativeLinkPaths(triangle_mod, target);
    const triangle_exe = b.addExecutable(.{
        .name = "fabula-triangle",
        .root_module = triangle_mod,
    });
    b.installArtifact(triangle_exe);

    const triangle_run = b.addRunArtifact(triangle_exe);
    const run_triangle_step = b.step("run-triangle", "Run the native triangle gate app");
    run_triangle_step.dependOn(&triangle_run.step);

    // The shared host harness links raylib while the
    // engine module itself stays raylib-free (keeps the test suite light).
    // An example's Zig is one host.run call.
    const host_mod = b.addModule("host", .{
        .root_source_file = b.path("src/host.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "engine", .module = engine_mod },
            .{ .name = "raylib_h", .module = raylib_h_mod },
        },
    });
    host_mod.linkLibrary(raylib_lib);
    addNativeLinkPaths(host_mod, target);

    // Native example executables share one launcher: the example
    // modules compile host + engine once instead of once per demo.
    const example_names = [_][]const u8{
        "animation-demo", "audio-demo",        "batch-view",  "effects-demo",
        "feles-level",    "first-person-maze", "gltf-view",   "hello-main",
        "input-demo",     "nav-agents",        "nav-physics", "physics-hooks",
        "physics-shapes", "robot-arena",       "save-demo",   "shadow-boxes",
        "shadowmap",      "time-demo",         "ui-demo",
    };
    const examples_mod = b.createModule(.{
        .root_source_file = b.path("examples/launcher.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "host", .module = host_mod },
            .{ .name = "engine", .module = engine_mod },
        },
    });
    const examples_exe = b.addExecutable(.{
        .name = "fabula-examples",
        .root_module = examples_mod,
    });
    b.installArtifact(examples_exe);
    for (example_names) |name| {
        const example_run = b.addRunArtifact(examples_exe);
        example_run.addArg(name);
        const example_step = b.step(
            b.fmt("run-{s}", .{name}),
            b.fmt("Run the native {s} example", .{name}),
        );
        example_step.dependOn(&example_run.step);
    }

    // Dev tool: regenerates the fbl editor stubs (scripts/lib/fbl/) from
    // the engine's bound cfuns. Native only; needs cwd = repo root.
    const gen_stubs_mod = b.createModule(.{
        .root_source_file = b.path("tools/gen-fbl-stubs/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "engine", .module = engine_mod }},
    });
    const gen_stubs_exe = b.addExecutable(.{
        .name = "fabula-gen-stubs",
        .root_module = gen_stubs_mod,
    });

    const gen_stubs_run = b.addRunArtifact(gen_stubs_exe);
    const gen_stubs_step = b.step("gen-stubs", "Regenerate the fbl editor stubs from the engine cfuns");
    gen_stubs_step.dependOn(&gen_stubs_run.step);
}
