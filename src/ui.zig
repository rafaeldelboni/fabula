const std = @import("std");

// UI asset handles (fonts and textures) and text layout behind the
// fbl.render/fbl.draw UI cfuns (docs/protocol.md). Pure module: raylib
// loading and glyph measurement run through host hooks so the engine
// suite stays raylib-free.

pub const FontEntry = struct {
    base_size: f32,
};

pub const TextureEntry = struct {
    width: f32,
    height: f32,
};

pub const ImageEntry = struct {
    width: u32,
    height: u32,
};

pub const RenderTextureEntry = struct {
    width: u32,
    height: u32,
};

pub const Filter = enum { point, bilinear, trilinear };
pub const Wrap = enum { repeat, clamp, mirror_repeat, mirror_clamp };

pub const TextureOptions = struct {
    filter: Filter = .bilinear,
    wrap: Wrap = .repeat,
    mipmaps: bool = false,
};

pub const ImageKind = enum {
    color,
    checkered,
    gradient_linear,
    gradient_radial,
    white_noise,
    perlin_noise,
    cellular,
    pixels,
};

pub const max_image_dim: i32 = 2048;
pub const max_render_texture_dim: i32 = 4096;

pub const ImageSpec = struct {
    kind: ImageKind,
    width: i32 = 0,
    height: i32 = 0,
    start: [4]u8 = .{ 255, 255, 255, 255 },
    end: [4]u8 = .{ 0, 0, 0, 255 },
    cells: [2]i32 = .{ 8, 8 },
    direction: i32 = 0,
    density: f32 = 0.5,
    factor: f32 = 0.5,
    offset: [2]i32 = .{ 0, 0 },
    scale: f32 = 1,
    tile_size: i32 = 8,
    pixels: []const u8 = &.{},

    pub fn valid(self: ImageSpec) bool {
        if (self.width < 1 or self.height < 1) return false;
        if (self.width > max_image_dim or self.height > max_image_dim) return false;
        return switch (self.kind) {
            .color => true,
            .checkered => self.cells[0] > 0 and self.cells[1] > 0,
            .gradient_linear => true,
            .gradient_radial => std.math.isFinite(self.density) and self.density >= 0 and self.density < 1,
            .white_noise => std.math.isFinite(self.factor) and self.factor >= 0 and self.factor <= 1,
            .perlin_noise => std.math.isFinite(self.scale) and self.scale > 0,
            .cellular => self.tile_size > 0 and self.tile_size <= self.width and self.tile_size <= self.height,
            .pixels => self.pixels.len == @as(usize, @intCast(self.width)) * @as(usize, @intCast(self.height)) * 4,
        };
    }
};

pub const Hooks = struct {
    ctx: *anyopaque,
    load_font: *const fn (ctx: *anyopaque, handle: u32, path: [:0]const u8, size: f32) bool,
    unload_font: *const fn (ctx: *anyopaque, handle: u32) void,
    load_texture: *const fn (ctx: *anyopaque, handle: u32, path: [:0]const u8, out_size: *[2]f32) bool,
    unload_texture: *const fn (ctx: *anyopaque, handle: u32) void,
    // Measures one line of text at the given pixel size and letter
    // spacing. Returns [width height]; height includes the font's line
    // extent for the requested size.
    measure: *const fn (ctx: *anyopaque, font: u32, text: []const u8, size: f32, spacing: f32) [2]f32,
    load_image: ?*const fn (ctx: *anyopaque, handle: u32, path: [:0]const u8, out_size: *[2]u32) bool = null,
    unload_image: ?*const fn (ctx: *anyopaque, handle: u32) void = null,
    gen_image: ?*const fn (ctx: *anyopaque, handle: u32, spec: ImageSpec, out_size: *[2]u32) bool = null,
    image_pixel: ?*const fn (ctx: *anyopaque, handle: u32, x: u32, y: u32) ?[4]u8 = null,
    set_image_pixel: ?*const fn (ctx: *anyopaque, handle: u32, x: u32, y: u32, color: [4]u8) bool = null,
    texture_from_image: ?*const fn (ctx: *anyopaque, handle: u32, image: u32, opts: TextureOptions) bool = null,
    update_texture: ?*const fn (ctx: *anyopaque, handle: u32, image: u32) bool = null,
    create_render_texture: ?*const fn (ctx: *anyopaque, handle: u32, w: u32, h: u32) bool = null,
    unload_render_texture: ?*const fn (ctx: *anyopaque, handle: u32) void = null,
};

