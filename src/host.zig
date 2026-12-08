// Shared host harness (docs/protocol.md "Host harness"): the only Zig a
// game writes is one host.run call. Owns window + present, device feeds
// (keys/buttons/axes -> fbl.input, pointer deltas + pose feeds ->
// fbl.camera, camera pose published by the mode state),
// wall-clock dt, the engine boot, the
// per-frame engine loop (game hook -> scene updates -> deferred
// transitions -> input post-update), the auto-draw of :mesh entities
// under the engine lit shader (with the default one-caster shadow rig),
// and the FABULA_* debug knobs (FABULA_SHOT, FABULA_MAXFPS, FABULA_FPS,
// FABULA_SHADOWS=0, FABULA_UNLIT=1).
const std = @import("std");
const eng = @import("engine");
const rl = @import("raylib_h");
const lit_shader = eng.lit_shader;
const render_shadow = eng.render_shadow;
const render_assets = eng.render_assets;
const render_batch = eng.render_batch;

extern fn getenv(name: [*:0]const u8) ?[*:0]u8;
// Web main loop: one frame per rAF callback (never returns), so the
// harness does not pay WindowShouldClose's emscripten_sleep or ASYNCIFY
// stack rewinds per frame.
const is_web = @import("builtin").cpu.arch.isWasm();
extern fn emscripten_set_main_loop(cb: *const fn () callconv(.c) void, fps: c_int, simulate_infinite_loop: c_int) void;
extern fn emscripten_cancel_main_loop() void;
// raylib holds the 2D batch until EndDrawing flushes; the FABULA_SHOT
// gate needs the pixels on screen already.
extern fn rlDrawRenderBatchActive() void;
// rlgl state fns are compiled into raylib but not declared in raylib.h.
extern fn rlDisableBackfaceCulling() void;
extern fn rlEnableBackfaceCulling() void;
extern fn rlPushMatrix() void;
extern fn rlPopMatrix() void;
extern fn rlMultMatrixf(matf: *const f32) void;

pub const Opts = struct {
    title: [:0]const u8,
    // Game script root: the game decides where its scripts live. Imports
    // resolve under it (module path template <scripts>/:all:.janet) and
    // main defaults to <scripts>/main.janet — no magic paths.
    scripts: []const u8 = "scripts",
    main: ?[]const u8 = null,
    // Engine-owned fbl.<ns> editor stubs (vendored engine files).
    fbl_lib: []const u8 = "scripts/lib",
    // Host hook after boot, before the main script evals: registers game
    // cfuns (Engine.define) against the game's own namespace.
    setup: ?*const fn (*eng.Engine) anyerror!void = null,
    width: c_int = 960,
    height: c_int = 600,
    clear_color: rl.Color = rl.SKYBLUE,
    // Harness orbit camera start distance; the fbl.camera mode surface
    // (set-mode!/update!) owns the pose once a script sets a mode.
    camera_dist: f32 = 20,
    // Which mouse button orbits the camera while held. Games that bind
    // the left button to an action (physics-shapes fires on click) pass
    // the right button (code 1) for the old right-drag-orbit UX.
    orbit_button: c_int = 0,
    // Hide the OS pointer and lock it to the window (raylib disables +
    // virtualizes it): mouse positions keep feeding from relative deltas
    // even where the real cursor would leave the window (Linux). Aim
    // games want this; orbit-drag demos keep the visible cursor.
    cursor_locked: bool = false,
};

// FABULA_MAXFPS=<n> overrides the 60 fps cap; 0 uncaps (raylib target 0).
fn targetFps() c_int {
    const v = getenv("FABULA_MAXFPS") orelse return 60;
    return std.fmt.parseInt(c_int, std.mem.span(v), 10) catch 60;
}

const Shot = struct {
    frames: usize,
    path: [:0]const u8,
};

fn shotArgs() ?Shot {
    const v = getenv("FABULA_SHOT") orelse return null;
    const text = std.mem.span(v);
    const comma = std.mem.indexOfScalar(u8, text, ',') orelse return null;
    const frames = std.fmt.parseInt(usize, text[0..comma], 10) catch return null;
    return .{ .frames = frames, .path = text[comma + 1 ..] };
}

fn fpsDebugEnabled() bool {
    const v = getenv("FABULA_FPS") orelse return false;
    return std.mem.eql(u8, std.mem.span(v), "1");
}

// NetREPL runtime knobs (harness level like the other FABULA_*): the
// server code itself is a build-time feature (-Dnetrepl=false compiles
// none of it); these only gate/bind it inside a netrepl-capable build.
fn replEnabled() bool {
    const v = getenv("FABULA_REPL") orelse return true;
    return !std.mem.eql(u8, std.mem.span(v), "0");
}

fn replPort() u16 {
    const v = getenv("FABULA_REPL_PORT") orelse return eng.netrepl.default_port;
    return std.fmt.parseInt(u16, std.mem.span(v), 10) catch eng.netrepl.default_port;
}

fn envFlag(name: [*:0]const u8) bool {
    const v = getenv(name) orelse return false;
    return std.mem.eql(u8, std.mem.span(v), "1");
}

// FABULA_MOUSEDBG=1: log the pointer feed (throttled) — raw position,
// on-screen flag, delta and the harness-owned virtual pointer. This is
// the data a "clicks work, deltas die" report needs.
fn mouseDebugEnabled() bool {
    return envFlag("FABULA_MOUSEDBG");
}

fn toV3(v: eng.camera.Vec3) rl.Vector3 {
    return .{ .x = v[0], .y = v[1], .z = v[2] };
}

