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
const audio_host_mod = @import("audio_host.zig");
const AudioHost = audio_host_mod.AudioHost;
const ui_host_mod = @import("ui_host.zig");
const UiHost = ui_host_mod.UiHost;
const storage_host = @import("storage_host.zig");
const host_fx = @import("host_fx.zig");
const effects_mod = eng.effects;

extern fn getenv(name: [*:0]const u8) ?[*:0]u8;
// Web main loop: frames run from rAF callbacks, so the
// harness does not pay WindowShouldClose's emscripten_sleep or ASYNCIFY
// stack rewinds per frame.
const is_web = @import("builtin").cpu.arch.isWasm();
extern fn emscripten_request_animation_frame_loop(cb: *const fn (f64, *Harness) callconv(.c) bool, ctx: *Harness) void;
extern fn emscripten_exit_with_live_runtime() noreturn;
extern fn fabula_web_set_pointer_capture(enabled: bool) void;
extern fn fabula_web_read_pointer_motion(delta: *[2]f32) bool;
// raylib holds the 2D batch until EndDrawing flushes; the FABULA_SHOT
// gate needs the pixels on screen already.
extern fn rlDrawRenderBatchActive() void;
// rlgl state fns are compiled into raylib but not declared in raylib.h.
extern fn rlDisableBackfaceCulling() void;
extern fn rlEnableBackfaceCulling() void;
extern fn rlPushMatrix() void;
extern fn rlPopMatrix() void;
extern fn rlMultMatrixf(matf: *const f32) void;
extern fn rlFramebufferComplete(id: c_uint) bool;
extern fn rlSetBlendMode(mode: c_int) void;
extern fn rlEnableDepthMask() void;
extern fn rlDisableDepthTest() void;
extern fn rlGetTextureIdDefault() c_uint;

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
    show_fps: bool = false,
    clear_color: rl.Color = rl.SKYBLUE,
    unlit: bool = false,
    // Harness orbit camera start distance; the fbl.camera mode surface
    // (set-mode!/update!) owns the pose once a script sets a mode.
    camera_dist: f32 = 20,
    // Which mouse button orbits the camera while held. Games that bind
    // the left button to an action (physics-shapes fires on click) pass
    // the right button (code 1) for the old right-drag-orbit UX.
    orbit_button: c_int = 0,
    // Let the window resize. On web the canvas backing follows the
    // browser viewport instead of CSS-scaling the initial size; scripts
    // read the viewport from fbl.render/settings to scale their HUD.
    resizable: bool = false,
};

// Internal render resolution + FPS cap host side (fbl.render/
// set-resolution! + set-fps-cap!): the 3D scene renders into a
// resolution-sized render texture and is aspect-fit back onto the
// window; overlay HUD text stays viewport pixels. Created before the
// main script evals: scripts may set a resolution at boot. The
// resolution keeps the viewport aspect so picking and pointer space
// align with the blit (the height is adjusted, the width is the request).
const SettingsHost = struct {
    rt: ?rl.RenderTexture = null,
    web_cap: i32 = 0,
    web_last_tick: ?f64 = null,
    web_last_frame: f64 = 0,
    web_bank: f64 = 0,
    web_run_count: u32 = 0,
    web_window_start: f64 = 0,
    web_fps: i32 = 0,

    fn setResolution(ctx: *anyopaque, w: u32, h: u32) ?[2]u32 {
        const self: *SettingsHost = @ptrCast(@alignCast(ctx));
        const vw = rl.GetScreenWidth();
        const vh = rl.GetScreenHeight();
        const width = std.math.cast(c_int, w) orelse return null;
        var height = std.math.cast(c_int, h) orelse return null;
        if (vw > 0 and vh > 0) {
            const adjusted = @round(@as(f64, @floatFromInt(w)) * @as(f64, @floatFromInt(vh)) /
                @as(f64, @floatFromInt(vw)));
            if (adjusted > std.math.maxInt(c_int)) return null;
            height = @intFromFloat(@max(1, adjusted));
        }
        const next = rl.LoadRenderTexture(width, height);
        if (!rl.IsRenderTextureValid(next) or !rlFramebufferComplete(next.id)) {
            rl.UnloadRenderTexture(next);
            return null;
        }
        if (self.rt) |old| rl.UnloadRenderTexture(old);
        self.rt = next;
        return .{ w, @intCast(height) };
    }

    fn setFpsCap(ctx: *anyopaque, fps: i32) void {
        const self: *SettingsHost = @ptrCast(@alignCast(ctx));
        if (is_web) {
            if (self.web_cap != fps) self.web_bank = 0;
            self.web_cap = fps;
        } else {
            rl.SetTargetFPS(fps);
        }
    }

    fn webFrameDelta(self: *SettingsHost, now: f64) ?f64 {
        const previous_tick = self.web_last_tick;
        self.web_last_tick = now;
        const last_tick = previous_tick orelse {
            self.web_last_frame = now;
            self.web_window_start = now;
            return 0;
        };
        if (self.web_cap > 0) {
            const period = 1.0 / @as(f64, @floatFromInt(self.web_cap));
            self.web_bank += now - last_tick;
            // Browser timestamp rounding can put a refresh just before the cap boundary.
            if (self.web_bank < period - 0.0005) return null;
            // Keep the phase across refreshes and bound carry-over after a stall.
            self.web_bank = @min(self.web_bank - period, period);
        }

        self.web_run_count += 1;
        const window = now - self.web_window_start;
        if (window >= 1.0) {
            self.web_fps = @intFromFloat(@round(@as(f64, @floatFromInt(self.web_run_count)) / window));
            self.web_run_count = 0;
            self.web_window_start = now;
        }

        const dt = now - self.web_last_frame;
        self.web_last_frame = now;
        return @min(dt, 0.25);
    }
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

fn toV3(v: eng.camera.Vec3) rl.Vector3 {
    return .{ .x = v[0], .y = v[1], .z = v[2] };
}

fn toColor(c: [4]u8) rl.Color {
    return .{ .r = c[0], .g = c[1], .b = c[2], .a = c[3] };
}

fn toV2(p: [2]f32) rl.Vector2 {
    return .{ .x = p[0], .y = p[1] };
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
        .point => |pt| render_shadow.Caster.fromSpot(pt.pos, .{ pt.pos[0], pt.pos[1] - 1, pt.pos[2] }, 160, pt.range),
    };
}