pub const LoadError = error{ UiUnavailable, LoadFailed, InvalidArg, OutOfMemory };
pub const OpError = error{ UiUnavailable, UnknownHandle, InvalidArg, OutOfMemory };

pub const Align = enum { left, center, right };
pub const VAlign = enum { top, middle, bottom };

pub const LayoutOptions = struct {
    font: u32 = 0,
    size: f32,
    spacing: f32 = 1,
    line_height: f32 = 1.2,
    wrap_width: ?f32 = null,
};

pub const LayoutLine = struct {
    text: []const u8,
    width: f32,
};

pub const Layout = struct {
    lines: []const LayoutLine,
    width: f32,
    height: f32,
    line_step: f32,
    line_height: f32,
};

pub const min_ui_scale: f32 = 0.25;
pub const max_ui_scale: f32 = 8;

pub const State = struct {
    allocator: std.mem.Allocator,
    hooks: ?Hooks = null,
    fonts: std.AutoHashMapUnmanaged(u32, FontEntry) = .empty,
    textures: std.AutoHashMapUnmanaged(u32, TextureEntry) = .empty,
    images: std.AutoHashMapUnmanaged(u32, ImageEntry) = .empty,
    render_textures: std.AutoHashMapUnmanaged(u32, RenderTextureEntry) = .empty,
    next_handle: u32 = 1,
    ui_scale: f32 = 1,
    scene_target: ?u32 = null,

    pub fn init(allocator: std.mem.Allocator) State {
        return .{ .allocator = allocator };
    }

    pub fn setScale(self: *State, value: f32) bool {
        if (!(value >= min_ui_scale and value <= max_ui_scale and std.math.isFinite(value))) return false;
        self.ui_scale = value;
        return true;
    }

    pub fn scale(self: *const State) f32 {
        return self.ui_scale;
    }

    pub fn setHooks(self: *State, hooks: Hooks) void {
        self.hooks = hooks;
    }

    pub fn deinit(self: *State) void {
        if (self.hooks) |h| {
            var fonts = self.fonts.keyIterator();
            while (fonts.next()) |handle| h.unload_font(h.ctx, handle.*);
            var textures = self.textures.keyIterator();
            while (textures.next()) |handle| h.unload_texture(h.ctx, handle.*);
            if (h.unload_image) |unload| {
                var images = self.images.keyIterator();
                while (images.next()) |handle| unload(h.ctx, handle.*);
            }
            if (h.unload_render_texture) |unload| {
                var rts = self.render_textures.keyIterator();
                while (rts.next()) |handle| unload(h.ctx, handle.*);
            }
        }
        self.fonts.deinit(self.allocator);
        self.textures.deinit(self.allocator);
        self.images.deinit(self.allocator);
        self.render_textures.deinit(self.allocator);
        self.* = undefined;
    }

    fn nextHandle(self: *State) LoadError!u32 {
        if (self.next_handle == std.math.maxInt(u32)) return error.OutOfMemory;
        return self.next_handle;
    }

    pub fn loadFont(self: *State, path: [:0]const u8, size: f32) LoadError!u32 {
        if (!(size >= 1 and size <= 512 and std.math.isFinite(size))) return error.InvalidArg;
        const h = self.hooks orelse return error.UiUnavailable;
        const handle = try self.nextHandle();
        self.fonts.ensureUnusedCapacity(self.allocator, 1) catch return error.OutOfMemory;
        if (!h.load_font(h.ctx, handle, path, size)) return error.LoadFailed;
        self.fonts.putAssumeCapacityNoClobber(handle, .{ .base_size = size });
        self.next_handle += 1;
        return handle;
    }

    pub fn unloadFont(self: *State, handle: u32) OpError!void {
        const h = self.hooks orelse return error.UiUnavailable;
        const removed = self.fonts.fetchRemove(handle) orelse return error.UnknownHandle;
        _ = removed;
        h.unload_font(h.ctx, handle);
    }

    pub fn loadTexture(self: *State, path: [:0]const u8) LoadError!u32 {
        const h = self.hooks orelse return error.UiUnavailable;
        const handle = try self.nextHandle();
        self.textures.ensureUnusedCapacity(self.allocator, 1) catch return error.OutOfMemory;
        var size: [2]f32 = .{ 0, 0 };
        if (!h.load_texture(h.ctx, handle, path, &size)) return error.LoadFailed;
        if (!(size[0] > 0 and size[1] > 0 and std.math.isFinite(size[0]) and std.math.isFinite(size[1]))) {
            h.unload_texture(h.ctx, handle);
            return error.LoadFailed;
        }
        self.textures.putAssumeCapacityNoClobber(handle, .{ .width = size[0], .height = size[1] });
        self.next_handle += 1;
        return handle;
    }

    pub fn unloadTexture(self: *State, handle: u32) OpError!void {
        const h = self.hooks orelse return error.UiUnavailable;
        const removed = self.textures.fetchRemove(handle) orelse return error.UnknownHandle;
        _ = removed;
        h.unload_texture(h.ctx, handle);
    }

    pub fn loadImage(self: *State, path: [:0]const u8) LoadError!u32 {
        const h = self.hooks orelse return error.UiUnavailable;
        const load = h.load_image orelse return error.UiUnavailable;
        const handle = try self.nextHandle();
        self.images.ensureUnusedCapacity(self.allocator, 1) catch return error.OutOfMemory;
        var size: [2]u32 = .{ 0, 0 };
        if (!load(h.ctx, handle, path, &size)) return error.LoadFailed;
        if (size[0] == 0 or size[1] == 0 or size[0] > max_image_dim or size[1] > max_image_dim) {
            if (h.unload_image) |unload| unload(h.ctx, handle);
            return error.LoadFailed;
        }
        self.images.putAssumeCapacityNoClobber(handle, .{ .width = size[0], .height = size[1] });
        self.next_handle += 1;
        return handle;
    }

    pub fn unloadImage(self: *State, handle: u32) OpError!void {
        const h = self.hooks orelse return error.UiUnavailable;
        const removed = self.images.fetchRemove(handle) orelse return error.UnknownHandle;
        _ = removed;
        if (h.unload_image) |unload| unload(h.ctx, handle);
    }

    pub fn genImage(self: *State, spec: ImageSpec) LoadError!u32 {
        if (!spec.valid()) return error.InvalidArg;
        const h = self.hooks orelse return error.UiUnavailable;
        const gen = h.gen_image orelse return error.UiUnavailable;
        const handle = try self.nextHandle();
        self.images.ensureUnusedCapacity(self.allocator, 1) catch return error.OutOfMemory;
        var size: [2]u32 = .{ @intCast(spec.width), @intCast(spec.height) };
        if (!gen(h.ctx, handle, spec, &size)) return error.LoadFailed;
        if (size[0] == 0 or size[1] == 0) {
            if (h.unload_image) |unload| unload(h.ctx, handle);
            return error.LoadFailed;
        }
        self.images.putAssumeCapacityNoClobber(handle, .{ .width = size[0], .height = size[1] });
        self.next_handle += 1;
        return handle;
    }

    pub fn imageSize(self: *const State, handle: u32) ?[2]u32 {
        const entry = self.images.get(handle) orelse return null;
        return .{ entry.width, entry.height };
    }

    pub fn imagePixel(self: *const State, handle: u32, x: u32, y: u32) OpError![4]u8 {
        const entry = self.images.get(handle) orelse return error.UnknownHandle;
        if (x >= entry.width or y >= entry.height) return error.InvalidArg;
        const h = self.hooks orelse return error.UiUnavailable;
        const pixel = h.image_pixel orelse return error.UiUnavailable;
        return pixel(h.ctx, handle, x, y) orelse error.InvalidArg;
    }

    pub fn setImagePixel(self: *State, handle: u32, x: u32, y: u32, color: [4]u8) OpError!void {
        const entry = self.images.get(handle) orelse return error.UnknownHandle;
        if (x >= entry.width or y >= entry.height) return error.InvalidArg;
        const h = self.hooks orelse return error.UiUnavailable;
        const set = h.set_image_pixel orelse return error.UiUnavailable;
        if (!set(h.ctx, handle, x, y, color)) return error.InvalidArg;
    }

    pub fn imageToTexture(self: *State, image: u32, opts: TextureOptions) LoadError!u32 {
        const entry = self.images.get(image) orelse return error.InvalidArg;
        const h = self.hooks orelse return error.UiUnavailable;
        const create = h.texture_from_image orelse return error.UiUnavailable;
        const handle = try self.nextHandle();
        self.textures.ensureUnusedCapacity(self.allocator, 1) catch return error.OutOfMemory;
        if (!create(h.ctx, handle, image, opts)) return error.LoadFailed;
        self.textures.putAssumeCapacityNoClobber(handle, .{
            .width = @floatFromInt(entry.width),
            .height = @floatFromInt(entry.height),
        });
        self.next_handle += 1;
        return handle;
    }

    pub fn updateTexture(self: *State, handle: u32, image: u32) OpError!void {
        const tex = self.textures.get(handle) orelse
            return if (self.render_textures.contains(handle)) error.InvalidArg else error.UnknownHandle;
        const img = self.images.get(image) orelse return error.UnknownHandle;
        if (tex.width != @as(f32, @floatFromInt(img.width)) or
            tex.height != @as(f32, @floatFromInt(img.height))) return error.InvalidArg;
        const h = self.hooks orelse return error.UiUnavailable;
        const update = h.update_texture orelse return error.UiUnavailable;
        if (!update(h.ctx, handle, image)) return error.InvalidArg;
    }

    pub fn createRenderTexture(self: *State, w: u32, h: u32) LoadError!u32 {
        if (w < 1 or h < 1 or w > max_render_texture_dim or h > max_render_texture_dim) return error.InvalidArg;
        const hooks = self.hooks orelse return error.UiUnavailable;
        const create = hooks.create_render_texture orelse return error.UiUnavailable;
        const handle = try self.nextHandle();
        self.render_textures.ensureUnusedCapacity(self.allocator, 1) catch return error.OutOfMemory;
        if (!create(hooks.ctx, handle, w, h)) return error.LoadFailed;
        self.render_textures.putAssumeCapacityNoClobber(handle, .{ .width = w, .height = h });
        self.next_handle += 1;
        return handle;
    }

    pub fn unloadRenderTexture(self: *State, handle: u32) OpError!void {
        const h = self.hooks orelse return error.UiUnavailable;
        const removed = self.render_textures.fetchRemove(handle) orelse return error.UnknownHandle;
        _ = removed;
        if (self.scene_target == handle) self.scene_target = null;
        if (h.unload_render_texture) |unload| unload(h.ctx, handle);
    }

    pub fn setSceneTarget(self: *State, handle: ?u32) OpError!void {
        if (handle) |id| {
            if (!self.render_textures.contains(id)) return error.UnknownHandle;
        }
        self.scene_target = handle;
    }

    pub fn fontExists(self: *const State, handle: u32) bool {
        return handle == 0 or self.fonts.contains(handle);
    }

    pub fn textureSize(self: *const State, handle: u32) ?[2]f32 {
        if (self.textures.get(handle)) |entry| return .{ entry.width, entry.height };
        const rt = self.render_textures.get(handle) orelse return null;
        return .{ @floatFromInt(rt.width), @floatFromInt(rt.height) };
    }

    pub fn isTextureHandle(self: *const State, handle: u32) bool {
        return self.textures.contains(handle) or self.render_textures.contains(handle);
    }

    pub fn isRenderTexture(self: *const State, handle: u32) bool {
        return self.render_textures.contains(handle);
    }

    pub fn measure(self: *const State, font: u32, text: []const u8, size: f32, spacing: f32) [2]f32 {
        if (text.len == 0) return .{ 0, 0 };
        if (self.hooks) |h| return h.measure(h.ctx, font, text, size, spacing);
        const count: f32 = @floatFromInt(utf8Count(text));
        return .{ count * size * 0.5, size };
    }

    pub fn layoutText(
        self: *const State,
        allocator: std.mem.Allocator,
        text: []const u8,
        opts: LayoutOptions,
        out: *std.ArrayListUnmanaged(LayoutLine),
    ) std.mem.Allocator.Error!Layout {
        if (text.len == 0) return .{ .lines = out.items, .width = 0, .height = 0, .line_step = 0, .line_height = 0 };
        const glyph_metrics = self.measure(opts.font, "Ag", opts.size, opts.spacing);
        const glyph_h = if (glyph_metrics[1] > 0) glyph_metrics[1] else opts.size;
        const line_step = glyph_h * opts.line_height;

        var start: usize = 0;
        while (true) {
            const end = std.mem.indexOfScalarPos(u8, text, start, '\n') orelse text.len;
            var para = text[start..end];
            if (para.len > 0 and para[para.len - 1] == '\r') para = para[0 .. para.len - 1];
            if (opts.wrap_width) |max_w| {
                try self.wrapParagraph(allocator, para, opts, max_w, out);
            } else {
                try self.appendLine(allocator, para, opts, out);
            }
            if (end == text.len) break;
            start = end + 1;
        }

        var width: f32 = 0;
        for (out.items) |line| width = @max(width, line.width);
        const count: f32 = @floatFromInt(out.items.len);
        const height = if (out.items.len == 0) 0 else (count - 1) * line_step + glyph_h;
        return .{
            .lines = out.items,
            .width = width,
            .height = height,
            .line_step = line_step,
            .line_height = glyph_h,
        };
    }

    fn appendLine(
        self: *const State,
        allocator: std.mem.Allocator,
        line: []const u8,
        opts: LayoutOptions,
        out: *std.ArrayListUnmanaged(LayoutLine),
    ) std.mem.Allocator.Error!void {
        const width = if (line.len == 0) 0 else self.measure(opts.font, line, opts.size, opts.spacing)[0];
        try out.append(allocator, .{ .text = line, .width = width });
    }

    fn wrapParagraph(
        self: *const State,
        allocator: std.mem.Allocator,
        para: []const u8,
        opts: LayoutOptions,
        max_w: f32,
        out: *std.ArrayListUnmanaged(LayoutLine),
    ) std.mem.Allocator.Error!void {
        const before = out.items.len;
        if (para.len == 0 or self.measure(opts.font, para, opts.size, opts.spacing)[0] <= max_w) {
            try self.appendLine(allocator, para, opts, out);
            return;
        }
        var cur_start: ?usize = null;
        var cur_end: usize = 0;
        var pos: usize = 0;
        while (pos < para.len) {
            while (pos < para.len and isSpace(para[pos])) pos += 1;
            if (pos >= para.len) break;
            const ws = pos;
            while (pos < para.len and !isSpace(para[pos])) pos += 1;
            const we = pos;

            if (cur_start) |cs| {
                if (self.measure(opts.font, para[cs..we], opts.size, opts.spacing)[0] <= max_w) {
                    cur_end = we;
                    continue;
                }
                try self.appendLine(allocator, para[cs..cur_end], opts, out);
                cur_start = null;
            }
            if (self.measure(opts.font, para[ws..we], opts.size, opts.spacing)[0] <= max_w) {
                cur_start = ws;
                cur_end = we;
                continue;
            }
            var chunk_start = ws;
            var k = ws;
            while (k < we) {
                const next = @min(k + utf8SeqLen(para[k]), we);
                if (k > chunk_start and
                    self.measure(opts.font, para[chunk_start..next], opts.size, opts.spacing)[0] > max_w)
                {
                    try self.appendLine(allocator, para[chunk_start..k], opts, out);
                    chunk_start = k;
                }
                k = next;
            }
            if (chunk_start < we) {
                cur_start = chunk_start;
                cur_end = we;
            }
        }
        if (cur_start) |cs| try self.appendLine(allocator, para[cs..cur_end], opts, out);
        if (out.items.len == before) {
            try self.appendLine(allocator, "", opts, out);
        }
    }
};