fn toColor(c: [4]u8) rl.Color {
    return .{ .r = c[0], .g = c[1], .b = c[2], .a = c[3] };
}

// The hookup's caster as a renderer caster: directional rig frames the
// scene bounds along the light; spot rigs raster from the bulb with the
// shadow-boxes coverage pattern (aim straight down at the ground point
// with a wide frustum, so shadows survive behind the bulb too).
fn casterFor(h: *Harness, cs: eng.light_api.Caster) render_shadow.Caster {
    return switch (cs) {
        .directional => |d| render_shadow.Caster.fromBounds(d.dir, h.bounds_min, h.bounds_max, .{
            .bias = d.bias,
        }),
        .spot => |sp| render_shadow.Caster.fromSpot(sp.pos, .{ sp.pos[0], 0, sp.pos[2] }, 150, sp.range),
    };
}

fn onSetShadow(lit: rl.Shader, h: *Harness, cs: eng.light_api.Caster, light_vp: rl.Matrix) void {
    switch (cs) {
        .directional => |d| lit_shader.setShadow(lit, h.shadow_locs, light_vp, d.bias, true),
        .spot => |sp| lit_shader.setShadow(lit, h.shadow_locs, light_vp, sp.bias, true),
    }
    // setShadow resets the strength slot; per-frame uploads must keep
    // the light's own tone (the shadow-boxes rule).
    lit_shader.setShadowStrength(lit, h.shadow_locs, switch (cs) {
        .directional => |d| d.strength,
        .spot => |sp| sp.strength,
    });
}

// Engine allocations: the host-libc/fbl seam (see docs for the wasm
// allocator story). Mirrors fbl.allocator via the engine import.
fn fblAlloc() std.mem.Allocator {
    return eng.fbl.allocator;
}

