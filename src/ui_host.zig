const std = @import("std");
const rl = @import("raylib_h");
const eng = @import("engine");

// Raylib-side UI adapter behind the engine's fbl.render/fbl.draw font
// and texture hooks: owns Font/Texture2D objects and measures lines.

extern fn malloc(size: usize) ?*anyopaque;
extern fn free(ptr: ?*anyopaque) void;

fn colorOf(c: [4]u8) rl.Color {
    return .{ .r = c[0], .g = c[1], .b = c[2], .a = c[3] };
}

pub const UiHost = struct {
    fonts: std.AutoHashMapUnmanaged(u32, rl.Font) = .empty,
    textures: std.AutoHashMapUnmanaged(u32, rl.Texture2D) = .empty,
    images: std.AutoHashMapUnmanaged(u32, rl.Image) = .empty,
    render_textures: std.AutoHashMapUnmanaged(u32, rl.RenderTexture) = .empty,

    fn alloc() std.mem.Allocator {
        return eng.fbl.allocator;
    }

    pub fn init() UiHost {
        return .{};
    }

    pub fn deinit(self: *UiHost) void {
        var fi = self.fonts.valueIterator();
        while (fi.next()) |font| rl.UnloadFont(font.*);
        var ti = self.textures.valueIterator();
        while (ti.next()) |texture| rl.UnloadTexture(texture.*);
        var ii = self.images.valueIterator();
        while (ii.next()) |image| rl.UnloadImage(image.*);
        var ri = self.render_textures.valueIterator();
        while (ri.next()) |rt| rl.UnloadRenderTexture(rt.*);
        self.fonts.deinit(alloc());
        self.textures.deinit(alloc());
        self.images.deinit(alloc());
        self.render_textures.deinit(alloc());
        self.* = undefined;
    }

    pub fn textureOf(self: *UiHost, handle: u32) ?rl.Texture2D {
        if (self.textures.get(handle)) |texture| return texture;
        if (self.render_textures.get(handle)) |rt| return rt.texture;
        return null;
    }

    pub fn renderTextureOf(self: *UiHost, handle: u32) ?rl.RenderTexture {
        return self.render_textures.get(handle);
    }

    pub fn hooks(self: *UiHost) eng.ui.Hooks {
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

    fn selfOf(ctx: *anyopaque) *UiHost {
        return @ptrCast(@alignCast(ctx));
    }

    fn loadFont(ctx: *anyopaque, handle: u32, path: [:0]const u8, size: f32) bool {
        const self = selfOf(ctx);
        const font = rl.LoadFontEx(path.ptr, @intFromFloat(size), null, 0);
        if (!rl.IsFontValid(font)) return false;
        self.fonts.put(alloc(), handle, font) catch {
            rl.UnloadFont(font);
            return false;
        };
        return true;
    }

    fn unloadFont(ctx: *anyopaque, handle: u32) void {
        const self = selfOf(ctx);
        if (self.fonts.fetchRemove(handle)) |kv| rl.UnloadFont(kv.value);
    }

    fn loadTexture(ctx: *anyopaque, handle: u32, path: [:0]const u8, out_size: *[2]f32) bool {
        const self = selfOf(ctx);
        const texture = rl.LoadTexture(path.ptr);
        if (!rl.IsTextureValid(texture)) return false;
        self.textures.put(alloc(), handle, texture) catch {
            rl.UnloadTexture(texture);
            return false;
        };
        out_size.* = .{ @floatFromInt(texture.width), @floatFromInt(texture.height) };
        return true;
    }

    fn unloadTexture(ctx: *anyopaque, handle: u32) void {
        const self = selfOf(ctx);
        if (self.textures.fetchRemove(handle)) |kv| rl.UnloadTexture(kv.value);
    }

    fn loadImage(ctx: *anyopaque, handle: u32, path: [:0]const u8, out_size: *[2]u32) bool {
        const self = selfOf(ctx);
        var image = rl.LoadImage(path.ptr);
        if (!rl.IsImageValid(image)) return false;
        if (image.format != rl.PIXELFORMAT_UNCOMPRESSED_R8G8B8A8) {
            rl.ImageFormat(&image, rl.PIXELFORMAT_UNCOMPRESSED_R8G8B8A8);
        }
        out_size.* = .{ @intCast(image.width), @intCast(image.height) };
        self.images.put(alloc(), handle, image) catch {
            rl.UnloadImage(image);
            return false;
        };
        return true;
    }

    fn unloadImage(ctx: *anyopaque, handle: u32) void {
        const self = selfOf(ctx);
        if (self.images.fetchRemove(handle)) |kv| rl.UnloadImage(kv.value);
    }

    fn genImage(ctx: *anyopaque, handle: u32, spec: eng.ui.ImageSpec, out_size: *[2]u32) bool {
        const self = selfOf(ctx);
        const w: c_int = spec.width;
        const h: c_int = spec.height;
        var image: rl.Image = switch (spec.kind) {
            .color => rl.GenImageColor(w, h, colorOf(spec.start)),
            .checkered => rl.GenImageChecked(w, h, spec.cells[0], spec.cells[1], colorOf(spec.start), colorOf(spec.end)),
            .gradient_linear => rl.GenImageGradientLinear(w, h, spec.direction, colorOf(spec.start), colorOf(spec.end)),
            .gradient_radial => rl.GenImageGradientRadial(w, h, spec.density, colorOf(spec.start), colorOf(spec.end)),
            .white_noise => rl.GenImageWhiteNoise(w, h, spec.factor),
            .perlin_noise => rl.GenImagePerlinNoise(w, h, spec.offset[0], spec.offset[1], spec.scale),
            .cellular => rl.GenImageCellular(w, h, spec.tile_size),
            .pixels => blk: {
                const bytes = @as(usize, @intCast(w)) * @as(usize, @intCast(h)) * 4;
                const mem = malloc(bytes) orelse break :blk .{};
                const dst: [*]u8 = @ptrCast(mem);
                @memcpy(dst[0..bytes], spec.pixels[0..bytes]);
                break :blk .{
                    .data = mem,
                    .width = w,
                    .height = h,
                    .mipmaps = 1,
                    .format = rl.PIXELFORMAT_UNCOMPRESSED_R8G8B8A8,
                };
            },
        };
        if (!rl.IsImageValid(image)) return false;
        if (image.format != rl.PIXELFORMAT_UNCOMPRESSED_R8G8B8A8) {
            rl.ImageFormat(&image, rl.PIXELFORMAT_UNCOMPRESSED_R8G8B8A8);
        }
        out_size.* = .{ @intCast(image.width), @intCast(image.height) };
        self.images.put(alloc(), handle, image) catch {
            rl.UnloadImage(image);
            return false;
        };
        return true;
    }

    fn pixelBytes(image: rl.Image) ?[]u8 {
        if (image.format != rl.PIXELFORMAT_UNCOMPRESSED_R8G8B8A8) return null;
        const data = image.data orelse return null;
        const count = @as(usize, @intCast(image.width)) * @as(usize, @intCast(image.height)) * 4;
        const bytes: [*]u8 = @ptrCast(data);
        return bytes[0..count];
    }

    fn imagePixel(ctx: *anyopaque, handle: u32, x: u32, y: u32) ?[4]u8 {
        const self = selfOf(ctx);
        const image = self.images.get(handle) orelse return null;
        const bytes = pixelBytes(image) orelse return null;
        if (x >= @as(u32, @intCast(image.width)) or y >= @as(u32, @intCast(image.height))) return null;
        const index = (@as(usize, y) * @as(usize, @intCast(image.width)) + x) * 4;
        return .{ bytes[index], bytes[index + 1], bytes[index + 2], bytes[index + 3] };
    }

    fn setImagePixel(ctx: *anyopaque, handle: u32, x: u32, y: u32, color: [4]u8) bool {
        const self = selfOf(ctx);
        const image = self.images.get(handle) orelse return false;
        const bytes = pixelBytes(image) orelse return false;
        if (x >= @as(u32, @intCast(image.width)) or y >= @as(u32, @intCast(image.height))) return false;
        const index = (@as(usize, y) * @as(usize, @intCast(image.width)) + x) * 4;
        bytes[index] = color[0];
        bytes[index + 1] = color[1];
        bytes[index + 2] = color[2];
        bytes[index + 3] = color[3];
        return true;
    }

    fn applyTextureOptions(texture: *rl.Texture2D, opts: eng.ui.TextureOptions) void {
        if (opts.mipmaps and texture.mipmaps <= 1) rl.GenTextureMipmaps(texture);
        rl.SetTextureFilter(texture.*, switch (opts.filter) {
            .point => rl.TEXTURE_FILTER_POINT,
            .bilinear => rl.TEXTURE_FILTER_BILINEAR,
            .trilinear => rl.TEXTURE_FILTER_TRILINEAR,
        });
        rl.SetTextureWrap(texture.*, switch (opts.wrap) {
            .repeat => rl.TEXTURE_WRAP_REPEAT,
            .clamp => rl.TEXTURE_WRAP_CLAMP,
            .mirror_repeat => rl.TEXTURE_WRAP_MIRROR_REPEAT,
            .mirror_clamp => rl.TEXTURE_WRAP_MIRROR_CLAMP,
        });
    }

    fn textureFromImage(ctx: *anyopaque, handle: u32, image_handle: u32, opts: eng.ui.TextureOptions) bool {
        const self = selfOf(ctx);
        const image = self.images.get(image_handle) orelse return false;
        var texture = rl.LoadTextureFromImage(image);
        if (!rl.IsTextureValid(texture)) return false;
        applyTextureOptions(&texture, opts);
        self.textures.put(alloc(), handle, texture) catch {
            rl.UnloadTexture(texture);
            return false;
        };
        return true;
    }

    fn updateTexture(ctx: *anyopaque, handle: u32, image_handle: u32) bool {
        const self = selfOf(ctx);
        const texture = self.textures.getPtr(handle) orelse return false;
        const image = self.images.get(image_handle) orelse return false;
        if (texture.width != image.width or texture.height != image.height) return false;
        if (image.data == null) return false;
        rl.UpdateTexture(texture.*, image.data);
        return true;
    }

    fn createRenderTexture(ctx: *anyopaque, handle: u32, w: u32, h: u32) bool {
        const self = selfOf(ctx);
        const width = std.math.cast(c_int, w) orelse return false;
        const height = std.math.cast(c_int, h) orelse return false;
        const rt = rl.LoadRenderTexture(width, height);
        if (!rl.IsRenderTextureValid(rt) or !rl.IsTextureValid(rt.texture)) {
            rl.UnloadRenderTexture(rt);
            return false;
        }
        self.render_textures.put(alloc(), handle, rt) catch {
            rl.UnloadRenderTexture(rt);
            return false;
        };
        return true;
    }

    fn unloadRenderTexture(ctx: *anyopaque, handle: u32) void {
        const self = selfOf(ctx);
        if (self.render_textures.fetchRemove(handle)) |kv| rl.UnloadRenderTexture(kv.value);
    }

    fn measure(ctx: *anyopaque, font_handle: u32, text: []const u8, size: f32, spacing: f32) [2]f32 {
        const self = selfOf(ctx);
        const font = if (font_handle == 0)
            rl.GetFontDefault()
        else
            self.fonts.get(font_handle) orelse rl.GetFontDefault();
        var stack: [1024]u8 = undefined;
        if (text.len < stack.len) {
            @memcpy(stack[0..text.len], text);
            stack[text.len] = 0;
            const v = rl.MeasureTextEx(font, @ptrCast(&stack), size, spacing);
            return .{ v.x, v.y };
        }
        const buf = alloc().allocSentinel(u8, text.len, 0) catch return .{ 0, 0 };
        defer alloc().free(buf);
        @memcpy(buf[0..text.len], text);
        const v = rl.MeasureTextEx(font, buf.ptr, size, spacing);
        return .{ v.x, v.y };
    }
};