fn isSpace(byte: u8) bool {
    return byte == ' ' or byte == '\t';
}

fn utf8SeqLen(first: u8) usize {
    if (first < 0x80) return 1;
    if (first & 0xE0 == 0xC0) return 2;
    if (first & 0xF0 == 0xE0) return 3;
    if (first & 0xF8 == 0xF0) return 4;
    return 1;
}

fn utf8Count(text: []const u8) usize {
    var i: usize = 0;
    var count: usize = 0;
    while (i < text.len) {
        i += @min(utf8SeqLen(text[i]), text.len - i);
        count += 1;
    }
    return count;
}

// --- tests ---

const testing = std.testing;

pub const TestHooks = struct {
    loaded_font: ?u32 = null,
    loaded_font_size: f32 = 0,
    loaded_texture: ?u32 = null,
    unloaded_font: ?u32 = null,
    unloaded_texture: ?u32 = null,
    unloaded_image: ?u32 = null,
    unloaded_rt: ?u32 = null,
    fail_font: bool = false,
    fail_texture: bool = false,
    fail_image: bool = false,
    char_width: f32 = 8,
    line_height: f32 = 10,

    pub fn hooks(self: *TestHooks) Hooks {
        return .{
            .ctx = @ptrCast(self),
            .load_font = loadFont,
            .unload_font = unloadFont,
            .load_texture = loadTexture,
            .unload_texture = unloadTexture,
            .measure = measure,
            .load_image = loadImage,
            .unload_image = unloadImage,
            .gen_image = genImage,
            .image_pixel = imagePixel,
            .set_image_pixel = setImagePixel,
            .texture_from_image = textureFromImage,
            .update_texture = updateTexture,
            .create_render_texture = createRenderTexture,
            .unload_render_texture = unloadRenderTexture,
        };
    }

    fn loadFont(ctx: *anyopaque, handle: u32, path: [:0]const u8, size: f32) bool {
        const self: *TestHooks = @ptrCast(@alignCast(ctx));
        if (self.fail_font or std.mem.endsWith(u8, path, "missing.ttf")) return false;
        self.loaded_font = handle;
        self.loaded_font_size = size;
        return true;
    }

    fn unloadFont(ctx: *anyopaque, handle: u32) void {
        const self: *TestHooks = @ptrCast(@alignCast(ctx));
        self.unloaded_font = handle;
    }

    fn loadTexture(ctx: *anyopaque, handle: u32, path: [:0]const u8, out_size: *[2]f32) bool {
        const self: *TestHooks = @ptrCast(@alignCast(ctx));
        if (self.fail_texture or std.mem.endsWith(u8, path, "missing.png")) return false;
        self.loaded_texture = handle;
        out_size.* = .{ 64, 32 };
        return true;
    }

    fn unloadTexture(ctx: *anyopaque, handle: u32) void {
        const self: *TestHooks = @ptrCast(@alignCast(ctx));
        self.unloaded_texture = handle;
    }

    fn measure(ctx: *anyopaque, _: u32, text: []const u8, _: f32, _: f32) [2]f32 {
        const self: *TestHooks = @ptrCast(@alignCast(ctx));
        return .{ @as(f32, @floatFromInt(utf8Count(text))) * self.char_width, self.line_height };
    }

    fn loadImage(ctx: *anyopaque, handle: u32, path: [:0]const u8, out_size: *[2]u32) bool {
        const self: *TestHooks = @ptrCast(@alignCast(ctx));
        if (self.fail_image or std.mem.endsWith(u8, path, "missing.png")) return false;
        self.loaded_texture = handle;
        out_size.* = .{ 64, 32 };
        return true;
    }

    fn unloadImage(ctx: *anyopaque, handle: u32) void {
        const self: *TestHooks = @ptrCast(@alignCast(ctx));
        self.unloaded_image = handle;
    }

    fn genImage(_: *anyopaque, _: u32, spec: ImageSpec, out_size: *[2]u32) bool {
        out_size.* = .{ @intCast(spec.width), @intCast(spec.height) };
        return true;
    }

    fn imagePixel(_: *anyopaque, _: u32, _: u32, _: u32) ?[4]u8 {
        return .{ 10, 20, 30, 255 };
    }

    fn setImagePixel(_: *anyopaque, _: u32, _: u32, _: u32, _: [4]u8) bool {
        return true;
    }

    fn textureFromImage(_: *anyopaque, _: u32, _: u32, _: TextureOptions) bool {
        return true;
    }

    fn updateTexture(_: *anyopaque, _: u32, _: u32) bool {
        return true;
    }

    fn createRenderTexture(_: *anyopaque, _: u32, _: u32, _: u32) bool {
        return true;
    }

    fn unloadRenderTexture(ctx: *anyopaque, handle: u32) void {
        const self: *TestHooks = @ptrCast(@alignCast(ctx));
        self.unloaded_rt = handle;
    }
};