// The host GLTF store backing the engine's render_assets loader hook:
// the engine parses node data, the harness owns the raylib models plus
// the lit-shader application. Models unload through the same hook when
// a mesh handle's last entity reference releases.
//
// Generated meshes (fbl.render/gen-mesh!) and baked batches
// (fbl.render/bake!) live in the same store: generated models are
// ordinary single-mesh models; a baked entry is a list of uploaded
// batch meshes, each drawing with a material borrowed from its source
// model (sources are pinned by the engine's bake refs so the borrow
// outlives the batch).
const GltfStore = struct {
    lit: rl.Shader,
    models: std.AutoHashMapUnmanaged(u32, rl.Model) = .empty,
    // Per-handle baked batch meshes (fbl.render/bake!).
    bakes: std.AutoHashMapUnmanaged(u32, []BakeMesh) = .empty,
    // Per-handle skinned-asset animations (protocol render/): the
    // robot.glb dance in the shadowmap port, and any future skinned prop.
    anims: std.AutoHashMapUnmanaged(u32, AnimSet) = .empty,

    const AnimSet = struct {
        ptr: [*]rl.ModelAnimation,
        count: c_int,
    };

    // One uploaded batch mesh, drawing with a material borrowed from
    // its source model; bounds recorded before the CPU copies free.
    const BakeMesh = struct {
        mesh: rl.Mesh,
        mat: *rl.Material,
        tris: usize,
        bmin: [3]f32,
        bmax: [3]f32,
    };

    fn animCount(ctx: *anyopaque, handle: u32) callconv(.c) c_int {
        const self: *GltfStore = @ptrCast(@alignCast(ctx));
        const a = self.anims.get(handle) orelse return 0;
        return a.count;
    }

    fn animFrame(ctx: *anyopaque, handle: u32, anim: c_int, frame: c_int) callconv(.c) void {
        const self: *GltfStore = @ptrCast(@alignCast(ctx));
        const model = self.models.get(handle) orelse return;
        const a = self.anims.get(handle) orelse return;
        if (anim < 0 or anim >= a.count) return;
        const kf = a.ptr[@intCast(anim)].keyframeCount;
        if (kf <= 0) return;
        // The demo's per-frame advance: frame wraps at the keyframes.
        rl.UpdateModelAnimation(model, a.ptr[@intCast(anim)], @floatFromInt(@mod(frame, kf)));
    }

    // rlgl state fns compiled into raylib but absent from raylib.h
    // (the robot.glb texcoord fixup needs the vertex-buffer upload).
    extern fn malloc(size: usize) ?*anyopaque;
    extern fn free(ptr: ?*anyopaque) void;
    extern fn rlLoadVertexBuffer(data: ?*const anyopaque, size: c_int, dynamic: bool) c_uint;

    // Zeroed texcoord VBOs for glTF meshes without TEXCOORD_0: the ES2
    // non-VAO draw path enables the texcoord attribute unconditionally
    // and WebGL drops every draw with no buffer bound (the robot.glb
    // fix, now harness-side so any asset gets it).
    fn fixupTexcoords(model: *rl.Model) void {
        var i: usize = 0;
        while (i < @as(usize, @intCast(model.meshCount))) : (i += 1) {
            const mesh = &model.meshes[i];
            if (mesh.vboId == null or mesh.texcoords != null) continue;
            if (mesh.vboId[1] != 0) continue;
            const floats: usize = @intCast(mesh.vertexCount * 2);
            const bytes = floats * @sizeOf(f32);
            const mem = malloc(bytes) orelse return;
            const zeros: [*]f32 = @ptrCast(@alignCast(mem));
            @memset(zeros[0..floats], 0);
            mesh.vboId[1] = rlLoadVertexBuffer(mem, @intCast(bytes), false);
            free(mem);
        }
    }

    fn load(ctx: *anyopaque, handle: u32, path: [:0]const u8) bool {
        const self: *GltfStore = @ptrCast(@alignCast(ctx));
        const model_v = rl.LoadModel(path.ptr);
        if (!rl.IsModelValid(model_v)) return false;
        var model = model_v;
        fixupTexcoords(&model);
        var mi: usize = 0;
        while (mi < @as(usize, @intCast(model.materialCount))) : (mi += 1) {
            model.materials[mi].shader = self.lit;
        }
        self.models.put(fblAlloc(), handle, model) catch {
            rl.UnloadModel(model);
            return false;
        };
        // Skinned assets with animations load them alongside the model
        // (the engine anim cfuns forward through the anim hooks).
        var anim_count: c_int = 0;
        const anims = rl.LoadModelAnimations(path.ptr, &anim_count);
        if (anim_count > 0) {
            self.anims.put(fblAlloc(), handle, .{ .ptr = anims, .count = anim_count }) catch {
                rl.UnloadModelAnimations(anims, anim_count);
            };
        }
        return true;
    }

    fn unload(ctx: *anyopaque, handle: u32) void {
        const self: *GltfStore = @ptrCast(@alignCast(ctx));
        if (self.anims.fetchRemove(handle)) |kv| rl.UnloadModelAnimations(kv.value.ptr, kv.value.count);
        if (self.bakes.fetchRemove(handle)) |kb| {
            for (kb.value) |*b| rl.UnloadMesh(b.mesh);
            fblAlloc().free(kb.value);
            return;
        }
        if (self.models.fetchRemove(handle)) |kv| rl.UnloadModel(kv.value);
    }

    fn setShader(self: *GltfStore, shader: rl.Shader) void {
        var it = self.models.iterator();
        while (it.next()) |kv| {
            const model = kv.value_ptr.*;
            var mi: usize = 0;
            while (mi < @as(usize, @intCast(model.materialCount))) : (mi += 1) {
                model.materials[mi].shader = shader;
            }
        }
    }

    // --- gen-mesh! hook (raylib GenMesh* behind the harness) ---

    fn tint(v: [3]f32) rl.Color {
        const ch = struct {
            fn b(x: f32) u8 {
                return @intFromFloat(@round(std.math.clamp(x, 0, 1) * 255.0));
            }
        };
        return .{ .r = ch.b(v[0]), .g = ch.b(v[1]), .b = ch.b(v[2]), .a = 255 };
    }

    fn gen(ctx: *anyopaque, handle: u32, spec: render_assets.GenSpec) bool {
        const self: *GltfStore = @ptrCast(@alignCast(ctx));
        const p = spec.params;
        const mesh = switch (spec.kind) {
            .cube => rl.GenMeshCube(p[0], p[1], p[2]),
            .plane => rl.GenMeshPlane(p[0], p[1], @intFromFloat(p[2]), @intFromFloat(p[3])),
            .sphere => rl.GenMeshSphere(p[0], @intFromFloat(p[1]), @intFromFloat(p[2])),
            .cylinder => rl.GenMeshCylinder(p[0], p[1], @intFromFloat(p[2])),
        };
        const model_v = rl.LoadModelFromMesh(mesh);
        if (!rl.IsModelValid(model_v)) return false;
        var model = model_v;
        model.materials[0].maps[@intCast(rl.MATERIAL_MAP_ALBEDO)].color = tint(spec.color);
        model.materials[0].shader = self.lit;
        self.models.put(fblAlloc(), handle, model) catch {
            rl.UnloadModel(model);
            return false;
        };
        return true;
    }

    // --- bake! hook: merge each source handle's meshes through
    // render_batch, upload, record bounds before releasing the CPU
    // copies. Sources keep their material groups separate (one batch
    // run per source handle; the material pointers borrow the source
    // models).
    fn bake(ctx: *anyopaque, out_handle: u32, entries: []const render_assets.BakeEntry) bool {
        const self: *GltfStore = @ptrCast(@alignCast(ctx));
        var out: std.ArrayListUnmanaged(BakeMesh) = .empty;
        var fail = false;
        var i: usize = 0;
        while (i < entries.len and !fail) : (i += 1) {
            // Group this source's consecutive instances into one
            // batch run (identical handles cluster with same-pos
            // neighbors; different handles start new runs).
            const src = entries[i].handle;
            const model = self.models.get(src) orelse {
                // Baked batches are not legal bake sources (the merge
                // reads per-mesh material layouts; a bake result is
                // already batched). Models in hand, error clearly.
                fail = true;
                break;
            };
            var j = i;
            while (j < entries.len and entries[j].handle == src) : (j += 1) {}
            var sources: std.ArrayListUnmanaged(render_batch.Source) = .empty;
            var k = i;
            while (k < j) : (k += 1) {
                var smi: usize = 0;
                while (smi < @as(usize, @intCast(model.meshCount))) : (smi += 1) {
                    sources.append(fblAlloc(), .{
                        .mesh = model.meshes[smi],
                        .material = model.meshMaterial[smi],
                        .offset = entries[k].pos,
                    }) catch {
                        fail = true;
                    };
                }
            }
            i = j - 1; // the outer loop advances off this group
            if (fail) {
                sources.deinit(fblAlloc());
                break;
            }
            defer sources.deinit(fblAlloc());
            const batches = render_batch.batch(fblAlloc(), sources.items) catch {
                fail = true;
                break;
            };
            defer fblAlloc().free(batches);
            for (batches) |*b| {
                var uploaded = b.mesh;
                rl.UploadMesh(&uploaded, false);
                const bb = rl.GetMeshBoundingBox(b.mesh);
                out.append(fblAlloc(), .{
                    .mesh = uploaded,
                    .mat = @ptrCast(&model.materials[@intCast(b.material)]),
                    .tris = @intCast(b.mesh.triangleCount),
                    .bmin = .{ bb.min.x, bb.min.y, bb.min.z },
                    .bmax = .{ bb.max.x, bb.max.y, bb.max.z },
                }) catch {
                    rl.UnloadMesh(uploaded);
                    fail = true;
                    break;
                };
            }
            for (batches) |*b| render_batch.freeBatchMesh(fblAlloc(), b);
        }
        defer out.deinit(fblAlloc());
        if (fail) {
            for (out.items) |*b| rl.UnloadMesh(b.mesh);
            return false;
        }
        // The bakes map owns this slice from now on: the unload hook
        // frees it after UnloadMesh of each entry. No defer-free here —
        // a stale alias into freed scratch was the render-corrupting
        // bug this hook first shipped with.
        const owned = fblAlloc().dupe(BakeMesh, out.items) catch return false;
        self.bakes.put(fblAlloc(), out_handle, owned) catch {
            fblAlloc().free(owned);
            return false;
        };
        return true;
    }

    // --- mesh-bounds hook: union of the loaded model's mesh boxes ---

    fn bounds(ctx: *anyopaque, handle: u32) ?[2][3]f32 {
        const self: *GltfStore = @ptrCast(@alignCast(ctx));
        var min: [3]f32 = .{ std.math.floatMax(f32), std.math.floatMax(f32), std.math.floatMax(f32) };
        var max: [3]f32 = .{ -std.math.floatMax(f32), -std.math.floatMax(f32), -std.math.floatMax(f32) };
        var any = false;
        if (self.models.get(handle)) |model| {
            var mi: usize = 0;
            while (mi < @as(usize, @intCast(model.meshCount))) : (mi += 1) {
                const bb = rl.GetMeshBoundingBox(model.meshes[mi]);
                min[0] = @min(min[0], bb.min.x);
                min[1] = @min(min[1], bb.min.y);
                min[2] = @min(min[2], bb.min.z);
                max[0] = @max(max[0], bb.max.x);
                max[1] = @max(max[1], bb.max.y);
                max[2] = @max(max[2], bb.max.z);
                any = true;
            }
        }
        if (self.bakes.getPtr(handle)) |list| {
            for (list.*) |b| {
                min[0] = @min(min[0], b.bmin[0]);
                min[1] = @min(min[1], b.bmin[1]);
                min[2] = @min(min[2], b.bmin[2]);
                max[0] = @max(max[0], b.bmax[0]);
                max[1] = @max(max[1], b.bmax[1]);
                max[2] = @max(max[2], b.bmax[2]);
                any = true;
            }
        }
        return if (any) .{ min, max } else null;
    }
};

