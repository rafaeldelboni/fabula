const std = @import("std");
const fbl = @import("fbl.zig");

// Global visual-effect state behind the fbl.render/ cfuns (docs/protocol.md):
// custom shader handles, fog, skybox, and post-processing settings. Pure
// module: GPU work and uniform uploads run through host hooks so the engine
// suite stays raylib-free.

pub const UniformKind = enum(u8) { float, vec2, vec3, vec4 };

pub const ShaderHooks = struct {
    ctx: *anyopaque,
    load: *const fn (ctx: *anyopaque, handle: u32, vs: [:0]const u8, fs: [:0]const u8) bool,
    unload: *const fn (ctx: *anyopaque, handle: u32) void,
    set_uniform: *const fn (ctx: *anyopaque, handle: u32, name: []const u8, kind: UniformKind, values: [4]f32) void,
};

pub const Tonemap = enum { none, reinhard, aces };

pub const Fog = struct {
    enabled: bool = false,
    color: [3]f32 = .{ 0.5, 0.6, 0.7 },
    density: f32 = 0,
    start: f32 = 0,
};

pub const Skybox = struct {
    enabled: bool = false,
    texture: ?[]u8 = null,
    texture_handle: ?u32 = null,
    top: [3]f32 = .{ 0.2, 0.45, 0.75 },
    horizon: [3]f32 = .{ 0.65, 0.75, 0.8 },
    bottom: [3]f32 = .{ 0.12, 0.14, 0.16 },
};

pub const Post = struct {
    tonemap: Tonemap = .none,
    bloom: f32 = 0,
    fxaa: bool = false,
    shader: ?u32 = null,

    pub fn enabled(self: Post) bool {
        return self.tonemap != .none or self.bloom > 0 or self.fxaa or self.shader != null;
    }
};

pub const ShaderEntry = struct {
    vs: [:0]u8,
    fs: [:0]u8,
};

pub const LoadError = error{ LoadFailed, OutOfMemory };

pub const State = struct {
    allocator: std.mem.Allocator,
    next_shader: u32 = 1,
    shaders: std.AutoHashMapUnmanaged(u32, ShaderEntry) = .empty,
    hooks: ?ShaderHooks = null,
    fog: Fog = .{},
    skybox: Skybox = .{},
    post: Post = .{},

    pub fn init(allocator: std.mem.Allocator) State {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *State) void {
        var it = self.shaders.iterator();
        while (it.next()) |kv| {
            if (self.hooks) |h| h.unload(h.ctx, kv.key_ptr.*);
            self.allocator.free(kv.value_ptr.vs);
            self.allocator.free(kv.value_ptr.fs);
        }
        self.shaders.deinit(self.allocator);
        if (self.skybox.texture) |path| self.allocator.free(path);
        self.* = undefined;
    }

    pub fn setHooks(self: *State, hooks: ShaderHooks) void {
        self.hooks = hooks;
    }

    pub fn existsShader(self: *const State, handle: u32) bool {
        return self.shaders.contains(handle);
    }

    pub fn loadShader(self: *State, vs_path: []const u8, fs_path: []const u8) LoadError!u32 {
        const hooks = self.hooks orelse return error.LoadFailed;
        const vs_raw = fbl.readFile(self.allocator, vs_path) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return error.LoadFailed,
        };
        defer self.allocator.free(vs_raw);
        const fs_raw = fbl.readFile(self.allocator, fs_path) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return error.LoadFailed,
        };
        defer self.allocator.free(fs_raw);
        if (vs_raw.len == 0 or fs_raw.len == 0) return error.LoadFailed;

        const vs = try self.allocator.dupeSentinel(u8, vs_raw, 0);
        errdefer self.allocator.free(vs);
        const fs = try self.allocator.dupeSentinel(u8, fs_raw, 0);
        errdefer self.allocator.free(fs);

        const handle = self.next_shader;
        try self.shaders.ensureUnusedCapacity(self.allocator, 1);
        if (!hooks.load(hooks.ctx, handle, vs, fs)) return error.LoadFailed;
        self.shaders.putAssumeCapacityNoClobber(handle, .{ .vs = vs, .fs = fs });
        self.next_shader += 1;
        return handle;
    }

    pub fn unloadShader(self: *State, handle: u32) bool {
        const entry = self.shaders.fetchRemove(handle) orelse return false;
        if (self.hooks) |hooks| hooks.unload(hooks.ctx, handle);
        self.allocator.free(entry.value.vs);
        self.allocator.free(entry.value.fs);
        return true;
    }

    pub fn setUniform(self: *State, handle: u32, name: []const u8, kind: UniformKind, values: [4]f32) bool {
        if (!self.shaders.contains(handle)) return false;
        const hooks = self.hooks orelse return false;
        hooks.set_uniform(hooks.ctx, handle, name, kind, values);
        return true;
    }

    pub fn setSkyboxTexture(self: *State, texture: ?[]const u8) std.mem.Allocator.Error!void {
        const owned: ?[]u8 = if (texture) |path| try self.allocator.dupe(u8, path) else null;
        if (self.skybox.texture) |old| self.allocator.free(old);
        self.skybox.texture = owned;
    }
};

test "shader handles load, set uniforms, and unload through hooks" {
    const H = struct {
        var loaded: u32 = 0;
        var unloaded: u32 = 0;
        var got_name: [32]u8 = undefined;
        var got_len: usize = 0;
        var got_kind: UniformKind = .float;
        fn load(_: *anyopaque, handle: u32, _: [:0]const u8, _: [:0]const u8) bool {
            loaded = handle;
            return true;
        }
        fn unload(_: *anyopaque, handle: u32) void {
            unloaded = handle;
        }
        fn uniform(_: *anyopaque, _: u32, name: []const u8, kind: UniformKind, _: [4]f32) void {
            got_len = name.len;
            @memcpy(got_name[0..name.len], name);
            got_kind = kind;
        }
    };
    var st = State.init(std.testing.allocator);
    defer st.deinit();
    st.setHooks(.{ .ctx = @ptrCast(&st), .load = H.load, .unload = H.unload, .set_uniform = H.uniform });

    // Missing files fail cleanly; real files load through the hook.
    try std.testing.expectError(error.LoadFailed, st.loadShader("scripts/missing.janet", "scripts/missing.janet"));
    const handle = try st.loadShader("examples/effects-demo/assets/custom.vs", "examples/effects-demo/assets/custom.fs");
    try std.testing.expectEqual(@as(u32, 1), handle);
    try std.testing.expectEqual(@as(u32, 1), H.loaded);
    try std.testing.expect(st.existsShader(handle));
    try std.testing.expect(st.setUniform(handle, "pulse", .float, .{ 0.5, 0, 0, 0 }));
    try std.testing.expectEqualStrings("pulse", H.got_name[0..H.got_len]);
    try std.testing.expectEqual(UniformKind.float, H.got_kind);
    try std.testing.expect(st.unloadShader(handle));
    try std.testing.expectEqual(@as(u32, 1), H.unloaded);
    try std.testing.expect(!st.existsShader(handle));
    try std.testing.expect(!st.unloadShader(handle));
}