test "ui state loads fonts and textures through hooks" {
    var stub = TestHooks{};
    var st = State.init(testing.allocator);
    defer st.deinit();
    st.setHooks(stub.hooks());

    const font = try st.loadFont("fonts/demo.ttf", 32);
    const tex = try st.loadTexture("sprites/sheet.png");
    try testing.expectEqual(@as(u32, 1), font);
    try testing.expectEqual(@as(u32, 2), tex);
    try testing.expectEqual(@as(?u32, font), stub.loaded_font);
    try testing.expectEqual(@as(f32, 32), stub.loaded_font_size);
    try testing.expectEqual(@as(?[2]f32, .{ 64, 32 }), st.textureSize(tex));
    try testing.expect(st.fontExists(font));
    try testing.expect(st.fontExists(0));
    try testing.expect(!st.fontExists(tex));
    try testing.expectError(error.LoadFailed, st.loadFont("missing.ttf", 16));
    try testing.expectError(error.LoadFailed, st.loadTexture("missing.png"));
    try testing.expectError(error.InvalidArg, st.loadFont("fonts/demo.ttf", 0));
    try testing.expectError(error.InvalidArg, st.loadFont("fonts/demo.ttf", 4096));

    try st.unloadFont(font);
    try testing.expectEqual(@as(?u32, font), stub.unloaded_font);
    try testing.expectError(error.UnknownHandle, st.unloadFont(font));
    try st.unloadTexture(tex);
    try testing.expectEqual(@as(?u32, tex), stub.unloaded_texture);
    try testing.expectError(error.UnknownHandle, st.unloadTexture(tex));
}