const ident_mat = rl.Matrix{ .m0 = 1, .m5 = 1, .m10 = 1, .m15 = 1 };

// Draws every live entity carrying a mesh. Auto-drawn meshes render
// first, script fbl.draw primitives after (overlay order); DrawMesh is
// immediate while primitives batch, so no flush seam is needed.
fn drawMeshEntities(
    e: *eng.Engine,
    store: *GltfStore,
    stats: bool,
    min: ?*[3]f32,
    max: ?*[3]f32,
) usize {
    var drawn: usize = 0;
    for (e.ent.store.entries.items) |entry| {
        const handle = e.ent.meshes.get(@intCast(entry.id.id())) orelse continue;
        // Baked batches draw their uploaded batch meshes with the
        // borrowed source materials; models draw their meshes.
        if (store.bakes.getPtr(handle)) |blist| {
            const m = eng.ecs.toMat(entry.transform);
            rlPushMatrix();
            rlMultMatrixf(@ptrCast(&m));
            for (blist.*) |*b| {
                rl.DrawMesh(b.mesh, b.mat.*, ident_mat);
                if (stats) e.render.recordMesh(@intCast(b.tris));
                drawn += 1;
                if (min != null and max != null) {
                    const bb = [4][3]f32{ b.bmin, .{ b.bmax[0], b.bmin[1], b.bmin[2] }, .{ b.bmax[0], b.bmax[1], b.bmin[2] }, b.bmax };
                    for (bb) |ct| foldCorner(min.?, max.?, &m, ct);
                }
            }
            rlPopMatrix();
            continue;
        }
        const model = store.models.get(handle) orelse continue;
        const m = eng.ecs.toMat(entry.transform);
        rlPushMatrix();
        rlMultMatrixf(@ptrCast(&m));
        var smi: usize = 0;
        while (smi < @as(usize, @intCast(model.meshCount))) : (smi += 1) {
            const mesh = model.meshes[smi];
            rl.DrawMesh(mesh, model.materials[@intCast(model.meshMaterial[smi])], ident_mat);
            if (stats) e.render.recordMesh(@intCast(mesh.triangleCount));
            drawn += 1;
            if (min != null and max != null) {
                const bb = rl.GetMeshBoundingBox(mesh);
                var corner: [4][3]f32 = undefined;
                corner[0] = .{ bb.min.x, bb.min.y, bb.min.z };
                corner[1] = .{ bb.max.x, bb.min.y, bb.min.z };
                corner[2] = .{ bb.min.x, bb.max.y, bb.min.z };
                corner[3] = .{ bb.min.x, bb.min.y, bb.max.z };
                for (corner) |ct| foldCorner(min.?, max.?, &m, ct);
            }
        }
        rlPopMatrix();
    }
    return drawn;
}