fn onSetShadow(lit: rl.Shader, h: *Harness, cs: eng.light_api.Caster, light_vp: rl.Matrix) void {
    switch (cs) {
        .directional => |d| lit_shader.setShadow(lit, h.shadow_locs, light_vp, d.bias, true),
        .spot => |sp| lit_shader.setShadow(lit, h.shadow_locs, light_vp, sp.bias, true),
        .point => |pt| lit_shader.setShadow(lit, h.shadow_locs, light_vp, pt.bias, true),
    }
    // setShadow resets the strength slot; per-frame uploads must keep
    // the light's own tone (the shadow-boxes rule).
    lit_shader.setShadowStrength(lit, h.shadow_locs, switch (cs) {
        .directional => |d| d.strength,
        .spot => |sp| sp.strength,
        .point => |pt| pt.strength,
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
    material_locs: lit_shader.MaterialLocs = undefined,
    models: std.AutoHashMapUnmanaged(u32, LoadedModel) = .empty,
    // Per-handle baked batch meshes (fbl.render/bake!).
    bakes: std.AutoHashMapUnmanaged(u32, []BakeMesh) = .empty,
    // Per-handle skinned-asset animations (protocol render/): the
    // robot.glb dance in the shadowmap port, and any future skinned prop.
    anims: std.AutoHashMapUnmanaged(u32, AnimSet) = .empty,
    // Per-handle morphed-mesh base vertex copies (lazy, glTF morph targets
    // need the untouched vertices restored before applying weights).
    morph_bases: std.AutoHashMapUnmanaged(u32, MorphBase) = .empty,
    // Material/effects textures loaded from script-provided paths
    // (material map overrides, skybox panorama), and custom shaders.
    textures: std.StringHashMapUnmanaged(rl.Texture2D) = .empty,
    shaders: std.AutoHashMapUnmanaged(u32, rl.Shader) = .empty,
    // Script-owned texture/render-texture/image handles (ui_host).
    ui: ?*UiHost = null,

    const LoadedModel = struct {
        model: rl.Model,
        bounds: [2][3]f32,

        fn init(model: rl.Model) LoadedModel {
            const b = rl.GetModelBoundingBox(model);
            return .{ .model = model, .bounds = .{ .{ b.min.x, b.min.y, b.min.z }, .{ b.max.x, b.max.y, b.max.z } } };
        }
    };

    const AnimSet = struct {
        ptr: [*]rl.ModelAnimation,
        count: c_int,
        playback: ?render_assets.Playback = null,
        pose_frame: f32 = 0,
        pose_anim: usize = 0,
    };

    const MorphBaseMesh = struct {
        vertices: []f32 = &.{},
        normals: ?[]f32 = null,
    };

    const MorphBase = struct {
        meshes: []MorphBaseMesh,
    };

    extern fn LoadGLTFAnimationsWithEndPose(path: [*:0]const u8, count: *c_int) [*c]rl.ModelAnimation;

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

    fn animFrame(ctx: *anyopaque, handle: u32, anim: c_int, frame: f64) callconv(.c) void {
        const self: *GltfStore = @ptrCast(@alignCast(ctx));
        const model = self.models.get(handle) orelse return;
        const a = self.anims.getPtr(handle) orelse return;
        if (anim < 0 or anim >= a.count) return;
        var clip = a.ptr[@intCast(anim)];
        if (clip.keyframeCount <= 0) return;
        a.playback = null;
        // The manual API keeps its original whole-frame wrap point.
        const end = clip.poseDurationSeconds * 60.0;
        if (end > @floor(end)) clip.keyframeCount -= 1;
        const wrapped = @mod(frame, @as(f64, @floatFromInt(clip.keyframeCount)));
        rl.UpdateModelAnimation(model.model, clip, @floatCast(wrapped));
    }

    fn animPlay(ctx: *anyopaque, handle: u32, anim: c_int, loop: bool) bool {
        const self: *GltfStore = @ptrCast(@alignCast(ctx));
        const a = self.anims.getPtr(handle) orelse return false;
        if (anim < 0 or anim >= a.count) return false;
        const index: usize = @intCast(anim);
        if (a.ptr[index].keyframeCount <= 0) return false;
        a.playback = .{ .anim = index, .loop = loop };
        return true;
    }

    fn animInfo(ctx: *anyopaque, handle: u32, anim: c_int, out: *render_assets.ClipInfo) bool {
        const self: *GltfStore = @ptrCast(@alignCast(ctx));
        const a = self.anims.get(handle) orelse return false;
        if (anim < 0 or anim >= a.count) return false;
        const clip = a.ptr[@intCast(anim)];
        out.* = .{
            .duration = clip.durationSeconds,
            .pose_duration = clip.poseDurationSeconds,
        };
        return true;
    }

    fn advanceAnimations(self: *GltfStore, dt: f64) void {
        var it = self.anims.iterator();
        while (it.next()) |entry| {
            const a = entry.value_ptr;
            const playback = if (a.playback) |*p| p else continue;
            const clip = a.ptr[playback.anim];
            const frame = playback.advance(dt, clip.durationSeconds, clip.poseDurationSeconds);
            a.pose_frame = @floatCast(frame);
            a.pose_anim = playback.anim;
        }
    }

    fn freeMorphBase(base: *MorphBase) void {
        const allocator = fblAlloc();
        for (base.meshes) |mesh| {
            if (mesh.vertices.len > 0) allocator.free(mesh.vertices);
            if (mesh.normals) |normals| allocator.free(normals);
        }
        allocator.free(base.meshes);
    }

    fn ensureMorphBase(
        self: *GltfStore,
        handle: u32,
        model: rl.Model,
        morph: *const eng.gltf_nodes.Morph,
    ) ?*MorphBase {
        if (self.morph_bases.getPtr(handle)) |base| return base;
        const allocator = fblAlloc();
        const mesh_count: usize = @intCast(model.meshCount);
        const meshes = allocator.alloc(MorphBaseMesh, mesh_count) catch return null;
        for (meshes) |*mesh| mesh.* = .{};
        var filled: usize = 0;
        errdefer {
            for (meshes[0..filled]) |mesh| {
                if (mesh.vertices.len > 0) allocator.free(mesh.vertices);
                if (mesh.normals) |normals| allocator.free(normals);
            }
            allocator.free(meshes);
        }
        const limit = @min(mesh_count, morph.meshes.len);
        for (0..limit) |i| {
            if (morph.meshes[i].targets.len == 0) continue;
            const mesh = &model.meshes[i];
            const vc = morph.meshes[i].vertex_count;
            if (mesh.vertices == null or mesh.vertexCount <= 0 or @as(usize, @intCast(mesh.vertexCount)) != vc) continue;
            const vertices = allocator.dupe(f32, mesh.vertices[0 .. vc * 3]) catch return null;
            var normals: ?[]f32 = null;
            if (mesh.normals != null) {
                normals = allocator.dupe(f32, mesh.normals[0 .. vc * 3]) catch {
                    allocator.free(vertices);
                    return null;
                };
            }
            meshes[i] = .{ .vertices = vertices, .normals = normals };
            filled = i + 1;
        }
        self.morph_bases.put(allocator, handle, .{ .meshes = meshes }) catch {
            for (meshes[0..filled]) |mesh| {
                if (mesh.vertices.len > 0) allocator.free(mesh.vertices);
                if (mesh.normals) |normals| allocator.free(normals);
            }
            allocator.free(meshes);
            return null;
        };
        return self.morph_bases.getPtr(handle);
    }

    fn applyMorph(
        self: *GltfStore,
        morph: *const eng.gltf_nodes.Morph,
        handle: u32,
        model: rl.Model,
        weights: ?[]const f32,
    ) bool {
        const base = self.ensureMorphBase(handle, model, morph) orelse return false;
        var changed = false;
        var mi: usize = 0;
        while (mi < base.meshes.len and mi < @as(usize, @intCast(model.meshCount))) : (mi += 1) {
            const bm = base.meshes[mi];
            if (bm.vertices.len == 0) continue;
            const mesh = &model.meshes[mi];
            if (mesh.vertices == null or @as(usize, @intCast(mesh.vertexCount)) * 3 != bm.vertices.len) continue;
            const targets = if (mi < morph.meshes.len) morph.meshes[mi].targets else &.{};
            const ws = weights orelse &.{};
            eng.gltf_nodes.blendPosition(bm.vertices, targets, ws, mesh.vertices[0..bm.vertices.len]);
            if (bm.normals) |bn| {
                if (mesh.normals != null)
                    eng.gltf_nodes.blendNormal(bn, targets, ws, mesh.normals[0..bn.len]);
            }
            changed = true;
        }
        return changed;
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
        self.models.put(fblAlloc(), handle, LoadedModel.init(model)) catch {
            unloadModel(model);
            return false;
        };
        // Skinned assets with animations load them alongside the model
        // (the engine anim cfuns forward through the anim hooks).
        var anim_count: c_int = 0;
        const anims = LoadGLTFAnimationsWithEndPose(path.ptr, &anim_count);
        if (anim_count > 0) {
            self.anims.put(fblAlloc(), handle, .{ .ptr = anims, .count = anim_count }) catch {
                rl.UnloadModelAnimations(anims, anim_count);
            };
        }
        return true;
    }

    fn unload(ctx: *anyopaque, handle: u32) void {
        const self: *GltfStore = @ptrCast(@alignCast(ctx));
        if (self.morph_bases.fetchRemove(handle)) |kv| {
            var base = kv.value;
            GltfStore.freeMorphBase(&base);
        }
        if (self.anims.fetchRemove(handle)) |kv| rl.UnloadModelAnimations(kv.value.ptr, kv.value.count);
        if (self.bakes.fetchRemove(handle)) |kb| {
            for (kb.value) |*b| rl.UnloadMesh(b.mesh);
            fblAlloc().free(kb.value);
            return;
        }
        if (self.models.fetchRemove(handle)) |kv| unloadModel(kv.value.model);
    }

    extern fn rlGetShaderIdDefault() c_uint;

    fn unloadModel(model: rl.Model) void {
        const default_texture = rlGetTextureIdDefault();
        const map_count = rl.MATERIAL_MAP_BRDF + 1;
        const materials = model.materials[0..@intCast(model.materialCount)];
        for (materials, 0..) |material, i| {
            if (material.maps == null) continue;
            for (material.maps[0..map_count]) |map| {
                if (map.texture.id == 0 or map.texture.id == default_texture) continue;
                rl.UnloadTexture(map.texture);
                for (materials[i..]) |other| {
                    if (other.maps == null) continue;
                    for (other.maps[0..map_count]) |*slot| {
                        if (slot.texture.id == map.texture.id) slot.texture.id = 0;
                    }
                }
            }
        }
        rl.UnloadModel(model);
    }

    fn textureFor(self: *GltfStore, path: []const u8) ?rl.Texture2D {
        if (self.textures.get(path)) |tex| return tex;
        var buf: [1024]u8 = undefined;
        const z = std.mem.printSentinel(&buf, "{s}", .{path}, 0) catch return null;
        const tex = rl.LoadTexture(z.ptr);
        if (!rl.IsTextureValid(tex)) return null;
        const key = fblAlloc().dupe(u8, path) catch {
            rl.UnloadTexture(tex);
            return null;
        };
        self.textures.put(fblAlloc(), key, tex) catch {
            fblAlloc().free(key);
            rl.UnloadTexture(tex);
            return null;
        };
        return tex;
    }

    fn textureHandle(self: *GltfStore, handle: u32) ?rl.Texture2D {
        const ui_host = self.ui orelse return null;
        return ui_host.textureOf(handle);
    }

    fn mapTexture(self: *GltfStore, path: ?[]const u8, handle: ?u32) ?rl.Texture2D {
        if (handle) |h| return self.textureHandle(h);
        if (path) |p| return self.textureFor(p);
        return null;
    }

    fn shaderLoad(ctx: *anyopaque, handle: u32, vs: [:0]const u8, fs: [:0]const u8) bool {
        const self: *GltfStore = @ptrCast(@alignCast(ctx));
        const shader = rl.LoadShaderFromMemory(vs.ptr, fs.ptr);
        if (shader.id == 0 or shader.locs == null or shader.id == rlGetShaderIdDefault()) return false;
        self.shaders.put(fblAlloc(), handle, shader) catch {
            rl.UnloadShader(shader);
            return false;
        };
        return true;
    }

    fn shaderUnload(ctx: *anyopaque, handle: u32) void {
        const self: *GltfStore = @ptrCast(@alignCast(ctx));
        if (self.shaders.fetchRemove(handle)) |kv| rl.UnloadShader(kv.value);
    }

    fn shaderUniform(ctx: *anyopaque, handle: u32, name: []const u8, kind: effects_mod.UniformKind, values: [4]f32) void {
        const self: *GltfStore = @ptrCast(@alignCast(ctx));
        const shader = self.shaders.get(handle) orelse return;
        var buf: [256]u8 = undefined;
        const z = std.mem.printSentinel(&buf, "{s}", .{name}, 0) catch return;
        const loc = rl.GetShaderLocation(shader, z.ptr);
        if (loc == -1) return;
        const uniform_type: c_int = switch (kind) {
            .float => rl.SHADER_UNIFORM_FLOAT,
            .vec2 => rl.SHADER_UNIFORM_VEC2,
            .vec3 => rl.SHADER_UNIFORM_VEC3,
            .vec4 => rl.SHADER_UNIFORM_VEC4,
        };
        var vals = values;
        rl.SetShaderValue(shader, loc, &vals, uniform_type);
    }

    fn setShader(self: *GltfStore, shader: rl.Shader) void {
        var it = self.models.iterator();
        while (it.next()) |kv| {
            const model = kv.value_ptr.model;
            var mi: usize = 0;
            while (mi < @as(usize, @intCast(model.materialCount))) : (mi += 1) {
                model.materials[mi].shader = shader;
            }
        }
    }

    // --- runtime mesh buffers (mesh-new!/mesh-update!) ---

    fn copyArray(comptime T: type, src: []const T) ?[*]T {
        if (src.len == 0) return null;
        const bytes = src.len * @sizeOf(T);
        const mem = malloc(bytes) orelse return null;
        const dst: [*]T = @ptrCast(@alignCast(mem));
        @memcpy(dst[0..src.len], src);
        return dst;
    }

    fn zerosF32(count: usize) ?[*]f32 {
        if (count == 0) return null;
        const mem = malloc(count * @sizeOf(f32)) orelse return null;
        const dst: [*]f32 = @ptrCast(@alignCast(mem));
        @memset(dst[0..count], 0);
        return dst;
    }

    fn whiteBytes(count: usize) ?[*]u8 {
        if (count == 0) return null;
        const mem = malloc(count) orelse return null;
        const dst: [*]u8 = @ptrCast(mem);
        @memset(dst[0..count], 255);
        return dst;
    }

    fn freeBuffers(mesh: *rl.Mesh) void {
        if (mesh.vertices != null) free(mesh.vertices);
        if (mesh.texcoords != null) free(mesh.texcoords);
        if (mesh.normals != null) free(mesh.normals);
        if (mesh.colors != null) free(mesh.colors);
        if (mesh.indices != null) free(mesh.indices);
        mesh.vertices = null;
        mesh.texcoords = null;
        mesh.normals = null;
        mesh.colors = null;
        mesh.indices = null;
    }

    fn buildRuntimeModel(self: *GltfStore, data: render_assets.MeshData) ?rl.Model {
        const vcount = data.vertexCount();
        const triangle_count = if (data.indices) |idx| idx.len / 3 else vcount / 3;
        var mesh: rl.Mesh = .{
            .vertexCount = @intCast(vcount),
            .triangleCount = @intCast(triangle_count),
        };
        mesh.vertices = copyArray(f32, data.vertices);
        mesh.texcoords = if (data.texcoords) |uvs| copyArray(f32, uvs) else zerosF32(vcount * 2);
        mesh.normals = if (data.normals) |normals| copyArray(f32, normals) else zerosF32(vcount * 3);
        mesh.colors = if (data.colors) |colors| copyArray(u8, colors) else whiteBytes(vcount * 4);
        mesh.indices = if (data.indices) |idx| copyArray(u16, idx) else null;
        if (mesh.vertices == null or mesh.texcoords == null or mesh.normals == null or
            mesh.colors == null or (data.indices != null and mesh.indices == null))
        {
            freeBuffers(&mesh);
            return null;
        }
        rl.UploadMesh(&mesh, true);
        const model_v = rl.LoadModelFromMesh(mesh);
        if (!rl.IsModelValid(model_v)) {
            rl.UnloadModel(model_v);
            return null;
        }
        var model = model_v;
        model.materials[0].maps[@intCast(rl.MATERIAL_MAP_ALBEDO)].color = tint(data.color);
        if (data.texture) |path| {
            const texture = rl.LoadTexture(path.ptr);
            if (!rl.IsTextureValid(texture)) {
                rl.UnloadTexture(texture);
                unloadModel(model);
                return null;
            }
            model.materials[0].maps[@intCast(rl.MATERIAL_MAP_ALBEDO)].texture = texture;
        }
        model.materials[0].shader = self.lit;
        return model;
    }

    fn meshCreate(ctx: *anyopaque, handle: u32, data: render_assets.MeshData) bool {
        const self: *GltfStore = @ptrCast(@alignCast(ctx));
        const model = self.buildRuntimeModel(data) orelse return false;
        self.models.put(fblAlloc(), handle, LoadedModel.init(model)) catch {
            unloadModel(model);
            return false;
        };
        return true;
    }

    fn meshUpdate(ctx: *anyopaque, handle: u32, data: render_assets.MeshData) bool {
        const self: *GltfStore = @ptrCast(@alignCast(ctx));
        const entry = self.models.getPtr(handle) orelse return false;
        const mesh = &entry.model.meshes[0];
        const vcount = data.vertexCount();
        const triangle_count = if (data.indices) |idx| idx.len / 3 else vcount / 3;
        const same_topology = (mesh.indices != null) == (data.indices != null) and
            @as(usize, @intCast(mesh.vertexCount)) == vcount and
            @as(usize, @intCast(mesh.triangleCount)) == triangle_count;
        if (same_topology) {
            if (data.vertices.len != vcount * 3) return false;
            @memcpy(mesh.vertices[0 .. vcount * 3], data.vertices);
            if (data.normals) |normals| {
                if (mesh.normals == null or normals.len != vcount * 3) return false;
                @memcpy(mesh.normals[0 .. vcount * 3], normals);
            }
            if (data.texcoords) |uvs| {
                if (mesh.texcoords == null or uvs.len != vcount * 2) return false;
                @memcpy(mesh.texcoords[0 .. vcount * 2], uvs);
            }
            if (data.colors) |colors| {
                if (mesh.colors == null or colors.len != vcount * 4) return false;
                @memcpy(mesh.colors[0 .. vcount * 4], colors);
            }
            if (data.indices) |idx| {
                if (mesh.indices == null or idx.len != triangle_count * 3) return false;
                @memcpy(mesh.indices[0..idx.len], idx);
            }
            rl.UpdateMeshBuffer(mesh.*, 0, mesh.vertices, @intCast(vcount * 3 * @sizeOf(f32)), 0);
            if (mesh.normals != null)
                rl.UpdateMeshBuffer(mesh.*, 2, mesh.normals, @intCast(vcount * 3 * @sizeOf(f32)), 0);
            if (mesh.texcoords != null)
                rl.UpdateMeshBuffer(mesh.*, 1, mesh.texcoords, @intCast(vcount * 2 * @sizeOf(f32)), 0);
            if (mesh.colors != null)
                rl.UpdateMeshBuffer(mesh.*, 3, mesh.colors, @intCast(vcount * 4), 0);
            if (mesh.indices != null)
                rl.UpdateMeshBuffer(mesh.*, 6, mesh.indices, @intCast(triangle_count * 3 * @sizeOf(u16)), 0);
            const box = rl.GetMeshBoundingBox(mesh.*);
            entry.bounds = .{ .{ box.min.x, box.min.y, box.min.z }, .{ box.max.x, box.max.y, box.max.z } };
            entry.model.materials[0].maps[@intCast(rl.MATERIAL_MAP_ALBEDO)].color = tint(data.color);
            return true;
        }
        const keep_texture = data.texture == null;
        const old_texture = if (keep_texture)
            entry.model.materials[0].maps[@intCast(rl.MATERIAL_MAP_ALBEDO)].texture
        else
            rl.Texture2D{};
        const next = self.buildRuntimeModel(data) orelse return false;
        if (keep_texture and old_texture.id != 0) {
            next.materials[0].maps[@intCast(rl.MATERIAL_MAP_ALBEDO)].texture = old_texture;
            entry.model.materials[0].maps[@intCast(rl.MATERIAL_MAP_ALBEDO)].texture.id = 0;
        }
        unloadModel(entry.model);
        entry.* = LoadedModel.init(next);
        return true;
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
        if (spec.texture) |path| {
            const texture = rl.LoadTexture(path.ptr);
            if (!rl.IsTextureValid(texture)) {
                rl.UnloadTexture(texture);
                unloadModel(model);
                return false;
            }
            model.materials[0].maps[@intCast(rl.MATERIAL_MAP_ALBEDO)].texture = texture;
        }
        model.materials[0].shader = self.lit;
        self.models.put(fblAlloc(), handle, LoadedModel.init(model)) catch {
            unloadModel(model);
            return false;
        };
        return true;
    }

    fn loadCubicmap(ctx: *anyopaque, allocator: std.mem.Allocator, handle: u32, path: [:0]const u8, atlas: [:0]const u8, size: [3]f32) render_assets.LoadError!render_assets.Cubicmap {
        const self: *GltfStore = @ptrCast(@alignCast(ctx));
        const image = rl.LoadImage(path.ptr);
        if (!rl.IsImageValid(image)) return error.LoadFailed;
        defer rl.UnloadImage(image);
        const count = @as(i64, image.width) * image.height;
        if (count > 65536) return error.ParseFailed;
        for ([3]i32{ image.width, 1, image.height }, size) |extent, cell| {
            if (@as(f64, @floatFromInt(extent)) * cell > std.math.floatMax(f32)) return error.GenFailed;
        }
        const pixels = rl.LoadImageColors(image);
        if (pixels == null) return error.OutOfMemory;
        defer rl.UnloadImageColors(pixels);
        const cells = try allocator.alloc(u8, @intCast(count));
        errdefer allocator.free(cells);
        for (cells, pixels[0..cells.len]) |*cell, pixel| {
            if (pixel.a != 255 or pixel.r != pixel.g or pixel.r != pixel.b) return error.ParseFailed;
            cell.* = switch (pixel.r) {
                0 => 0,
                255 => 1,
                else => return error.ParseFailed,
            };
        }

        const mesh = rl.GenMeshCubicmap(image, toV3(size));
        if (mesh.vertexCount == 0) {
            rl.UnloadMesh(mesh);
            return error.GenFailed;
        }
        const model = rl.LoadModelFromMesh(mesh);
        errdefer unloadModel(model);
        if (!rl.IsModelValid(model)) return error.GenFailed;
        const texture = rl.LoadTexture(atlas.ptr);
        if (!rl.IsTextureValid(texture)) {
            rl.UnloadTexture(texture);
            return error.LoadFailed;
        }
        model.materials[0].maps[@intCast(rl.MATERIAL_MAP_ALBEDO)].texture = texture;
        model.materials[0].shader = self.lit;
        try self.models.put(fblAlloc(), handle, LoadedModel.init(model));
        return .{ .width = image.width, .height = image.height, .cells = cells };
    }

    // --- bake! hook: merge each source handle's meshes through
    // render_batch, upload, record bounds before releasing the CPU
    // copies. Sources keep their material groups separate (one batch
    // run per source handle; the material pointers borrow the source
    // models).
    fn bake(ctx: *anyopaque, out_handle: u32, entries: []const render_assets.BakeEntry) bool {
        const self: *GltfStore = @ptrCast(@alignCast(ctx));
        self.buildBake(out_handle, entries) catch return false;
        return true;
    }

    fn buildBake(self: *GltfStore, out_handle: u32, entries: []const render_assets.BakeEntry) !void {
        const allocator = fblAlloc();
        var out: std.ArrayListUnmanaged(BakeMesh) = .empty;
        defer out.deinit(allocator);
        errdefer for (out.items) |item| rl.UnloadMesh(item.mesh);

        var start: usize = 0;
        while (start < entries.len) {
            const handle = entries[start].handle;
            const model = (self.models.get(handle) orelse return error.MissingSourceModel).model;
            var end = start + 1;
            while (end < entries.len and entries[end].handle == handle) : (end += 1) {}

            var sources: std.ArrayListUnmanaged(render_batch.Source) = .empty;
            defer sources.deinit(allocator);
            for (entries[start..end]) |entry| {
                const range = entry.primitives orelse render_assets.PrimitiveRange{
                    .start = 0,
                    .count = @intCast(model.meshCount),
                    .mirrored = false,
                };
                if (range.start + range.count > model.meshCount) return error.InvalidMeshRange;
                for (range.start..range.start + range.count) |i| {
                    try sources.append(allocator, .{
                        .mesh = model.meshes[i],
                        .material = model.meshMaterial[i],
                        .offset = entry.pos,
                    });
                }
            }
            const batches = try render_batch.batch(allocator, sources.items);
            defer render_batch.freeBatches(allocator, batches);
            try out.ensureUnusedCapacity(allocator, batches.len);
            for (batches) |*batch| {
                var mesh = batch.mesh;
                rl.UploadMesh(&mesh, false);
                const bounds_box = rl.GetMeshBoundingBox(batch.mesh);
                // DrawMesh uses the index pointer to select indexed drawing.
                // Transfer the libc index buffer to UnloadMesh.
                batch.mesh.indices = null;
                mesh.vertices = null;
                mesh.texcoords = null;
                mesh.normals = null;
                out.appendAssumeCapacity(.{
                    .mesh = mesh,
                    .mat = @ptrCast(&model.materials[@intCast(batch.material)]),
                    .tris = @intCast(mesh.triangleCount),
                    .bmin = .{ bounds_box.min.x, bounds_box.min.y, bounds_box.min.z },
                    .bmax = .{ bounds_box.max.x, bounds_box.max.y, bounds_box.max.z },
                });
            }
            start = end;
        }
        try self.bakes.ensureUnusedCapacity(allocator, 1);
        self.bakes.putAssumeCapacityNoClobber(out_handle, try out.toOwnedSlice(allocator));
    }

    // --- mesh-bounds hook: union of the loaded model's mesh boxes ---

    fn bounds(ctx: *anyopaque, handle: u32) ?[2][3]f32 {
        const self: *GltfStore = @ptrCast(@alignCast(ctx));
        var min: [3]f32 = .{ std.math.floatMax(f32), std.math.floatMax(f32), std.math.floatMax(f32) };
        var max: [3]f32 = .{ -std.math.floatMax(f32), -std.math.floatMax(f32), -std.math.floatMax(f32) };
        var any = false;
        if (self.models.get(handle)) |model| return model.bounds;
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

    fn geometry(
        ctx: *anyopaque,
        handle: u32,
        selection: ?render_assets.PrimitiveRange,
        allocator: std.mem.Allocator,
        out: *render_assets.Geometry,
    ) render_assets.GeometryError!void {
        const self: *GltfStore = @ptrCast(@alignCast(ctx));
        const model = (self.models.get(handle) orelse return error.InvalidMesh).model;
        const range = selection orelse render_assets.PrimitiveRange{
            .start = 0,
            .count = @intCast(model.meshCount),
            .mirrored = false,
        };
        if (range.start + range.count > model.meshCount) return error.InvalidMesh;
        for (model.meshes[range.start .. range.start + range.count]) |mesh| {
            if (mesh.vertices == null or mesh.vertexCount <= 0 or mesh.triangleCount <= 0)
                return error.InvalidMesh;
            const count: usize = @intCast(mesh.vertexCount);
            const base = out.verts.items.len / 3;
            if (base + count > std.math.maxInt(i32)) return error.InvalidMesh;
            const vertices = mesh.vertices[0 .. count * 3];
            for (vertices) |value| if (!std.math.isFinite(value)) return error.InvalidMesh;
            try out.verts.appendSlice(allocator, vertices);
            const index_count = @as(usize, @intCast(mesh.triangleCount)) * 3;
            if (mesh.indices == null and index_count > count) return error.InvalidMesh;
            if (mesh.indices != null and count > 65536) return error.InvalidMesh;
            try out.tris.ensureUnusedCapacity(allocator, index_count);
            for (0..@intCast(mesh.triangleCount)) |i| {
                const order: [3]usize = if (range.mirrored) .{ 0, 2, 1 } else .{ 0, 1, 2 };
                for (order) |corner| {
                    const offset = i * 3 + corner;
                    const index = if (mesh.indices == null) offset else mesh.indices[offset];
                    if (index >= count) return error.InvalidMesh;
                    out.tris.appendAssumeCapacity(@intCast(base + index));
                }
            }
        }
    }
};

const ident_mat = rl.Matrix{ .m0 = 1, .m5 = 1, .m10 = 1, .m15 = 1 };

// Draws every live entity carrying a mesh. Auto-drawn meshes render
// first, script fbl.draw primitives after (overlay order); DrawMesh is
// immediate while primitives batch, so no flush seam is needed.
// Per-entity material overrides copy the borrowed material maps on the
// stack, so shared mesh assets stay untouched. Transparent entities draw
// in their own pass with depth writes off.
const max_material_maps = 11;

const DrawPass = enum { shadow, solid, blended };

fn scaleChannel(v: u8, f: f32) u8 {
    const scaled = @as(f32, @floatFromInt(v)) * f;
    return @intFromFloat(@round(std.math.clamp(scaled, 0, 255)));
}

fn drawMeshMaterial(
    store: *GltfStore,
    mesh: rl.Mesh,
    base_mat: *const rl.Material,
    override: ?*const eng.ent_api.MaterialOverride,
    shadow: bool,
) void {
    var maps: [max_material_maps]rl.MaterialMap = undefined;
    for (0..max_material_maps) |i| maps[i] = base_mat.maps[i];
    var mat = base_mat.*;
    mat.maps = &maps;
    if (!shadow) {
        mat.shader = store.lit;
        var params = lit_shader.MaterialParams{};
        const base_em = maps[rl.MATERIAL_MAP_EMISSION].color;
        params.emissive = .{
            @as(f32, @floatFromInt(base_em.r)) / 255.0,
            @as(f32, @floatFromInt(base_em.g)) / 255.0,
            @as(f32, @floatFromInt(base_em.b)) / 255.0,
        };
        if (override) |ov| {
            if (ov.shader) |handle| {
                if (store.shaders.get(handle)) |custom| mat.shader = custom;
            }
            const albedo = &maps[rl.MATERIAL_MAP_ALBEDO];
            if (ov.tint) |t| {
                albedo.color.r = scaleChannel(albedo.color.r, t[0]);
                albedo.color.g = scaleChannel(albedo.color.g, t[1]);
                albedo.color.b = scaleChannel(albedo.color.b, t[2]);
                albedo.color.a = scaleChannel(albedo.color.a, t[3]);
            }
            if (ov.alpha) |a| albedo.color.a = scaleChannel(albedo.color.a, a);
            if (store.mapTexture(ov.albedo_map, ov.albedo_texture)) |tex| {
                maps[rl.MATERIAL_MAP_ALBEDO].texture = tex;
            }
            if (store.mapTexture(ov.normal_map, ov.normal_texture)) |tex| {
                maps[rl.MATERIAL_MAP_NORMAL].texture = tex;
            }
            if (store.mapTexture(ov.roughness_map, ov.roughness_texture)) |tex| {
                maps[rl.MATERIAL_MAP_ROUGHNESS].texture = tex;
            }
            if (store.mapTexture(ov.emissive_map, ov.emissive_texture)) |tex| {
                maps[rl.MATERIAL_MAP_EMISSION].texture = tex;
            }
            if (ov.emissive) |c| params.emissive = c;
            if (ov.roughness) |r| {
                params.roughness = r;
                params.roughness_use = true;
            }
        }
        const default_tex = rlGetTextureIdDefault();
        const normal_tex = maps[rl.MATERIAL_MAP_NORMAL].texture;
        const rough_tex = maps[rl.MATERIAL_MAP_ROUGHNESS].texture;
        const emit_tex = maps[rl.MATERIAL_MAP_EMISSION].texture;
        params.has_normal = normal_tex.id != 0 and normal_tex.id != default_tex;
        params.has_roughness = rough_tex.id != 0 and rough_tex.id != default_tex;
        params.has_emissive = emit_tex.id != 0 and emit_tex.id != default_tex;
        if (params.has_roughness and !params.roughness_use) {
            params.roughness = 1;
            params.roughness_use = true;
        }
        if (mat.shader.id == store.lit.id)
            lit_shader.setMaterial(store.lit, store.material_locs, params);
    }
    rl.DrawMesh(mesh, mat, ident_mat);
}

fn prepareModel(
    store: *GltfStore,
    assets: *eng.render_assets.State,
    handle: u32,
    model: rl.Model,
    pose: ?eng.animation.Pose,
    weights: ?[]const f32,
) void {
    var morph_changed = false;
    if (assets.morphOf(handle)) |morph| {
        morph_changed = store.applyMorph(morph, handle, model, weights);
    }
    var animated = false;
    if (store.anims.get(handle)) |a| {
        if (pose) |p| {
            const count: usize = @intCast(a.count);
            if (p.b_anim) |b| {
                if (p.a_anim < count and b < count and p.blend > 0) {
                    rl.UpdateModelAnimationEx(
                        model,
                        a.ptr[p.a_anim],
                        p.a_frame,
                        a.ptr[b],
                        p.b_frame,
                        p.blend,
                    );
                    animated = true;
                } else if (b < count) {
                    rl.UpdateModelAnimation(model, a.ptr[b], p.b_frame);
                    animated = true;
                }
            } else if (p.a_anim < count) {
                rl.UpdateModelAnimation(model, a.ptr[p.a_anim], p.a_frame);
                animated = true;
            }
        } else if (a.playback != null and a.pose_anim < @as(usize, @intCast(a.count))) {
            rl.UpdateModelAnimation(model, a.ptr[a.pose_anim], a.pose_frame);
            animated = true;
        }
    }
    if (!morph_changed or model.meshCount <= 0) return;
    var mi: usize = 0;
    while (mi < @as(usize, @intCast(model.meshCount))) : (mi += 1) {
        const mesh = &model.meshes[mi];
        if (animated and mesh.boneWeights != null) continue;
        if (mesh.vboId == null) continue;
        const bytes: c_int = @intCast(@as(usize, @intCast(mesh.vertexCount)) * 3 * @sizeOf(f32));
        if (mesh.vertices != null) rl.UpdateMeshBuffer(mesh.*, 0, mesh.vertices, bytes, 0);
        if (mesh.normals != null) rl.UpdateMeshBuffer(mesh.*, 2, mesh.normals, bytes, 0);
    }
}

fn drawMeshEntities(
    e: *eng.Engine,
    store: *GltfStore,
    stats: bool,
    pass: DrawPass,
) usize {
    var drawn: usize = 0;
    for (e.ent.store.entries.items) |entry| {
        const id = entry.id.id();
        const handle = e.ent.meshes.get(id) orelse continue;
        const override = e.ent.materialOf(id);
        const transparent = if (override) |ov| ov.effectiveAlpha() < 0.999 else false;
        switch (pass) {
            .shadow, .solid => if (transparent) continue,
            .blended => if (!transparent) continue,
        }
        const m = eng.ecs.toMat(e.ent.store.renderTransform(entry.transform));
        if (store.bakes.getPtr(handle)) |blist| {
            rlPushMatrix();
            rlMultMatrixf(@ptrCast(&m));
            for (blist.*) |*b| {
                drawMeshMaterial(store, b.mesh, b.mat, override, pass == .shadow);
                if (stats) e.render.recordMesh(@intCast(b.tris));
                drawn += 1;
            }
            rlPopMatrix();
            continue;
        }
        const asset = store.models.get(handle) orelse continue;
        const model = asset.model;
        prepareModel(store, e.assets, handle, model, e.ent.animPose(id), e.ent.animMorph(id));
        rlPushMatrix();
        rlMultMatrixf(@ptrCast(&m));
        var smi: usize = 0;
        while (smi < @as(usize, @intCast(model.meshCount))) : (smi += 1) {
            const mesh = model.meshes[smi];
            const base_mat: *const rl.Material = @ptrCast(&model.materials[@intCast(model.meshMaterial[smi])]);
            drawMeshMaterial(store, mesh, base_mat, override, pass == .shadow);
            if (stats) e.render.recordMesh(@intCast(mesh.triangleCount));
            drawn += 1;
        }
        rlPopMatrix();
    }
    return drawn;
}

fn refreshMeshBounds(h: *Harness) void {
    const ent = h.e.ent;
    h.bounds_min = @splat(std.math.floatMax(f32));
    h.bounds_max = @splat(-std.math.floatMax(f32));
    h.have_bounds = false;

    var meshes = ent.meshes.iterator();
    while (meshes.next()) |mesh| {
        const transform = ent.store.transform(@fromBackingInt(@intCast(mesh.key_ptr.*))) orelse continue;
        const matrix = eng.ecs.toMat(ent.store.renderTransform(transform.*));
        const handle = mesh.value_ptr.*;
        if (h.store.bakes.get(handle)) |batch| {
            for (batch) |part| {
                foldBounds(&h.bounds_min, &h.bounds_max, &matrix, .{ part.bmin, part.bmax });
                h.have_bounds = true;
            }
        } else if (h.store.models.get(handle)) |model| {
            foldBounds(&h.bounds_min, &h.bounds_max, &matrix, model.bounds);
            h.have_bounds = true;
        }
    }
}

fn foldBounds(min: *[3]f32, max: *[3]f32, matrix: *const [16]f32, bounds: [2][3]f32) void {
    for (0..8) |i| {
        foldCorner(min, max, matrix, .{ bounds[i & 1][0], bounds[(i >> 1) & 1][1], bounds[i >> 2][2] });
    }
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
    audio_host: *AudioHost,
    ui_host: *UiHost,
    lit: rl.Shader,
    sctl: *SettingsHost,
    fx_sky: host_fx.Sky = .{},
    fx_post: host_fx.Post = .{},
    post_rt: ?rl.RenderTexture = null,
    material_locs: lit_shader.MaterialLocs = undefined,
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
    script_lights: bool = false,
    caster: render_shadow.Caster = undefined,
    // FABULA_UNLIT=1 compares against the lit default (flat texture
    // colors); the light hookup stays off so the A/B is clean.
    unlit: bool = false,

    bounds_min: [3]f32 = .{ 0, 0, 0 },
    bounds_max: [3]f32 = .{ 0, 0, 0 },
    have_bounds: bool = false,
    bounds_mesh_revision: u64 = 0,

    // Device adapter state: held key/button codes and axis values, read
    // fresh every frame.
    held_keys: [384]u32 = undefined,
    held_buttons: [8 + rl.GAMEPAD_BUTTON_RIGHT_THUMB]u32 = undefined,
    axes: [16]f32 = @splat(0),
    capture_requested: bool = false,
};

fn setPointerCapture(enabled: bool) void {
    if (is_web) {
        fabula_web_set_pointer_capture(enabled);
    } else if (enabled) {
        rl.DisableCursor();
    } else {
        rl.EnableCursor();
    }
}

fn webFrame(timestamp_ms: f64, h: *Harness) callconv(.c) bool {
    frameOnce(h, timestamp_ms / 1000.0);
    if (!h.e.shouldQuit()) return true;
    shutdown(h.e, h.store, h.lit, h, h.sctl, h.audio_host, h.ui_host);
    return false;
}

fn ensurePostRt(h: *Harness) ?rl.RenderTexture {
    const w = @max(1, rl.GetScreenWidth());
    const hgt = @max(1, rl.GetScreenHeight());
    if (h.post_rt) |rt| {
        if (rt.texture.width == w and rt.texture.height == hgt) return rt;
        rl.UnloadRenderTexture(rt);
        h.post_rt = null;
    }
    const next = rl.LoadRenderTexture(w, hgt);
    if (!rl.IsRenderTextureValid(next) or !rlFramebufferComplete(next.id)) {
        rl.UnloadRenderTexture(next);
        return null;
    }
    h.post_rt = next;
    return next;
}

// One frame: device feed -> engine loop -> shadow pass -> present.
fn frameOnce(h: *Harness, web_now: f64) void {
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
    for (0..8) |b| {
        if (rl.IsMouseButtonDown(@intCast(b))) {
            h.held_buttons[button_count] = @intCast(b);
            button_count += 1;
        }
    }
    @memset(&h.axes, 0);
    if (rl.IsGamepadAvailable(0)) {
        for (1..rl.GAMEPAD_BUTTON_RIGHT_THUMB + 1) |b| {
            if (rl.IsGamepadButtonDown(0, @intCast(b))) {
                h.held_buttons[button_count] = eng.input.gamepad_button_base + @as(u32, @intCast(b));
                button_count += 1;
            }
        }
        const reported = rl.GetGamepadAxisCount(0);
        const gn: usize = if (reported <= 0) 0 else @min(@as(usize, @intCast(reported)), h.axes.len);
        for (0..gn) |i| {
            h.axes[i] = rl.GetGamepadAxisMovement(0, @intCast(i));
        }
    }
    const mouse = rl.GetMousePosition();
    const mouse_pos: [2]f32 = .{ mouse.x, mouse.y };
    const elapsed: ?f64 = if (is_web) h.sctl.webFrameDelta(web_now) else rl.GetFrameTime();
    var char_buf: [64]u32 = undefined;
    var char_count: usize = 0;
    if (elapsed != null) {
        while (char_count < char_buf.len) {
            const cp = rl.GetCharPressed();
            if (cp == 0) break;
            char_buf[char_count] = @intCast(cp);
            char_count += 1;
        }
    }
    const mouse_delta = rl.GetMouseDelta();
    var pointer_delta: [2]f32 = .{ mouse_delta.x, mouse_delta.y };
    const pointer_captured = if (is_web) blk: {
        if (!h.capture_requested) break :blk false;
        if (elapsed == null) break :blk e.input.pointer_captured;
        break :blk fabula_web_read_pointer_motion(&pointer_delta);
    } else h.capture_requested and rl.IsWindowFocused();
    if (!is_web and pointer_captured != e.input.pointer_captured) pointer_delta = .{ 0, 0 };
    e.input.poll(.{
        .keys = h.held_keys[0..key_count],
        .buttons = h.held_buttons[0..button_count],
        .axes = &h.axes,
        .pointer_pos = if (!pointer_captured and rl.IsCursorOnScreen()) mouse_pos else null,
        .pointer_delta = pointer_delta,
        .pointer_captured = pointer_captured,
        .chars = char_buf[0..char_count],
    });

    const frame_delta = elapsed orelse return;
    const dt = if (rl.IsWindowHidden()) 0 else frame_delta;

    // Pointer deltas feed fbl.camera's orbit state when the mode is
    // orbit (scripts drive fp/follow pointers via the mode surface).
    // Wheel zoom is the same story.
    if (!pointer_captured and rl.IsMouseButtonDown(opts.orbit_button)) {
        e.cam.rotatePointer(mouse_delta.x, mouse_delta.y);
    }
    e.cam.zoomPointer(rl.GetMouseWheelMove());

    // Device feed for the camera surface: pointer pixel position and
    // viewport back the screen-ray picking cfun.
    e.cam.pointer = mouse_pos;
    e.cam.viewport = .{
        @floatFromInt(rl.GetScreenWidth()),
        @floatFromInt(rl.GetScreenHeight()),
    };

    const camera_mode = e.cam.mode;
    if (camera_mode != .follow) e.cam.tick(@floatCast(e.scaleDelta(dt)));

    // A per-frame script error must NOT skip the present: an aborted
    // frame here used to freeze the window (and starve FABULA_SHOT's
    // frame counter). The frame still
    // renders and carries a red hint; engine-side logs carry details.
    var script_error = false;
    if (e.runFrame(dt)) |_| {} else |_| script_error = true;
    if (h.capture_requested != e.input.capture_requested) {
        h.capture_requested = e.input.capture_requested;
        setPointerCapture(h.capture_requested);
    }
    const game_dt = e.lastDelta();
    store.advanceAnimations(game_dt);
    // During input, follow-mode picking uses the camera the player last saw.
    if (camera_mode != e.cam.mode or e.cam.mode != .orbit) e.cam.tick(@floatCast(game_dt));

    // Protocol: just-pressed flags clear at end of frame, after the
    // update callbacks.
    e.input.endFrame();

    if (h.bounds_mesh_revision != e.ent.mesh_revision) {
        h.bounds_mesh_revision = e.ent.mesh_revision;
        refreshMeshBounds(h);
        if (h.shadow_set) lit_shader.setShadow(lit, h.shadow_locs, ident_mat, 0.0, false);
        h.shadow_set = false;
    }

    // Caster once mesh bounds exist: the shadow pass owns real meshes
    // (no meshes = nothing to shadow). The pass is created once; its
    // caster is rebuilt per frame below (the moving-light rule).
    if (h.shadow_on and h.shadow_pass == null and h.have_bounds) {
        if (render_shadow.Pass.init(h.shadow_settings)) |p| {
            h.shadow_pass = p;
        } else |_| {
            h.shadow_on = false;
            eng.fbl.logLine("fabula: could not initialize shadows\n");
        }
    }

    // Script-owned lights: the fixed-slot shader terms take the rig
    // every frame (light-set! per frame is the moving-light pattern).
    // No entries = the boot config stays (the pre-hookup demos). Unlit
    // dominance keeps the lit/unlit A/B exact.
    const hookup = if (h.unlit) null else eng.light_api.hookupOf(e.lights);
    if (hookup) |hk| {
        lit_shader.setDirLight(lit, hk.dir, hk.light_color, hk.ambient);
        const point_caster = if (hk.caster) |caster| switch (caster) {
            .point => |pt| pt.slot,
            else => null,
        } else null;
        lit_shader.setPoints(lit, hk.points[0..hk.point_count], hk.point_range, point_caster);
        const spot_caster = if (hk.caster) |caster| switch (caster) {
            .spot => |spot| spot.slot,
            else => null,
        } else null;
        lit_shader.setSpots(lit, hk.spots[0..hk.spot_count], spot_caster);
        lit_shader.setGamma(lit, h.shadow_locs, hk.gamma);
    } else if (h.script_lights) {
        lit_shader.setConfig(lit, lit_shader.default_config);
        lit_shader.setSpots(lit, &.{}, null);
        lit_shader.setPoints(lit, &.{}, 1000, null);
        lit_shader.setGamma(lit, h.shadow_locs, false);
        h.shadow_set = false;
    }
    h.script_lights = hookup != null;
    lit_shader.setFog(lit, h.material_locs, e.effects.fog.enabled, e.effects.fog.color, e.effects.fog.density, e.effects.fog.start);

    e.render.beginFrame();

    e.render.beginFrame();

    rl.BeginDrawing();
    rl.ClearBackground(opts.clear_color);

    // Viewport feed for the settings getter; an unlocked resolution
    // follows the window (render resolution separate from viewport size
    // once a script sets one).
    e.settings.setViewport(@intCast(@max(0, rl.GetScreenWidth())), @intCast(@max(0, rl.GetScreenHeight())));

    // 3D scene target: internal render texture when a script set a
    // resolution or post-processing needs an offscreen pass. The overlay
    // below stays viewport pixels.
    const custom_target: ?rl.RenderTexture = if (e.ui.scene_target) |handle|
        h.ui_host.renderTextureOf(handle)
    else
        null;
    const post_custom = if (e.effects.post.shader) |handle| store.shaders.get(handle) else null;
    var post_active = custom_target == null and e.effects.post.enabled() and
        (post_custom != null or h.fx_post.shader.id != 0);
    var scene_rt = custom_target orelse h.sctl.rt;
    if (post_active and scene_rt == null) {
        scene_rt = ensurePostRt(h);
        if (scene_rt == null) post_active = false;
    }

    // glTF doubleSided materials are not tracked per-mesh in raylib;
    // mirrored leaf quads (CW winding) vanish under backface culling.
    // The shadow pass keeps culling off too: those same quads must
    // write depth for the canopy to self-shadow correctly.
    rlDisableBackfaceCulling();

    // PASS 1: depth from the light (window framebuffer target: the
    // shadow FBO is independent of the scene render texture). stats=false: the pass is
    // engine-internal, render/stats counts the scene draw only. Shadow
    // uniforms upload EVERY frame when the caster can move; the default
    // static rigs keep their set-once latch. A
    // script light rig without a caster (points only) skips the pass
    // entirely: pass.begin binds the depth FBO, so rasterizing into
    // it unbound would draw into the main framebuffer.
    const pass_wanted = h.have_bounds and (if (hookup) |hk| hk.caster != null else true);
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
            _ = drawMeshEntities(e, store, false, .shadow);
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
        .up = toV3(e.cam.up),
        .fovy = e.cam.fovy_degrees,
        .projection = rl.CAMERA_PERSPECTIVE,
    };
    lit_shader.setViewPos(lit, h.shadow_locs, cam.position);

    // Render into the internal-resolution texture when set; aspect-fit
    // the frame back onto the viewport afterwards.
    if (scene_rt) |rt| {
        rl.BeginTextureMode(rt);
        rl.ClearBackground(opts.clear_color);
    }

    // Skybox: full-screen background before the 3D pass, behind every mesh.
    const skybox = e.effects.skybox;
    if (skybox.enabled and h.fx_sky.shader.id != 0) {
        const sky_texture: ?rl.Texture2D = if (skybox.texture_handle) |handle|
            store.textureHandle(handle)
        else if (skybox.texture) |path|
            store.textureFor(path)
        else
            null;
        const target_w: f32 = if (scene_rt) |rt| @floatFromInt(rt.texture.width) else @floatFromInt(@max(1, rl.GetScreenWidth()));
        const target_h: f32 = if (scene_rt) |rt| @floatFromInt(rt.texture.height) else @floatFromInt(@max(1, rl.GetScreenHeight()));
        rlDisableDepthTest();
        h.fx_sky.draw(skybox, sky_texture, e.cam.pos, e.cam.target, e.cam.up, e.cam.fovy_degrees, target_w, target_h);
    }

    rl.BeginMode3D(cam);

    // Engine auto-draw of :mesh entities (stats counted). Opaque meshes
    // draw first; alpha-blended entities blend against the opaque scene
    // and write depth so later script primitives stay behind them.
    if (h.shadow_pass) |*pass| pass.bindSampler(lit, h.shadow_locs.sampler);
    const drawn_opaque = drawMeshEntities(e, store, true, .solid);
    rlSetBlendMode(0);
    rlEnableDepthMask();
    const drawn_alpha = drawMeshEntities(e, store, true, .blended);
    const drawn = drawn_opaque + drawn_alpha;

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
            .sphere => {
                var pos = item.pos;
                if (item.position_source) |id| {
                    const source = e.ent.store.transform(id) orelse continue;
                    const anchor = e.ent.store.renderTransform(source.*).pos;
                    for (&pos, anchor) |*p, v| p.* += v;
                }
                rl.DrawSphere(toV3(pos), item.params[0], col);
            },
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
            .grid => rl.DrawGrid(item.pixels[0], item.params[0]),
            .line => rl.DrawLine3D(toV3(item.pos), toV3(item.params), col),
            .text, .text_ex, .texture, .circle_wires, .circle, .ellipse, .ellipse_wires, .line2d, .triangle, .triangle_wires, .polygon, .polygon_wires, .spline, .rectangle, .rectangle_wires, .target_begin, .target_end => {}, // 2D overlay pass below
        }
    }
    rl.EndMode3D();
    rlEnableBackfaceCulling();

    if (scene_rt) |rt| {
        rl.EndTextureMode();
        if (custom_target == null) {
            const vw: f32 = @floatFromInt(rl.GetScreenWidth());
            const vh: f32 = @floatFromInt(rl.GetScreenHeight());
            if (post_active) {
                h.fx_post.draw(rt, e.effects.post, vw, vh, post_custom);
            } else {
                // GL textures draw bottom-up: the source rect flips row order.
                const tw: f32 = @floatFromInt(rt.texture.width);
                const th: f32 = @floatFromInt(rt.texture.height);
                const scale = @min(vw / tw, vh / th);
                rl.DrawTexturePro(
                    rt.texture,
                    .{ .x = 0, .y = 0, .width = tw, .height = -th },
                    .{
                        .x = (vw - tw * scale) / 2,
                        .y = (vh - th * scale) / 2,
                        .width = tw * scale,
                        .height = th * scale,
                    },
                    .{ .x = 0, .y = 0 },
                    0,
                    rl.WHITE,
                );
            }
        }
    }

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

    // 2D overlay pass.
    var target_open = false;
    for (e.draw.items.items) |item| {
        const col = toColor(item.color);
        switch (item.kind) {
            .target_begin => {
                if (target_open) rl.EndTextureMode();
                if (h.ui_host.renderTextureOf(item.handle)) |rt| {
                    rl.BeginTextureMode(rt);
                    rl.ClearBackground(col);
                    target_open = true;
                } else {
                    target_open = false;
                }
            },
            .target_end => {
                if (target_open) {
                    rl.EndTextureMode();
                    target_open = false;
                }
            },
            .text => rl.DrawText(item.text.ptr, item.pixels[0], item.pixels[1], item.pixels[2], col),
            .text_ex => {
                const font = if (item.handle == 0)
                    rl.GetFontDefault()
                else
                    h.ui_host.fonts.get(item.handle) orelse continue;
                rl.DrawTextEx(font, item.text.ptr, .{ .x = item.pos[0], .y = item.pos[1] }, item.params[0], item.params[1], col);
            },
            .texture => {
                const texture = h.ui_host.textureOf(item.handle) orelse continue;
                const src: rl.Rectangle = if (item.src[2] > 0)
                    .{ .x = item.src[0], .y = item.src[1], .width = item.src[2], .height = item.src[3] }
                else
                    .{ .x = 0, .y = 0, .width = @floatFromInt(texture.width), .height = @floatFromInt(texture.height) };
                // raylib treats dest.x/y as the pivot and subtracts origin
                // for the top-left; shift so our pos stays the top-left and
                // rotation turns around pos + origin.
                rl.DrawTexturePro(
                    texture,
                    src,
                    .{
                        .x = item.pos[0] + item.origin[0],
                        .y = item.pos[1] + item.origin[1],
                        .width = item.params[0],
                        .height = item.params[1],
                    },
                    .{ .x = item.origin[0], .y = item.origin[1] },
                    item.params[2],
                    col,
                );
            },
            .circle => rl.DrawCircleV(toV2(.{ item.pos[0], item.pos[1] }), item.params[0], col),
            .circle_wires => rl.DrawCircleLinesV(.{ .x = item.pos[0], .y = item.pos[1] }, item.params[0], col),
            .ellipse => rl.DrawEllipseV(toV2(.{ item.pos[0], item.pos[1] }), item.params[0], item.params[1], col),
            .ellipse_wires => rl.DrawEllipseLinesV(toV2(.{ item.pos[0], item.pos[1] }), item.params[0], item.params[1], col),
            .line2d => {
                if (item.points.len >= 2) rl.DrawLineEx(toV2(item.points[0]), toV2(item.points[1]), item.params[0], col);
            },
            .triangle, .triangle_wires => {
                if (item.points.len < 3) continue;
                if (item.kind == .triangle) {
                    rl.DrawTriangle(toV2(item.points[0]), toV2(item.points[1]), toV2(item.points[2]), col);
                } else {
                    rl.DrawTriangleLines(toV2(item.points[0]), toV2(item.points[1]), toV2(item.points[2]), col);
                }
            },
            .polygon => {
                if (item.points.len < 3) continue;
                const pts: [*c]const rl.Vector2 = @ptrCast(item.points.ptr);
                rl.DrawTriangleFan(pts, @intCast(item.points.len), col);
            },
            .polygon_wires => {
                if (item.points.len < 3) continue;
                for (item.points, 0..) |point, i| {
                    const next = item.points[(i + 1) % item.points.len];
                    rl.DrawLineV(toV2(point), toV2(next), col);
                }
            },
            .spline => {
                const pts: [*c]const rl.Vector2 = @ptrCast(item.points.ptr);
                const count: c_int = @intCast(item.points.len);
                switch (item.pixels[0]) {
                    0 => rl.DrawSplineLinear(pts, count, item.params[0], col),
                    1 => rl.DrawSplineBasis(pts, count, item.params[0], col),
                    2 => rl.DrawSplineCatmullRom(pts, count, item.params[0], col),
                    3 => rl.DrawSplineBezierQuadratic(pts, count, item.params[0], col),
                    else => rl.DrawSplineBezierCubic(pts, count, item.params[0], col),
                }
            },
            .rectangle, .rectangle_wires => {
                const rect: rl.Rectangle = .{ .x = item.pos[0], .y = item.pos[1], .width = item.params[0], .height = item.params[1] };
                if (item.kind == .rectangle) {
                    rl.DrawRectangleRec(rect, col);
                } else {
                    rl.DrawRectangleLinesEx(rect, @max(1, item.params[2]), col);
                }
            },
            else => {},
        }
    }
    if (target_open) rl.EndTextureMode();

    const measured_fps: i32 = if (is_web and h.sctl.web_fps > 0) h.sctl.web_fps else @intCast(@max(0, rl.GetFPS()));
    if (opts.show_fps or fpsDebugEnabled()) {
        var fps_buf: [16]u8 = undefined;
        const fps_label = std.mem.printSentinel(&fps_buf, "FPS: {d}", .{measured_fps}, 0) catch "FPS";
        const fps_w = rl.MeasureText(fps_label.ptr, 18);
        const color = if (opts.show_fps) rl.RAYWHITE else rl.DARKGREEN;
        rl.DrawText(fps_label.ptr, rl.GetScreenWidth() - fps_w - 10, 10, 18, color);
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
            const hint = std.mem.printSentinel(&hint_buf, "hot-reload failed: {s}", .{msg}, 0) catch
                "hot-reload failed (see console)";
            rl.DrawText(hint.ptr, 10, opts.height - 52, 16, rl.RED);
        }
    }

    e.draw.clear();
    e.render.endFrame(@intCast(@max(0, measured_fps)));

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
    if (opts.resizable) rl.SetConfigFlags(rl.FLAG_WINDOW_RESIZABLE);
    rl.InitWindow(opts.width, opts.height, opts.title.ptr);
    var owned_store: ?*GltfStore = null;
    var owned_shader: ?rl.Shader = null;
    var owned_harness: ?*Harness = null;
    var owned_sctl: ?*SettingsHost = null;
    var owned_audio: ?*AudioHost = null;
    var owned_ui: ?*UiHost = null;
    defer shutdown(e, owned_store, owned_shader, owned_harness, owned_sctl, owned_audio, owned_ui);
    if (!rl.IsWindowReady()) return error.WindowInitFailed;
    rl.InitAudioDevice();
    if (!rl.IsAudioDeviceReady()) eng.fbl.logLine("fabula: audio device unavailable\n");
    // Web uses the rAF loop for pacing, so disable raylib's frame delay.
    const boot_cap = targetFps();
    if (is_web) {
        rl.SetTargetFPS(0);
    } else {
        rl.SetTargetFPS(boot_cap);
    }
    e.settings.setFpsCap(boot_cap); // hook not installed yet: records only
    e.settings.setViewport(@intCast(rl.GetScreenWidth()), @intCast(rl.GetScreenHeight()));

    const sctl = try fblAlloc().create(SettingsHost);
    owned_sctl = sctl;
    sctl.* = .{};
    e.settings.setHooks(.{
        .ctx = @ptrCast(sctl),
        .setResolution = SettingsHost.setResolution,
        .setFpsCap = SettingsHost.setFpsCap,
    });
    // The engine recorded the boot cap earlier; with the hook live,
    // re-state it so the web skip accumulator engages at boot (same
    // default as the native binary).
    e.settings.setFpsCap(boot_cap);

    const lit = lit_shader.load();
    if (lit.id == 0) return error.ShaderLoadFailed;
    owned_shader = lit;
    const unlit = opts.unlit or envFlag("FABULA_UNLIT");
    lit_shader.setConfig(lit, if (unlit) lit_shader.unlit_config else lit_shader.default_config);

    // Heap store: the harness (and on web the rAF callback) must see it
    // for the whole run; stack locals would dangle on web.
    const store = try fblAlloc().create(GltfStore);
    store.* = .{ .lit = lit, .material_locs = lit_shader.materialLocs(lit) };
    owned_store = store;
    const audio_host = try fblAlloc().create(AudioHost);
    audio_host.* = AudioHost.init();
    owned_audio = audio_host;
    e.audio.setHooks(audio_host.hooks());
    const ui_host = try fblAlloc().create(UiHost);
    ui_host.* = UiHost.init();
    owned_ui = ui_host;
    store.ui = ui_host;
    e.ui.setHooks(ui_host.hooks());
    e.assets.setLoader(.{
        .ctx = @ptrCast(store),
        .load = GltfStore.load,
        .unload = GltfStore.unload,
        .bounds = GltfStore.bounds,
        .geometry = GltfStore.geometry,
    });
    e.assets.setAnimHooks(.{
        .ctx = @ptrCast(store),
        .count = GltfStore.animCount,
        .frame = GltfStore.animFrame,
        .play = GltfStore.animPlay,
        .info = GltfStore.animInfo,
    });
    e.assets.setGenHooks(.{ .ctx = @ptrCast(store), .gen = GltfStore.gen });
    e.assets.setBakeHooks(.{ .ctx = @ptrCast(store), .bake = GltfStore.bake });
    e.assets.setMeshHooks(.{
        .ctx = @ptrCast(store),
        .create = GltfStore.meshCreate,
        .update = GltfStore.meshUpdate,
    });
    e.assets.cubicmap_loader = .{ .ctx = @ptrCast(store), .load = GltfStore.loadCubicmap };
    e.effects.setHooks(.{
        .ctx = @ptrCast(store),
        .load = GltfStore.shaderLoad,
        .unload = GltfStore.shaderUnload,
        .set_uniform = GltfStore.shaderUniform,
    });

    // Save storage: native files under FABULA_SAVE_DIR (default save/);
    // web localStorage behind a per-game prefix derived from the scripts
    // root so examples sharing an origin do not collide.
    if (comptime is_web) {
        var prefix_buf: [512]u8 = undefined;
        const prefix = std.mem.printSentinel(&prefix_buf, "fabula:{s}:", .{opts.scripts}, 0) catch
            return error.OutOfMemory;
        storage_host.installWeb(@constCast(&e), prefix);
    } else {
        const save_dir = getenv("FABULA_SAVE_DIR");
        try e.storage.setDir(if (save_dir) |dir| std.mem.span(dir) else "save");
    }

    if (opts.setup) |setup| try setup(@constCast(&e));

    _ = try e.evalFile(main_path);

    // Per-run state shared by the frame body. On web this lives on the
    // heap for the page's lifetime: the rAF main loop never returns from
    // run(), so neither stack locals nor run-time teardown exist there.
    const h = try fblAlloc().create(Harness);
    owned_harness = h;
    h.* = .{
        .opts = opts,
        .e = e,
        .store = store,
        .audio_host = audio_host,
        .ui_host = ui_host,
        .lit = lit,
        .sctl = sctl,
        .shadow_on = !opts.unlit and render_shadow.knobEnabled(),
        .shadow_locs = lit_shader.shadowLocs(lit),
        .material_locs = lit_shader.materialLocs(lit),
        .shot = if (is_web) null else shotArgs(),
        .unlit = unlit,
    };
    _ = h.fx_sky.init();
    _ = h.fx_post.init();
    lit_shader.setShadow(lit, h.shadow_locs, ident_mat, 0.0, false);

    if (is_web) {
        emscripten_request_animation_frame_loop(&webFrame, h);
        emscripten_exit_with_live_runtime();
    }

    while (!rl.WindowShouldClose() and !e.shouldQuit()) {
        frameOnce(h, 0);
        if (h.shot) |s| {
            if (h.frames >= s.frames) {
                rlDrawRenderBatchActive();
                rl.TakeScreenshot(s.path.ptr);
                break;
            }
        }
    }
}