test "ui state fails cleanly without hooks" {
    var st = State.init(testing.allocator);
    defer st.deinit();
    try testing.expectError(error.UiUnavailable, st.loadFont("fonts/demo.ttf", 16));
    try testing.expectError(error.UiUnavailable, st.loadTexture("sprites/sheet.png"));
    const m = st.measure(0, "abcd", 16, 1);
    try testing.expectEqual(@as(f32, 32), m[0]);
    try testing.expectEqual(@as(f32, 16), m[1]);
}

test "text layout wraps words, breaks long words, and measures alignment sizes" {
    var stub = TestHooks{ .char_width = 8, .line_height = 10 };
    var st = State.init(testing.allocator);
    defer st.deinit();
    st.setHooks(stub.hooks());
    const font = try st.loadFont("fonts/demo.ttf", 16);

    var lines: std.ArrayListUnmanaged(LayoutLine) = .empty;
    defer lines.deinit(testing.allocator);
    // 40px wrap holds five 8px characters per line.
    const layout = try st.layoutText(testing.allocator, "one two three four", .{
        .font = font,
        .size = 16,
        .line_height = 2,
        .wrap_width = 40,
    }, &lines);
    try testing.expectEqual(@as(usize, 4), layout.lines.len);
    try testing.expectEqualStrings("one", layout.lines[0].text);
    try testing.expectEqualStrings("two", layout.lines[1].text);
    try testing.expectEqualStrings("three", layout.lines[2].text);
    try testing.expectEqualStrings("four", layout.lines[3].text);
    try testing.expectEqual(@as(f32, 40), layout.width);
    try testing.expectEqual(@as(f32, 10), layout.line_height);
    try testing.expectEqual(@as(f32, 20), layout.line_step);
    try testing.expectEqual(@as(f32, 70), layout.height);

    lines.clearRetainingCapacity();
    const broken = try st.layoutText(testing.allocator, "abcdefgh", .{
        .font = font,
        .size = 16,
        .wrap_width = 24,
    }, &lines);
    try testing.expectEqual(@as(usize, 3), broken.lines.len);
    try testing.expectEqualStrings("abc", broken.lines[0].text);
    try testing.expectEqualStrings("gh", broken.lines[2].text);

    lines.clearRetainingCapacity();
    const hard = try st.layoutText(testing.allocator, "a\n\nb", .{ .font = font, .size = 16 }, &lines);
    try testing.expectEqual(@as(usize, 3), hard.lines.len);
    try testing.expectEqualStrings("", hard.lines[1].text);
    try testing.expectEqual(@as(f32, 8), hard.width);
}