// Folds one local-space corner through the entity matrix into the
// running world bounds.
fn foldCorner(min: *[3]f32, max: *[3]f32, m: *const [16]f32, ct: [3]f32) void {
    const x = m[0] * ct[0] + m[4] * ct[1] + m[8] * ct[2] + m[12];
    const y = m[1] * ct[0] + m[5] * ct[1] + m[9] * ct[2] + m[13];
    const z = m[2] * ct[0] + m[6] * ct[1] + m[10] * ct[2] + m[14];
    min[0] = @min(min[0], x);
    min[1] = @min(min[1], y);
    min[2] = @min(min[2], z);
    max[0] = @max(max[0], x);
    max[1] = @max(max[1], y);
    max[2] = @max(max[2], z);
}

pub const Harness = struct {
    opts: Opts,
    e: eng.Engine,
    store: *GltfStore,
    lit: rl.Shader,
    did_frame: bool = false,
    shot: ?Shot = null,
    frames: usize = 0,

    // Shadow rig: the light budget's default one directional caster
    // frames the entity mesh bounds once they exist (static scene
    // assumption). FABULA_SHADOWS=0 skips the pass entirely (identical output and
    // frame cost to the shadowless shader). An FBO failure degrades to
    // shadowless rendering instead of failing the game.
    shadow_on: bool = false,
    shadow_settings: render_shadow.Settings = .{},
    shadow_locs: eng.lit_shader.ShadowLocs = undefined,
    shadow_pass: ?render_shadow.Pass = null,
    shadow_set: bool = false,
    caster: render_shadow.Caster = undefined,
    // FABULA_UNLIT=1 compares against the lit default (flat texture
    // colors); the light hookup stays off so the A/B is clean.
    unlit: bool = false,

    bounds_min: [3]f32 = .{ 0, 0, 0 },
    bounds_max: [3]f32 = .{ 0, 0, 0 },
    have_bounds: bool = false,

    // Device adapter state: held key/button codes and axis values, read
    // fresh every frame.
    held_keys: [384]u32 = undefined,
    held_buttons: [8]u32 = undefined,
    axes: [16]f32 = .{0} ** 16,

    // Cursor-lock virtual pointer (owned by the feed; spawns at center)
    lock_pointer: ?[2]f32 = null,
};

// On web the rAF callback runs with the harness on the heap forever.
var h_ptr: ?*Harness = null;

fn webFrame() callconv(.c) void {
    const h = h_ptr.?;
    frameOnce(h);
    if (h.e.shouldQuit()) {
        emscripten_cancel_main_loop();
        rl.CloseWindow();
    }
}