fn shutdown(e: eng.Engine, store: ?*GltfStore, shader: ?rl.Shader, harness: ?*Harness, sctl: ?*SettingsHost, audio_host: ?*AudioHost, ui_host: ?*UiHost) void {
    e.shutdown();
    if (ui_host) |u| {
        u.deinit();
        fblAlloc().destroy(u);
    }
    if (audio_host) |a| {
        a.deinit();
        fblAlloc().destroy(a);
    }
    if (harness) |h| {
        if (h.capture_requested) setPointerCapture(false);
        if (h.post_rt) |rt| rl.UnloadRenderTexture(rt);
        h.fx_sky.deinit();
        h.fx_post.deinit();
        if (h.shadow_pass) |*pass| pass.deinit();
        fblAlloc().destroy(h);
    }
    if (sctl) |s| {
        if (s.rt) |rt| rl.UnloadRenderTexture(rt);
        fblAlloc().destroy(s);
    }
    if (store) |s| {
        {
            var it = s.morph_bases.valueIterator();
            while (it.next()) |base| GltfStore.freeMorphBase(base);
        }
        s.morph_bases.deinit(fblAlloc());
        s.models.deinit(fblAlloc());
        s.bakes.deinit(fblAlloc());
        s.anims.deinit(fblAlloc());
        {
            var it = s.textures.iterator();
            while (it.next()) |kv| {
                rl.UnloadTexture(kv.value_ptr.*);
                fblAlloc().free(kv.key_ptr.*);
            }
        }
        s.textures.deinit(fblAlloc());
        {
            var it = s.shaders.valueIterator();
            while (it.next()) |sh| rl.UnloadShader(sh.*);
        }
        s.shaders.deinit(fblAlloc());
        fblAlloc().destroy(s);
    }
    if (shader) |lit| rl.UnloadShader(lit);
    if (rl.IsAudioDeviceReady()) rl.CloseAudioDevice();
    if (rl.IsWindowReady()) rl.CloseWindow();
}
