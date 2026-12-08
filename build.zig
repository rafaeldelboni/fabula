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
    "src/rglfw.c",
};

// GLFW's X11 build needs headers the host dev packages may not provide;
// vendor/x11-compat carries the Xcursor header (libXcursor 1.2.3), and
// vendor/x11-headers covers XInput2.h/shape.h/Xresource.h.

pub fn addRaylib(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Step.Compile {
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
    module.addIncludePath(b.path("vendor/x11-compat"));
    module.addSystemIncludePath(b.path("vendor/x11-headers"));
    module.addCSourceFiles(.{
        .root = b.path("vendor/raylib"),
        .files = &raylib_sources,
        .flags = &.{
            "-std=c99",
            "-fno-strict-aliasing",
            "-DPLATFORM_DESKTOP",
            "-DPLATFORM_DESKTOP_GLFW",
            "-DGRAPHICS_API_OPENGL_33",
            "-D_GLFW_X11",
            "-D_FORTIFY_SOURCE=0",
        },
    });
    // Same set raylib's Makefile links on Linux desktop. The pinned
    // glibc target suppresses Zig's implicit host library paths, so
    // name them via addHostLibPath.
    module.linkSystemLibrary("GL", .{});
    module.linkSystemLibrary("X11", .{});
    addHostLibPath(module, target);
    return lib;
}

// Explicit library paths for the pinned-glibc native target. Also adds
// the distribution multiarch dir (Debian/Ubuntu), which /usr/lib alone
// misses; skipped when absent (e.g. Arch puts everything in /usr/lib).
fn addHostLibPath(module: *std.Build.Module, target: std.Build.ResolvedTarget) void {
    const b = module.owner;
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

    const engine_mod = b.createModule(.{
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
    addHostLibPath(triangle_mod, target);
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
    const host_mod = b.createModule(.{
        .root_source_file = b.path("src/host.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "engine", .module = engine_mod },
            .{ .name = "raylib_h", .module = raylib_h_mod },
        },
    });
    host_mod.linkLibrary(raylib_lib);
    addHostLibPath(host_mod, target);

    // Static geometry batching as a pure Janet
    // script over the shared harness: the script bakes
    // a 528-object level via fbl.render/bake! and draws the batched
    // entity; the setup hook feeds the script its FABULA_LIGHTS value.
    const batch_view_mod = b.createModule(.{
        .root_source_file = b.path("examples/batch-view/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "host", .module = host_mod },
            .{ .name = "engine", .module = engine_mod },
        },
    });
    const batch_view_exe = b.addExecutable(.{
        .name = "fabula-batch-view",
        .root_module = batch_view_mod,
    });
    b.installArtifact(batch_view_exe);

    const batch_view_run = b.addRunArtifact(batch_view_exe);
    const run_batch_view_step = b.step("run-batch-view", "Run the native batching demo");
    run_batch_view_step.dependOn(&batch_view_run.step);

    // gltf-view is a pure Janet script over the
    // shared host harness (mesh auto-draw + lit shader + shadow rig);
    // its Zig side is one host.run call.
    const gltf_view_mod = b.createModule(.{
        .root_source_file = b.path("examples/gltf-view/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "host", .module = host_mod }},
    });
    const gltf_view_exe = b.addExecutable(.{
        .name = "fabula-gltf-view",
        .root_module = gltf_view_mod,
    });
    b.installArtifact(gltf_view_exe);

    const gltf_view_run = b.addRunArtifact(gltf_view_exe);
    const run_gltf_view_step = b.step("run-gltf-view", "Run the native glTF viewer");
    run_gltf_view_step.dependOn(&gltf_view_run.step);

    // input-demo is a pure Janet script over the
    // shared host harness — one host.run call in Zig.
    const input_demo_mod = b.createModule(.{
        .root_source_file = b.path("examples/input-demo/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "host", .module = host_mod },
        },
    });
    const input_demo_exe = b.addExecutable(.{
        .name = "fabula-input-demo",
        .root_module = input_demo_mod,
    });
    b.installArtifact(input_demo_exe);

    const input_demo_run = b.addRunArtifact(input_demo_exe);
    const run_input_demo_step = b.step("run-input-demo", "Run the native input demo");
    run_input_demo_step.dependOn(&input_demo_run.step);

    const hello_main_mod = b.createModule(.{
        .root_source_file = b.path("examples/hello-main/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "host", .module = host_mod },
            .{ .name = "engine", .module = engine_mod },
        },
    });
    const hello_main_exe = b.addExecutable(.{
        .name = "fabula-hello-main",
        .root_module = hello_main_mod,
    });
    b.installArtifact(hello_main_exe);

    const hello_main_run = b.addRunArtifact(hello_main_exe);
    const run_hello_main_step = b.step("run-hello-main", "Run the harness gate (Janet boot + fbl bridge)");
    run_hello_main_step.dependOn(&hello_main_run.step);

    // Dark room of boxes under a sweeping spot, pure Janet over
    // the harness — the Zig side is one host.run call.
    const shadow_boxes_mod = b.createModule(.{
        .root_source_file = b.path("examples/shadow-boxes/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "host", .module = host_mod },
        },
    });
    const shadow_boxes_exe = b.addExecutable(.{
        .name = "fabula-shadow-boxes",
        .root_module = shadow_boxes_mod,
    });
    b.installArtifact(shadow_boxes_exe);

    const shadow_boxes_run = b.addRunArtifact(shadow_boxes_exe);
    const run_shadow_boxes_step = b.step("run-shadow-boxes", "Run the native spotlight shadow demo (Janet port)");
    run_shadow_boxes_step.dependOn(&shadow_boxes_run.step);

    // Raylib shadowmap example over the shared harness:
    // platform + cube + robot, script-owned
    // directional light with light-set! arrow-key control; pure Janet.
    const shadowmap_mod = b.createModule(.{
        .root_source_file = b.path("examples/shadowmap/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "host", .module = host_mod },
        },
    });
    const shadowmap_exe = b.addExecutable(.{
        .name = "fabula-shadowmap",
        .root_module = shadowmap_mod,
    });
    b.installArtifact(shadowmap_exe);

    const shadowmap_run = b.addRunArtifact(shadowmap_exe);
    const run_shadowmap_step = b.step("run-shadowmap", "Run the native directional shadowmap demo (Janet port)");
    run_shadowmap_step.dependOn(&shadowmap_run.step);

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
    b.installArtifact(gen_stubs_exe);

    const gen_stubs_run = b.addRunArtifact(gen_stubs_exe);
    const gen_stubs_step = b.step("gen-stubs", "Regenerate the fbl editor stubs from the engine cfuns");
    gen_stubs_step.dependOn(&gen_stubs_run.step);

    // physics-shapes and nav-agents as pure Janet
    // scripts over the shared host harness (fbl.phys + fbl.nav cfuns;
    // script-drawn visuals via fbl.draw). The native engine module
    // already links zjolt + zrecast, so the ports need only host.
    const physics_shapes_mod = b.createModule(.{
        .root_source_file = b.path("examples/physics-shapes/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "host", .module = host_mod }},
    });
    const physics_shapes_exe = b.addExecutable(.{
        .name = "fabula-physics-shapes",
        .root_module = physics_shapes_mod,
    });
    b.installArtifact(physics_shapes_exe);

    const physics_shapes_run = b.addRunArtifact(physics_shapes_exe);
    const run_physics_shapes_step = b.step("run-physics-shapes", "Run the native physics shapes demo (Janet port)");
    run_physics_shapes_step.dependOn(&physics_shapes_run.step);

    const nav_agents_mod = b.createModule(.{
        .root_source_file = b.path("examples/nav-agents/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "host", .module = host_mod }},
    });
    const nav_agents_exe = b.addExecutable(.{
        .name = "fabula-nav-agents",
        .root_module = nav_agents_mod,
    });
    b.installArtifact(nav_agents_exe);

    const nav_agents_run = b.addRunArtifact(nav_agents_exe);
    const run_nav_agents_step = b.step("run-nav-agents", "Run the native navmesh agents demo (Janet port)");
    run_nav_agents_step.dependOn(&nav_agents_run.step);

    // nav-physics as a pure Janet script over the
    // shared harness (fbl.nav + fbl.phys + fbl.camera). The native
    // engine module already links zjolt + zrecast, so the port needs
    // only host.
    const nav_physics_mod = b.createModule(.{
        .root_source_file = b.path("examples/nav-physics/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "host", .module = host_mod },
            .{ .name = "engine", .module = engine_mod },
        },
    });
    const nav_physics_exe = b.addExecutable(.{
        .name = "fabula-nav-physics",
        .root_module = nav_physics_mod,
    });
    b.installArtifact(nav_physics_exe);

    const nav_physics_run = b.addRunArtifact(nav_physics_exe);
    const run_nav_physics_step = b.step("run-nav-physics", "Run the native nav+physics pushables demo (Janet port)");
    run_nav_physics_step.dependOn(&nav_physics_run.step);

    // combat: the protocol proof target (combat + score) as a pure
    // Janet script over the shared harness — sensors/triggers via
    // fbl.phys/overlap-sphere, health in ent/data, impulse knockback,
    // score HUD.
    const combat_mod = b.createModule(.{
        .root_source_file = b.path("examples/combat/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "host", .module = host_mod }},
    });
    const combat_exe = b.addExecutable(.{
        .name = "fabula-combat",
        .root_module = combat_mod,
    });
    b.installArtifact(combat_exe);

    const combat_run = b.addRunArtifact(combat_exe);
    const run_combat_step = b.step("run-combat", "Run the native combat + score proof demo (Janet port)");
    run_combat_step.dependOn(&combat_run.step);
}