// One frame: device feed -> engine loop -> shadow pass -> present.
fn frameOnce(h: *Harness) void {
    const e = &h.e;
    const opts = h.opts;
    const lit = h.lit;
    const store = h.store;

    var key_count: usize = 0;
    for (0..h.held_keys.len) |code| {
        if (rl.IsKeyDown(@intCast(code))) {
            h.held_keys[key_count] = @intCast(code);
            key_count += 1;
        }
    }

    var button_count: usize = 0;
    for (0..h.held_buttons.len) |b| {
        if (rl.IsMouseButtonDown(@intCast(b))) {
            h.held_buttons[button_count] = @intCast(b);
            button_count += 1;
        }
    }
    if (rl.IsGamepadAvailable(0)) {
        const reported = rl.GetGamepadAxisCount(0);
        const gn: usize = if (reported <= 0) 0 else @min(@as(usize, @intCast(reported)), h.axes.len);
        for (0..gn) |i| {
            h.axes[i] = rl.GetGamepadAxisMovement(0, @intCast(i));
        }
    } else {
        @memset(&h.axes, 0);
    }
    e.input.poll(.{
        .keys = h.held_keys[0..key_count],
        .buttons = h.held_buttons[0..button_count],
        .axes = &h.axes,
    });

    // Pointer deltas feed fbl.camera's orbit state when the mode is
    // orbit (scripts drive fp/follow pointers via the mode surface).
    // Wheel zoom is the same story.
    if (rl.IsMouseButtonDown(opts.orbit_button)) {
        const d = rl.GetMouseDelta();
        // Raw motion (the locked cursor) has no OS acceleration, so the
        // same pixels spin the orbit much faster — damp it there.
        const orbit_scale: f32 = if (opts.cursor_locked) 0.45 else 1.0;
        e.cam.rotatePointer(d.x * orbit_scale, d.y * orbit_scale);
    }
    e.cam.zoomPointer(rl.GetMouseWheelMove());

    // Device feed for the camera surface: pointer pixel position and
    // viewport back the screen-ray picking cfun. Under the cursor lock
    // the pointer is harness-owned: the GLFW-disabled pointer reports
    // raw, unbounded desktop coordinates (raylib never clamps them),
    // so the feed integrates frame deltas into a virtual pointer
    // clamped to the window and re-centers the hidden physical pointer
    // (it never wanders half a window from the center, so deltas keep
    // flowing even where a platform's grab lapses). Raylib's raw
    // position never feeds the aim; the aim accumulator is separate.
    const mouse_debug = mouseDebugEnabled();
    if (opts.cursor_locked) {
        if (h.lock_pointer) |owned| {
            const aim_delta = rl.GetMouseDelta();
            var pointer: [2]f32 = .{ owned[0], owned[1] };
            if (rl.IsWindowFocused()) {
                pointer[0] = std.math.clamp(
                    owned[0] + aim_delta.x,
                    2,
                    @as(f32, @floatFromInt(rl.GetScreenWidth() - 2)),
                );
                pointer[1] = std.math.clamp(
                    owned[1] + aim_delta.y,
                    2,
                    @as(f32, @floatFromInt(rl.GetScreenHeight() - 2)),
                );
            }
            h.lock_pointer = pointer;
            e.cam.pointer = .{ pointer[0], pointer[1] };
            // Keep the hidden pointer at the window center after
            // reading the deltas.
            rl.SetMousePosition(
                @divTrunc(rl.GetScreenWidth(), 2),
                @divTrunc(rl.GetScreenHeight(), 2),
            );
            if (mouse_debug and (h.frames % 90) == 0) {
                const raw = rl.GetMousePosition();
                eng.jz.printZ(
                    "mouse: onscreen={} raw=({d:.0},{d:.0}) delta=({d:.0},{d:.0}) virtual=({d:.0},{d:.0})",
                    .{ rl.IsCursorOnScreen(), raw.x, raw.y, aim_delta.x, aim_delta.y, pointer[0], pointer[1] },
                );
            }
        } else {
            // Spawn at center and skip this frame's delta: the
            // disable+center at boot leaves one huge delta in the pipe.
            const center = [2]f32{
                @as(f32, @floatFromInt(rl.GetScreenWidth())) / 2.0,
                @as(f32, @floatFromInt(rl.GetScreenHeight())) / 2.0,
            };
            h.lock_pointer = center;
            e.cam.pointer = .{ center[0], center[1] };
        }
    } else {
        const raw = rl.GetMousePosition();
        e.cam.pointer = .{ raw.x, raw.y };
    }
    e.cam.viewport = .{
        @floatFromInt(rl.GetScreenWidth()),
        @floatFromInt(rl.GetScreenHeight()),
    };

    // Engine loop: game hook -> scene updates + deferred
    // transitions -> physics fixed-timestep steps. While the window
    // is hidden the engine policy skips stepping (architecture.md):
    // feed dt 0, so scenes tick unchanged and the physics
    // accumulator gains nothing. Script errors fail the frame, not
    // the engine.
    const dt: f64 = if (rl.IsWindowHidden()) 0 else @floatCast(rl.GetFrameTime());
    // Camera pose publish: the mode state owns it (orbit/follow/
    // first-person); follow damp needs the frame dt.
    e.cam.tick(@floatCast(dt));

    // A per-frame script error must NOT skip the present: an aborted
    // frame here used to freeze the window (and starve FABULA_SHOT's
    // frame counter). The frame still
    // renders and carries a red hint; engine-side logs carry details.
    var script_error = false;
    if (e.runFrame(dt)) |_| {} else |_| script_error = true;

    // Protocol: just-pressed flags clear at end of frame, after the
    // update callbacks.
    e.input.endFrame();

    // Caster once mesh bounds exist: the shadow pass owns real meshes
    // (no meshes = nothing to shadow). The pass is created once; its
    // caster is rebuilt per frame below (the moving-light rule).
    if (h.shadow_on and h.shadow_pass == null and h.have_bounds) {
        if (render_shadow.Pass.init(h.shadow_settings)) |p| {
            h.shadow_pass = p;
        } else |_| {}
    }

    // Script-owned lights: the fixed-slot shader terms take the rig
    // every frame (light-set! per frame is the moving-light pattern).
    // No entries = the boot config stays (the pre-hookup demos). Unlit
    // dominance keeps the lit/unlit A/B exact.
    const hookup = if (h.unlit) null else eng.light_api.hookupOf(e.lights);
    if (hookup) |hk| {
        lit_shader.setDirLight(lit, hk.dir, hk.light_color, hk.ambient);
        lit_shader.setPoints(lit, hk.points[0..hk.point_count], hk.point_range);
        if (hk.spot) |sp| {
            lit_shader.setSpot(lit, sp);
        } else {
            lit_shader.disableSpot(lit);
        }
        lit_shader.setGamma(lit, h.shadow_locs, hk.gamma);
    }

    e.render.beginFrame();

    rl.BeginDrawing();
    rl.ClearBackground(opts.clear_color);

    // glTF doubleSided materials are not tracked per-mesh in raylib;
    // mirrored leaf quads (CW winding) vanish under backface culling.
    // The shadow pass keeps culling off too: those same quads must
    // write depth for the canopy to self-shadow correctly.
    rlDisableBackfaceCulling();

    // PASS 1: depth from the light. stats=false: the pass is
    // engine-internal, render/stats counts the scene draw only. Shadow
    // uniforms upload EVERY frame when the caster can move; the default
    // static rigs keep their set-once latch. A
    // script light rig without a caster (points only) skips the pass
    // entirely: pass.begin binds the depth FBO, so rasterizing into
    // it unbound would draw into the main framebuffer.
    const pass_wanted: bool = if (hookup) |hk| hk.caster != null else true;
    if (h.shadow_pass) |*pass| {
        if (pass_wanted) {
            store.setShader(pass.depth_shader);
            var light_vp: ?rl.Matrix = null;
            if (hookup) |hk| {
                if (hk.caster) |cs| {
                    light_vp = pass.begin(casterFor(h, cs));
                    onSetShadow(lit, h, cs, light_vp.?);
                    h.shadow_set = true;
                }
            } else {
                // Default static rig (no script lights): frame the scene
                // bounds once; the set-once latch suits the fixed light.
                if (!h.shadow_set) {
                    h.caster = render_shadow.Caster.fromBounds(lit_shader.default_config.dir, h.bounds_min, h.bounds_max, h.shadow_settings);
                    light_vp = pass.begin(h.caster);
                    lit_shader.setShadow(lit, h.shadow_locs, light_vp.?, h.shadow_settings.bias, true);
                    h.shadow_set = true;
                } else {
                    light_vp = pass.begin(h.caster);
                }
            }
            _ = drawMeshEntities(e, store, false, null, null);
            pass.end();
            store.setShader(lit);
            if (light_vp == null and h.shadow_set) {
                // Caster removed: the compare degrades to shadowless.
                lit_shader.setShadow(lit, h.shadow_locs, ident_mat, 0.0, false);
                h.shadow_set = false;
            }
        } else if (h.shadow_set) {
            lit_shader.setShadow(lit, h.shadow_locs, ident_mat, 0.0, false);
            h.shadow_set = false;
        }
    }

    const cam = rl.Camera{
        .position = toV3(e.cam.pos),
        .target = toV3(e.cam.target),
        .up = .{ .x = 0, .y = 1, .z = 0 },
        .fovy = 50.0,
        .projection = rl.CAMERA_PERSPECTIVE,
    };
    rl.BeginMode3D(cam);

    // Engine auto-draw of :mesh entities (stats counted, bounds fed).
    if (h.shadow_pass) |*pass| pass.bindSampler(lit, h.shadow_locs.sampler);
    const drawn = drawMeshEntities(e, store, true, if (!h.did_frame) &h.bounds_min else null, if (!h.did_frame) &h.bounds_max else null);
    if (drawn > 0 and !h.have_bounds) h.have_bounds = true;

    // Script-drawn primitives: overlay after the meshes.
    for (e.draw.items.items) |item| {
        const col = toColor(item.color);
        switch (item.kind) {
            .cube, .cube_wires => {
                // Non-identity rotation draws through the ECS matrix
                // path (column-major quat -> matrix, same rule the
                // body-draw lesson established).
                const rotated = item.rot[0] != 0 or item.rot[1] != 0 or
                    item.rot[2] != 0 or item.rot[3] != 1;
                if (rotated) {
                    const m = eng.ecs.toMat(.{
                        .pos = item.pos,
                        .rot = item.rot,
                        .scale = .{ 1, 1, 1 },
                    });
                    rlPushMatrix();
                    rlMultMatrixf(@ptrCast(&m));
                    if (item.kind == .cube) {
                        rl.DrawCube(.{ .x = 0, .y = 0, .z = 0 }, item.params[0] * 2, item.params[1] * 2, item.params[2] * 2, col);
                    } else {
                        rl.DrawCubeWires(.{ .x = 0, .y = 0, .z = 0 }, item.params[0] * 2, item.params[1] * 2, item.params[2] * 2, col);
                    }
                    rlPopMatrix();
                } else if (item.kind == .cube) {
                    rl.DrawCube(toV3(item.pos), item.params[0] * 2, item.params[1] * 2, item.params[2] * 2, col);
                } else {
                    rl.DrawCubeWires(toV3(item.pos), item.params[0] * 2, item.params[1] * 2, item.params[2] * 2, col);
                }
            },
            .sphere => rl.DrawSphere(toV3(item.pos), item.params[0], col),
            .sphere_wires => rl.DrawSphereWires(toV3(item.pos), item.params[0], 16, 16, col),
            .capsule => rl.DrawCapsule(
                .{ .x = item.pos[0], .y = item.pos[1] - item.params[0], .z = item.pos[2] },
                .{ .x = item.pos[0], .y = item.pos[1] + item.params[0], .z = item.pos[2] },
                item.params[1],
                8,
                8,
                col,
            ),
            .cylinder => rl.DrawCylinder(toV3(item.pos), item.params[1], item.params[1], item.params[0] * 2, 16, col),
            .plane => rl.DrawPlane(toV3(item.pos), .{ .x = item.params[0] * 2, .y = item.params[1] * 2 }, col),
            .grid => rl.DrawGrid(@intFromFloat(item.params[0]), item.params[1]),
            .line => rl.DrawLine3D(toV3(item.pos), toV3(item.params), col),
            .text => {}, // 2D overlay pass below
        }
    }
    rl.EndMode3D();
    rlEnableBackfaceCulling();

    // Camera framing: orbit around the mesh bounds once, deferring to
    // script camera ownership (set-mode!/update! set script-driven).
    if (drawn > 0 and !h.did_frame and h.have_bounds and
        e.cam.mode == .orbit and !e.cam.script_driven)
    {
        const center: [3]f32 = .{
            (h.bounds_min[0] + h.bounds_max[0]) / 2.0,
            (h.bounds_min[1] + h.bounds_max[1]) / 2.0,
            (h.bounds_min[2] + h.bounds_max[2]) / 2.0,
        };
        const size = @max(@max(h.bounds_max[0] - h.bounds_min[0], h.bounds_max[1] - h.bounds_min[1]), h.bounds_max[2] - h.bounds_min[2]);
        e.cam.orbit.frame(center, size);
        h.did_frame = true;
    }

    e.render.setMeshes(@intCast(drawn));

    // 2D overlay pass: text queued from scripts.
    for (e.draw.items.items) |item| {
        if (item.kind == .text) {
            rl.DrawText(item.text.ptr, @intFromFloat(item.params[0]), @intFromFloat(item.params[1]), @intFromFloat(item.params[2]), toColor(item.color));
        }
    }

    // FPS readout is a dev aid, opt-in per run (FABULA_FPS=1):
    // games own their HUD — scripts draw what they want via
    // fbl.draw/text! + fbl.render/stats; the harness imposes
    // nothing.
    if (fpsDebugEnabled()) {
        var fps_buf: [16]u8 = undefined;
        const fps_label = std.fmt.bufPrintZ(&fps_buf, "FPS: {d}", .{rl.GetFPS()}) catch "FPS";
        const fps_w = rl.MeasureText(fps_label.ptr, 18);
        rl.DrawText(fps_label.ptr, opts.width - fps_w - 10, 10, 18, rl.DARKGREEN);
    }
    if (script_error) {
        rl.DrawText("script error this frame (see console)", 10, opts.height - 30, 18, rl.RED);
    }

    // Sticky hot-reload failure hint: while broken there are no failing
    // frames afterwards (no active scene), so the message persists
    // until the next successful reload clears it.
    if (e.reload) |rld| {
        if (rld.failMsg()) |msg| {
            var hint_buf: [640]u8 = undefined;
            const hint = std.fmt.bufPrintZ(&hint_buf, "hot-reload failed: {s}", .{msg}) catch
                "hot-reload failed (see console)";
            rl.DrawText(hint.ptr, 10, opts.height - 52, 16, rl.RED);
        }
    }

    e.draw.clear();
    e.render.endFrame(@intCast(@max(0, rl.GetFPS())));

    h.frames += 1;
    rl.EndDrawing();
}

pub fn run(opts: Opts) !void {
    var mbuf: [1024]u8 = undefined;
    const main_path = opts.main orelse (std.fmt.bufPrint(&mbuf, "{s}/main.janet", .{opts.scripts}) catch return error.OutOfMemory);
    const e = try eng.Engine.boot(.{
        .fbl_lib = opts.fbl_lib,
        .repl = replEnabled(),
        .repl_port = replPort(),
        .scripts = opts.scripts,
        .main = main_path,
    });
    e.cam.orbit = eng.camera.Orbit{ .dist = opts.camera_dist };

    // Window first: load-gltf runs from scripts and needs a live GL
    // context behind the loader hook.
    rl.InitWindow(opts.width, opts.height, opts.title.ptr);
    if (opts.cursor_locked) rl.DisableCursor();
    rl.SetTargetFPS(targetFps());

    const lit = lit_shader.load();
    if (lit.id == 0) return error.ShaderLoadFailed;
    lit_shader.setConfig(lit, if (envFlag("FABULA_UNLIT")) lit_shader.unlit_config else lit_shader.default_config);

    // Heap store: the harness (and on web the rAF callback) must see it
    // for the whole run; stack locals would dangle on web.
    const store = try fblAlloc().create(GltfStore);
    store.* = .{ .lit = lit };
    e.assets.setLoader(.{ .ctx = @ptrCast(store), .load = GltfStore.load, .unload = GltfStore.unload, .bounds = GltfStore.bounds });
    e.assets.setAnimHooks(.{ .ctx = @ptrCast(store), .count = GltfStore.animCount, .frame = GltfStore.animFrame });
    e.assets.setGenHooks(.{ .ctx = @ptrCast(store), .gen = GltfStore.gen });
    e.assets.setBakeHooks(.{ .ctx = @ptrCast(store), .bake = GltfStore.bake });

    if (opts.setup) |setup| try setup(@constCast(&e));

    // Imports resolve under the game's script root; main is already
    // computed above (the engine's reload state re-evaluates it).
    var pbuf: [1024]u8 = undefined;
    const path_insert = std.fmt.bufPrintZ(&pbuf, "(array/insert module/paths 0 [\"{s}/:all:.janet\" :source nil])", .{opts.scripts}) catch return error.OutOfMemory;
    _ = try e.eval(path_insert);
    // Script errors print their value through the engine's eval path and
    // surface here as an error — never as a crash.
    _ = try e.evalFile(main_path);

    // Per-run state shared by the frame body. On web this lives on the
    // heap for the page's lifetime: the rAF main loop never returns from
    // run(), so neither stack locals nor run-time teardown exist there.
    const h = try fblAlloc().create(Harness);
    h.* = .{
        .opts = opts,
        .e = e,
        .store = store,
        .lit = lit,
        .shadow_on = render_shadow.knobEnabled(),
        .shadow_locs = lit_shader.shadowLocs(lit),
        .shot = if (is_web) null else shotArgs(),
        .unlit = envFlag("FABULA_UNLIT"),
    };
    lit_shader.setShadow(lit, h.shadow_locs, ident_mat, 0.0, !h.shadow_on);

    if (is_web) {
        // One frame per rAF callback, never returning: WindowShouldClose's
        // emscripten_sleep and the ASYNCIFY stack rewind are not paid per
        // frame; this shape keeps the Jolt hot loops at speed on wasm.
        h_ptr = h;
        emscripten_set_main_loop(&webFrame, 0, 1);
        return;
    }

    while (!rl.WindowShouldClose() and !e.shouldQuit()) {
        frameOnce(h);
        if (h.shot) |s| {
            if (h.frames >= s.frames) {
                rlDrawRenderBatchActive();
                rl.TakeScreenshot(s.path.ptr);
                break;
            }
        }
    }

    // Release the pointer lock/shadowed cursor before teardown: a game
    // closed while cursor-locked must leave the desktop cursor visible
    // and re-centered, not hide it for the next window.
    if (opts.cursor_locked) rl.EnableCursor();

    // Free the models while the window/GL context is still alive; the
    // engine shutdown's release path then finds an empty store. Done
    // explicitly, not in a defer: hash map deinit undefines the struct,
    // and shutdown's release still reads it after this.
    store.models.deinit(fblAlloc());
    store.models = .empty;
    store.bakes.deinit(fblAlloc());
    store.bakes = .empty;
    store.anims.deinit(fblAlloc());
    store.anims = .empty;

    rl.CloseWindow();
    e.shutdown();
}
