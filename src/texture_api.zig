const std = @import("std");
const fbl = @import("fbl.zig");
const j = @import("janet_h.zig");
const ui = @import("ui.zig");

// Image, procedural image, texture-from-image, and render texture cfuns
// (docs/protocol.md render/). The state owns handles; the host adapter
// owns the raylib objects behind its hooks.

var registered: ?*ui.State = null;

pub fn register(env: [*c]j.JanetTable, s: *ui.State) fbl.Error!void {
    registered = s;
    const mod = try fbl.module(env, "render");
    j.janet_def(mod, "load-image!", j.janet_wrap_cfunction(&cfunLoadImage), "(fbl.render/load-image! path) -> handle\n\nLoad an image file into CPU memory and return an image handle. The pixels stay in RGBA8 for image-pixel, set-image-pixel!, and image->texture!. Release it with fbl.render/unload-image!.");
    j.janet_def(mod, "unload-image!", j.janet_wrap_cfunction(&cfunUnloadImage), "(fbl.render/unload-image! handle)\n\nRelease an image handle.");
    j.janet_def(mod, "image-size", j.janet_wrap_cfunction(&cfunImageSize), "(fbl.render/image-size handle) -> [w h]\n\nReturn an image handle's pixel size.");
    j.janet_def(mod, "gen-image!", j.janet_wrap_cfunction(&cfunGenImage), "(fbl.render/gen-image! spec) -> handle\n\nGenerate a procedural image. spec is a map with :size [w h] and :kind: :color (:color), :checkered (:color-a :color-b :cells), :gradient-linear (:start :end :direction degrees), :gradient-radial (:inner :outer :density), :white-noise (:factor), :perlin-noise (:offset [x y] :scale), :cellular (:tile-size), or :pixels (:data RGBA byte string). Colors are [r g b] or [r g b a] 0-255. Sizes are 1..2048 per side.");
    j.janet_def(mod, "image-pixel", j.janet_wrap_cfunction(&cfunImagePixel), "(fbl.render/image-pixel handle [x y]) -> [r g b a]\n\nRead one RGBA pixel from an image handle (0-255).");
    j.janet_def(mod, "set-image-pixel!", j.janet_wrap_cfunction(&cfunSetImagePixel), "(fbl.render/set-image-pixel! handle [x y] color)\n\nWrite one RGBA pixel to an image handle. color is [r g b] or [r g b a] 0-255.");
    j.janet_def(mod, "image->texture!", j.janet_wrap_cfunction(&cfunImageToTexture), "(fbl.render/image->texture! image opts?) -> texture handle\n\nUpload an image handle as a texture. opts accepts :filter (:point, :bilinear, :trilinear), :wrap (:repeat, :clamp, :mirror-repeat, :mirror-clamp), and :mipmaps bool. Use update-texture! to refresh the texture after pixel edits.");
    j.janet_def(mod, "update-texture!", j.janet_wrap_cfunction(&cfunUpdateTexture), "(fbl.render/update-texture! texture image)\n\nReplace a texture's pixels from an image handle of the same size. The texture handle stays valid.");
    j.janet_def(mod, "create-render-texture!", j.janet_wrap_cfunction(&cfunCreateRenderTexture), "(fbl.render/create-render-texture! [w h]) -> handle\n\nCreate an offscreen render texture. Draw into it from scripts with fbl.draw/begin-target! and fbl.draw/end-target!, or render the 3D scene into it with fbl.render/set-scene-target!. Use it as a 2D texture handle and in material maps.");
    j.janet_def(mod, "unload-render-texture!", j.janet_wrap_cfunction(&cfunUnloadRenderTexture), "(fbl.render/unload-render-texture! handle)\n\nRelease a render texture handle.");
    j.janet_def(mod, "set-scene-target!", j.janet_wrap_cfunction(&cfunSetSceneTarget), "(fbl.render/set-scene-target! handle) / (fbl.render/set-scene-target! nil)\n\nRender the 3D scene into a render texture handle instead of the viewport until cleared with nil. The overlay stays on screen, so draw the render texture with fbl.draw/texture! to display it. Internal resolution and post-processing are bypassed while a scene target is set.");
    try fbl.merge(env, "render");
}

pub fn clearRegistered(s: *ui.State) void {
    if (registered == s) registered = null;
}

var msg_buf: [256]u8 = undefined;

fn state() *ui.State {
    return registered orelse j.janet_panic("ui state not initialized");
}

fn seqLen(v: j.Janet) ?i32 {
    if (j.janet_checktype(v, j.JANET_TUPLE) != 0 or j.janet_checktype(v, j.JANET_ARRAY) != 0)
        return j.janet_length(v);
    return null;
}

fn numberAt(v: j.Janet, i: i32, fname: []const u8, what: []const u8) f32 {
    const item = j.janet_get(v, j.janet_wrap_integer(i));
    const n = fbl.finiteFloat(item) orelse
        fbl.panicFmt(&msg_buf, "fbl.render/{s}: {s} must contain finite numbers", .{ fname, what });
    return n;
}

fn optNumber(props: j.Janet, key: [*:0]const u8, fname: []const u8, default: f32) f32 {
    const v = j.janet_get(props, j.janet_ckeywordv(key));
    if (j.janet_checktype(v, j.JANET_NIL) != 0) return default;
    return fbl.finiteFloat(v) orelse
        fbl.panicFmt(&msg_buf, "fbl.render/{s}: :{s} must be a finite number", .{ fname, key });
}

fn optInt(props: j.Janet, key: [*:0]const u8, fname: []const u8, default: i32) i32 {
    const v = j.janet_get(props, j.janet_ckeywordv(key));
    if (j.janet_checktype(v, j.JANET_NIL) != 0) return default;
    return intValue(v, fname, key);
}

fn intValue(v: j.Janet, fname: []const u8, what: []const u8) i32 {
    if (j.janet_checktype(v, j.JANET_NUMBER) == 0)
        fbl.panicFmt(&msg_buf, "fbl.render/{s}: {s} must be an integer", .{ fname, what });
    const n = j.janet_unwrap_number(v);
    if (!std.math.isFinite(n) or @floor(n) != n or n < -2147483648.0 or n > 2147483647.0)
        fbl.panicFmt(&msg_buf, "fbl.render/{s}: {s} must be an integer", .{ fname, what });
    return @intFromFloat(n);
}

fn readColor(v: j.Janet, fname: []const u8, what: []const u8) [4]u8 {
    const len = seqLen(v) orelse
        fbl.panicFmt(&msg_buf, "fbl.render/{s}: {s} must be [r g b] or [r g b a]", .{ fname, what });
    if (len != 3 and len != 4)
        fbl.panicFmt(&msg_buf, "fbl.render/{s}: {s} must have 3 or 4 numbers", .{ fname, what });
    var out: [4]u8 = .{ 0, 0, 0, 255 };
    for (0..@intCast(len)) |i| {
        const n = numberAt(v, @intCast(i), fname, what);
        if (n < 0 or n > 255)
            fbl.panicFmt(&msg_buf, "fbl.render/{s}: {s} entries must be in 0-255", .{ fname, what });
        out[i] = @intFromFloat(n);
    }
    return out;
}

fn optColor(props: j.Janet, key: [*:0]const u8, fname: []const u8, default: [4]u8) [4]u8 {
    const v = j.janet_get(props, j.janet_ckeywordv(key));
    if (j.janet_checktype(v, j.JANET_NIL) != 0) return default;
    return readColor(v, fname, key);
}

fn readVec2(v: j.Janet, fname: []const u8, what: []const u8) [2]f32 {
    if (seqLen(v) != 2)
        fbl.panicFmt(&msg_buf, "fbl.render/{s}: {s} must have 2 numbers", .{ fname, what });
    return .{ numberAt(v, 0, fname, what), numberAt(v, 1, fname, what) };
}

fn readSize(v: j.Janet, fname: []const u8, what: []const u8, max: i32) [2]i32 {
    if (seqLen(v) != 2)
        fbl.panicFmt(&msg_buf, "fbl.render/{s}: {s} must be [w h]", .{ fname, what });
    var out: [2]i32 = undefined;
    for (0..2) |i| out[i] = intValue(j.janet_get(v, j.janet_wrap_integer(@intCast(i))), fname, what);
    if (out[0] < 1 or out[1] < 1 or out[0] > max or out[1] > max)
        fbl.panicFmt(&msg_buf, "fbl.render/{s}: {s} must be in 1..{d} per side", .{ fname, what, max });
    return out;
}

fn readHandle(v: j.Janet, fname: []const u8, what: []const u8) u32 {
    if (j.janet_checktype(v, j.JANET_NUMBER) == 0)
        fbl.panicFmt(&msg_buf, "fbl.render/{s} expects a {s} handle", .{ fname, what });
    const n = j.janet_unwrap_number(v);
    if (!(n >= 1 and @floor(n) == n and n <= std.math.maxInt(u32)))
        fbl.panicFmt(&msg_buf, "fbl.render/{s}: unknown {s} handle", .{ fname, what });
    return @intFromFloat(n);
}

fn pathOf(v: j.Janet, fname: []const u8) [:0]const u8 {
    if (j.janet_checktype(v, j.JANET_STRING) == 0 and j.janet_checktype(v, j.JANET_SYMBOL) == 0)
        fbl.panicFmt(&msg_buf, "fbl.render/{s}: expected an asset path", .{fname});
    const path = j.janet_getstring(&v, 0);
    const bytes = path[0..@intCast(j.janet_string_head(path).*.length)];
    if (bytes.len == 0 or std.mem.indexOfScalar(u8, bytes, 0) != null)
        fbl.panicFmt(&msg_buf, "fbl.render/{s}: expected a nonempty asset path", .{fname});
    return path[0..bytes.len :0];
}

fn loadFail(err: ui.LoadError, fname: []const u8) noreturn {
    switch (err) {
        error.UiUnavailable => fbl.panicFmt(&msg_buf, "fbl.render/{s}: asset system unavailable", .{fname}),
        error.InvalidArg => fbl.panicFmt(&msg_buf, "fbl.render/{s}: invalid argument", .{fname}),
        error.LoadFailed => fbl.panicFmt(&msg_buf, "fbl.render/{s}: load or GPU build failed", .{fname}),
        error.OutOfMemory => fbl.panicFmt(&msg_buf, "fbl.render/{s}: out of memory", .{fname}),
    }
}

fn opFail(err: ui.OpError, fname: []const u8) noreturn {
    switch (err) {
        error.UiUnavailable => fbl.panicFmt(&msg_buf, "fbl.render/{s}: asset system unavailable", .{fname}),
        error.UnknownHandle => fbl.panicFmt(&msg_buf, "fbl.render/{s}: unknown handle", .{fname}),
        error.InvalidArg => fbl.panicFmt(&msg_buf, "fbl.render/{s}: invalid argument", .{fname}),
        error.OutOfMemory => fbl.panicFmt(&msg_buf, "fbl.render/{s}: out of memory", .{fname}),
    }
}

fn cfunLoadImage(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 1);
    const path = pathOf(argv[0], "load-image!");
    const handle = state().loadImage(path) catch |err| loadFail(err, "load-image!");
    return j.janet_wrap_integer(@intCast(handle));
}

fn cfunUnloadImage(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 1);
    const handle = readHandle(argv[0], "unload-image!", "image");
    state().unloadImage(handle) catch |err| opFail(err, "unload-image!");
    return j.janet_wrap_nil();
}

fn cfunImageSize(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 1);
    const handle = readHandle(argv[0], "image-size", "image");
    const size = state().imageSize(handle) orelse
        j.janet_panic("fbl.render/image-size: unknown image handle");
    const t = j.janet_tuple_begin(2);
    t[0] = j.janet_wrap_integer(@intCast(size[0]));
    t[1] = j.janet_wrap_integer(@intCast(size[1]));
    return j.janet_wrap_tuple(j.janet_tuple_end(t));
}

fn cfunGenImage(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 1);
    const spec = imageSpecOf(argv[0]);
    const handle = state().genImage(spec) catch |err| loadFail(err, "gen-image!");
    return j.janet_wrap_integer(@intCast(handle));
}

fn imageSpecOf(v: j.Janet) ui.ImageSpec {
    if (!fbl.isMap(v)) j.janet_panic("fbl.render/gen-image!: spec must be a map {:kind ... :size [w h]}");
    const kind_v = j.janet_get(v, j.janet_ckeywordv("kind"));
    const kind_name = fbl.valueName(kind_v) orelse
        j.janet_panic("fbl.render/gen-image!: :kind must be a keyword");
    const kind: ui.ImageKind = if (std.mem.eql(u8, kind_name, "color"))
        .color
    else if (std.mem.eql(u8, kind_name, "checkered"))
        .checkered
    else if (std.mem.eql(u8, kind_name, "gradient-linear"))
        .gradient_linear
    else if (std.mem.eql(u8, kind_name, "gradient-radial"))
        .gradient_radial
    else if (std.mem.eql(u8, kind_name, "white-noise"))
        .white_noise
    else if (std.mem.eql(u8, kind_name, "perlin-noise"))
        .perlin_noise
    else if (std.mem.eql(u8, kind_name, "cellular"))
        .cellular
    else if (std.mem.eql(u8, kind_name, "pixels"))
        .pixels
    else
        fbl.panicFmt(&msg_buf, "fbl.render/gen-image!: unknown :kind :{s}", .{kind_name});

    const size_v = j.janet_get(v, j.janet_ckeywordv("size"));
    if (j.janet_checktype(size_v, j.JANET_NIL) != 0)
        j.janet_panic("fbl.render/gen-image!: :size [w h] is required");
    const size = readSize(size_v, "gen-image!", ":size", ui.max_image_dim);
    var spec = ui.ImageSpec{ .kind = kind, .width = size[0], .height = size[1] };

    var key = j.janet_wrap_nil();
    while (true) {
        key = j.janet_next(v, key);
        if (j.janet_checktype(key, j.JANET_NIL) != 0) break;
        const name = fbl.valueName(key) orelse
            j.janet_panic("fbl.render/gen-image!: spec keys must be keywords or symbols");
        const value = j.janet_get(v, key);
        if (std.mem.eql(u8, name, "kind") or std.mem.eql(u8, name, "size")) continue;
        if (std.mem.eql(u8, name, "color") and kind == .color) {
            spec.start = readColor(value, "gen-image!", ":color");
        } else if (std.mem.eql(u8, name, "color-a") and kind == .checkered) {
            spec.start = readColor(value, "gen-image!", ":color-a");
        } else if (std.mem.eql(u8, name, "color-b") and kind == .checkered) {
            spec.end = readColor(value, "gen-image!", ":color-b");
        } else if (std.mem.eql(u8, name, "cells") and kind == .checkered) {
            const cells = readVec2(value, "gen-image!", ":cells");
            if (cells[0] < 1 or cells[1] < 1 or @floor(cells[0]) != cells[0] or @floor(cells[1]) != cells[1])
                j.janet_panic("fbl.render/gen-image!: :cells must be two positive integers");
            spec.cells = .{ @intFromFloat(cells[0]), @intFromFloat(cells[1]) };
        } else if (std.mem.eql(u8, name, "start") and kind == .gradient_linear) {
            spec.start = readColor(value, "gen-image!", ":start");
        } else if (std.mem.eql(u8, name, "end") and kind == .gradient_linear) {
            spec.end = readColor(value, "gen-image!", ":end");
        } else if (std.mem.eql(u8, name, "direction") and kind == .gradient_linear) {
            const dir = intValue(value, "gen-image!", ":direction");
            if (dir < 0 or dir > 360) j.janet_panic("fbl.render/gen-image!: :direction must be in 0..360 degrees");
            spec.direction = dir;
        } else if (std.mem.eql(u8, name, "inner") and kind == .gradient_radial) {
            spec.start = readColor(value, "gen-image!", ":inner");
        } else if (std.mem.eql(u8, name, "outer") and kind == .gradient_radial) {
            spec.end = readColor(value, "gen-image!", ":outer");
        } else if (std.mem.eql(u8, name, "density") and kind == .gradient_radial) {
            const d = fbl.finiteFloat(value) orelse
                j.janet_panic("fbl.render/gen-image!: :density must be a finite number");
            if (d < 0 or d >= 1) j.janet_panic("fbl.render/gen-image!: :density must be in 0..1 (excluding 1)");
            spec.density = d;
        } else if (std.mem.eql(u8, name, "factor") and kind == .white_noise) {
            const f = fbl.finiteFloat(value) orelse
                j.janet_panic("fbl.render/gen-image!: :factor must be a finite number");
            if (f < 0 or f > 1) j.janet_panic("fbl.render/gen-image!: :factor must be in 0..1");
            spec.factor = f;
        } else if (std.mem.eql(u8, name, "offset") and kind == .perlin_noise) {
            const off = readVec2(value, "gen-image!", ":offset");
            if (@floor(off[0]) != off[0] or @floor(off[1]) != off[1])
                j.janet_panic("fbl.render/gen-image!: :offset must be two integers");
            spec.offset = .{ @intFromFloat(off[0]), @intFromFloat(off[1]) };
        } else if (std.mem.eql(u8, name, "scale") and kind == .perlin_noise) {
            const s = fbl.finiteFloat(value) orelse
                j.janet_panic("fbl.render/gen-image!: :scale must be a finite number");
            if (s <= 0) j.janet_panic("fbl.render/gen-image!: :scale must be positive");
            spec.scale = s;
        } else if (std.mem.eql(u8, name, "tile-size") and kind == .cellular) {
            const t = intValue(value, "gen-image!", ":tile-size");
            if (t < 1) j.janet_panic("fbl.render/gen-image!: :tile-size must be positive");
            spec.tile_size = t;
        } else if (std.mem.eql(u8, name, "data") and kind == .pixels) {
            if (j.janet_checktype(value, j.JANET_STRING) == 0)
                j.janet_panic("fbl.render/gen-image!: :data must be an RGBA byte string");
            const s = j.janet_unwrap_string(value);
            spec.pixels = s[0..@intCast(j.janet_string_head(s).*.length)];
        } else {
            fbl.panicFmt(&msg_buf, "fbl.render/gen-image!: unknown key :{s} for :{s}", .{ name, kind_name });
        }
    }
    if (!spec.valid()) {
        if (kind == .cellular) j.janet_panic("fbl.render/gen-image!: :tile-size must not exceed the image size");
        if (kind == .pixels) j.janet_panic("fbl.render/gen-image!: :data length must be width * height * 4 bytes");
        j.janet_panic("fbl.render/gen-image!: invalid image spec");
    }
    return spec;
}

fn cfunImagePixel(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 2);
    const handle = readHandle(argv[0], "image-pixel", "image");
    if (seqLen(argv[1]) != 2) j.janet_panic("fbl.render/image-pixel: pos must be [x y]");
    const x = intValue(j.janet_get(argv[1], j.janet_wrap_integer(0)), "image-pixel", "x");
    const y = intValue(j.janet_get(argv[1], j.janet_wrap_integer(1)), "image-pixel", "y");
    if (x < 0 or y < 0) j.janet_panic("fbl.render/image-pixel: pixel coordinates must be >= 0");
    const px = state().imagePixel(handle, @intCast(x), @intCast(y)) catch |err| opFail(err, "image-pixel");
    const t = j.janet_tuple_begin(4);
    for (0..4) |i| t[@intCast(i)] = j.janet_wrap_integer(px[i]);
    return j.janet_wrap_tuple(j.janet_tuple_end(t));
}

fn cfunSetImagePixel(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 3);
    const handle = readHandle(argv[0], "set-image-pixel!", "image");
    if (seqLen(argv[1]) != 2) j.janet_panic("fbl.render/set-image-pixel!: pos must be [x y]");
    const x = intValue(j.janet_get(argv[1], j.janet_wrap_integer(0)), "set-image-pixel!", "x");
    const y = intValue(j.janet_get(argv[1], j.janet_wrap_integer(1)), "set-image-pixel!", "y");
    if (x < 0 or y < 0) j.janet_panic("fbl.render/set-image-pixel!: pixel coordinates must be >= 0");
    const color = readColor(argv[2], "set-image-pixel!", "color");
    state().setImagePixel(handle, @intCast(x), @intCast(y), color) catch |err| opFail(err, "set-image-pixel!");
    return j.janet_wrap_nil();
}

fn textureOptionsOf(v: j.Janet) ui.TextureOptions {
    if (!fbl.isMap(v)) j.janet_panic("fbl.render/image->texture!: opts must be a table or struct");
    var opts = ui.TextureOptions{};
    var key = j.janet_wrap_nil();
    while (true) {
        key = j.janet_next(v, key);
        if (j.janet_checktype(key, j.JANET_NIL) != 0) break;
        const name = fbl.valueName(key) orelse
            j.janet_panic("fbl.render/image->texture!: option keys must be keywords or symbols");
        const value = j.janet_get(v, key);
        if (std.mem.eql(u8, name, "filter")) {
            const f = fbl.valueName(value) orelse
                j.janet_panic("fbl.render/image->texture!: :filter must be :point, :bilinear, or :trilinear");
            opts.filter = if (std.mem.eql(u8, f, "point"))
                .point
            else if (std.mem.eql(u8, f, "bilinear"))
                .bilinear
            else if (std.mem.eql(u8, f, "trilinear"))
                .trilinear
            else
                j.janet_panic("fbl.render/image->texture!: :filter must be :point, :bilinear, or :trilinear");
        } else if (std.mem.eql(u8, name, "wrap")) {
            const w = fbl.valueName(value) orelse
                j.janet_panic("fbl.render/image->texture!: :wrap must be :repeat, :clamp, :mirror-repeat, or :mirror-clamp");
            opts.wrap = if (std.mem.eql(u8, w, "repeat"))
                .repeat
            else if (std.mem.eql(u8, w, "clamp"))
                .clamp
            else if (std.mem.eql(u8, w, "mirror-repeat"))
                .mirror_repeat
            else if (std.mem.eql(u8, w, "mirror-clamp"))
                .mirror_clamp
            else
                j.janet_panic("fbl.render/image->texture!: :wrap must be :repeat, :clamp, :mirror-repeat, or :mirror-clamp");
        } else if (std.mem.eql(u8, name, "mipmaps")) {
            if (j.janet_checktype(value, j.JANET_BOOLEAN) == 0)
                j.janet_panic("fbl.render/image->texture!: :mipmaps must be a boolean");
            opts.mipmaps = j.janet_unwrap_boolean(value) != 0;
        } else {
            fbl.panicFmt(&msg_buf, "fbl.render/image->texture!: unknown option :{s}", .{name});
        }
    }
    return opts;
}

fn cfunImageToTexture(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    if (argc != 1 and argc != 2) j.janet_arity(argc, 1, 2);
    const image = readHandle(argv[0], "image->texture!", "image");
    const opts = if (argc == 2) textureOptionsOf(argv[1]) else ui.TextureOptions{};
    const handle = state().imageToTexture(image, opts) catch |err| loadFail(err, "image->texture!");
    return j.janet_wrap_integer(@intCast(handle));
}

fn cfunUpdateTexture(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 2);
    const texture = readHandle(argv[0], "update-texture!", "texture");
    const image = readHandle(argv[1], "update-texture!", "image");
    state().updateTexture(texture, image) catch |err| opFail(err, "update-texture!");
    return j.janet_wrap_nil();
}

fn cfunCreateRenderTexture(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 1);
    const size = readSize(argv[0], "create-render-texture!", "size", ui.max_render_texture_dim);
    const handle = state().createRenderTexture(@intCast(size[0]), @intCast(size[1])) catch |err|
        loadFail(err, "create-render-texture!");
    return j.janet_wrap_integer(@intCast(handle));
}

fn cfunUnloadRenderTexture(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 1);
    const handle = readHandle(argv[0], "unload-render-texture!", "render texture");
    state().unloadRenderTexture(handle) catch |err| opFail(err, "unload-render-texture!");
    return j.janet_wrap_nil();
}

fn cfunSetSceneTarget(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_fixarity(argc, 1);
    if (j.janet_checktype(argv[0], j.JANET_NIL) != 0) {
        state().setSceneTarget(null) catch unreachable;
        return j.janet_wrap_nil();
    }
    const handle = readHandle(argv[0], "set-scene-target!", "render texture");
    state().setSceneTarget(handle) catch |err| opFail(err, "set-scene-target!");
    return j.janet_wrap_nil();
}

// --- tests ---

const testing = std.testing;

const TestHost = struct {
    unloaded_image: u32 = 0,
    unloaded_texture: u32 = 0,
    unloaded_rt: u32 = 0,
    updated_texture: u32 = 0,
    updated_image: u32 = 0,
    pixel: [4]u8 = .{ 1, 2, 3, 4 },
    last_set_pixel: [4]u8 = .{ 0, 0, 0, 0 },

    fn hooks(self: *TestHost) ui.Hooks {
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

    fn loadFont(_: *anyopaque, _: u32, _: [:0]const u8, _: f32) bool {
        return true;
    }
    fn unloadFont(_: *anyopaque, _: u32) void {}
    fn loadTexture(_: *anyopaque, _: u32, _: [:0]const u8, out_size: *[2]f32) bool {
        out_size.* = .{ 16, 16 };
        return true;
    }
    fn unloadTexture(ctx: *anyopaque, handle: u32) void {
        const self: *TestHost = @ptrCast(@alignCast(ctx));
        self.unloaded_texture = handle;
    }
    fn measure(_: *anyopaque, _: u32, _: []const u8, _: f32, _: f32) [2]f32 {
        return .{ 8, 10 };
    }
    fn loadImage(_: *anyopaque, _: u32, path: [:0]const u8, out_size: *[2]u32) bool {
        if (std.mem.endsWith(u8, path, "missing.png")) return false;
        out_size.* = .{ 2, 2 };
        return true;
    }
    fn unloadImage(ctx: *anyopaque, handle: u32) void {
        const self: *TestHost = @ptrCast(@alignCast(ctx));
        self.unloaded_image = handle;
    }
    fn genImage(_: *anyopaque, _: u32, spec: ui.ImageSpec, out_size: *[2]u32) bool {
        out_size.* = .{ @intCast(spec.width), @intCast(spec.height) };
        return true;
    }
    fn imagePixel(ctx: *anyopaque, _: u32, _: u32, _: u32) ?[4]u8 {
        const self: *TestHost = @ptrCast(@alignCast(ctx));
        return self.pixel;
    }
    fn setImagePixel(ctx: *anyopaque, _: u32, _: u32, _: u32, color: [4]u8) bool {
        const self: *TestHost = @ptrCast(@alignCast(ctx));
        self.last_set_pixel = color;
        return true;
    }
    fn textureFromImage(_: *anyopaque, _: u32, _: u32, _: ui.TextureOptions) bool {
        return true;
    }
    fn updateTexture(ctx: *anyopaque, handle: u32, image: u32) bool {
        const self: *TestHost = @ptrCast(@alignCast(ctx));
        self.updated_texture = handle;
        self.updated_image = image;
        return true;
    }
    fn createRenderTexture(_: *anyopaque, _: u32, _: u32, _: u32) bool {
        return true;
    }
    fn unloadRenderTexture(ctx: *anyopaque, handle: u32) void {
        const self: *TestHost = @ptrCast(@alignCast(ctx));
        self.unloaded_rt = handle;
    }
};

test "image handles load, generate, sample, edit, and convert to textures" {
    var host = TestHost{};
    const engine = try @import("engine.zig").Engine.boot(.{ .repl = false });
    defer engine.shutdown();
    engine.ui.setHooks(host.hooks());

    const img = try engine.eval("(fbl.render/load-image! \"test.png\")");
    const img_handle: u32 = @intFromFloat(j.janet_unwrap_number(img));
    try testing.expectEqual([2]u32{ 2, 2 }, engine.ui.imageSize(img_handle).?);
    try testing.expect(try engine.evalBoolean("(= [2 2] (fbl.render/image-size 1))"));
    try testing.expect(try engine.evalBoolean("(= [1 2 3 4] (fbl.render/image-pixel 1 [0 0]))"));
    _ = try engine.eval("(fbl.render/set-image-pixel! 1 [1 1] [9 8 7 6])");
    try testing.expectEqual([4]u8{ 9, 8, 7, 6 }, host.last_set_pixel);

    const gen = try engine.eval("(fbl.render/gen-image! {:kind :checkered :size [4 3] :cells [2 1]})");
    const gen_handle: u32 = @intFromFloat(j.janet_unwrap_number(gen));
    try testing.expectEqual([2]u32{ 4, 3 }, engine.ui.imageSize(gen_handle).?);
    _ = try engine.eval("(fbl.render/gen-image! {:kind :gradient-linear :size [4 4] :direction 90})");
    _ = try engine.eval("(fbl.render/gen-image! {:kind :gradient-radial :size [4 4] :density 0.5})");
    _ = try engine.eval("(fbl.render/gen-image! {:kind :white-noise :size [4 4] :factor 0.5})");
    _ = try engine.eval("(fbl.render/gen-image! {:kind :perlin-noise :size [4 4] :offset [2 3] :scale 2})");
    _ = try engine.eval("(fbl.render/gen-image! {:kind :cellular :size [8 8] :tile-size 4})");
    _ = try engine.eval(
        \\(fbl.render/gen-image! {:kind :pixels :size [2 1]
        \\  :data (string/from-bytes 1 2 3 4 5 6 7 8)})
    );
    try testing.expectError(error.EvalFailed, engine.eval("(fbl.render/gen-image! {:kind :nope :size [2 2]})"));
    try testing.expectError(error.EvalFailed, engine.eval("(fbl.render/gen-image! {:kind :cellular :size [4 4] :tile-size 8})"));
    try testing.expectError(error.EvalFailed, engine.eval("(fbl.render/gen-image! {:kind :pixels :size [2 1] :data \"short\"})"));
    try testing.expectError(error.EvalFailed, engine.eval("(fbl.render/gen-image! {:kind :color :size [0 2]})"));
    try testing.expectError(error.EvalFailed, engine.eval("(fbl.render/gen-image! {:kind :color :size [2 2] :blob 1})"));

    const tex = try engine.eval("(fbl.render/image->texture! 1 {:filter :point :wrap :clamp :mipmaps true})");
    try testing.expectEqual(@as(u32, 9), @as(u32, @intFromFloat(j.janet_unwrap_number(tex))));
    try testing.expect(try engine.evalBoolean("(= [2 2] (fbl.render/texture-size 9))"));
    _ = try engine.eval("(fbl.render/update-texture! 9 1)");
    try testing.expectEqual(@as(u32, 9), host.updated_texture);
    try testing.expectEqual(@as(u32, 1), host.updated_image);
    // Mismatched size update throws.
    try testing.expectError(error.EvalFailed, engine.eval("(fbl.render/update-texture! 9 2)"));
    try testing.expectError(error.EvalFailed, engine.eval("(fbl.render/image->texture! 99)"));
    try testing.expectError(error.EvalFailed, engine.eval("(fbl.render/image-pixel 1 [2 0])"));
    try testing.expectError(error.EvalFailed, engine.eval("(fbl.render/load-image! \"missing.png\")"));

    _ = try engine.eval("(fbl.render/unload-image! 1)");
    try testing.expectEqual(@as(u32, 1), host.unloaded_image);
    try testing.expectError(error.EvalFailed, engine.eval("(fbl.render/image-size 1)"));
    _ = try engine.eval("(fbl.render/unload-texture! 9)");
    try testing.expectEqual(@as(u32, 9), host.unloaded_texture);
}

test "render textures create, size, scene target, and draw target queue" {
    var host = TestHost{};
    const engine = try @import("engine.zig").Engine.boot(.{ .repl = false });
    defer engine.shutdown();
    engine.ui.setHooks(host.hooks());

    const rt = try engine.eval("(fbl.render/create-render-texture! [64 48])");
    const rt_handle: u32 = @intFromFloat(j.janet_unwrap_number(rt));
    try testing.expect(engine.ui.isRenderTexture(rt_handle));
    try testing.expect(try engine.evalBoolean("(= [64 48] (fbl.render/texture-size 1))"));
    try testing.expectError(error.EvalFailed, engine.eval("(fbl.render/create-render-texture! [0 48])"));
    try testing.expectError(error.EvalFailed, engine.eval("(fbl.render/set-scene-target! 99)"));

    // Texture handles work in material maps and skybox textures.
    _ = try engine.eval("(fbl.ent/new! :tex-test {})");
    _ = try engine.eval("(fbl.ent/set-material! 1 {:albedo-map 1 :normal-map 1})");
    const mat = engine.ent.materialOf(1).?;
    try testing.expectEqual(@as(?u32, rt_handle), mat.albedo_texture);
    try testing.expectEqual(@as(?u32, rt_handle), mat.normal_texture);
    _ = try engine.eval("(fbl.render/set-skybox! {:texture 1})");
    try testing.expectEqual(@as(?u32, rt_handle), engine.effects.skybox.texture_handle);
    try testing.expectError(error.EvalFailed, engine.eval("(fbl.ent/set-material! 1 {:albedo-map 99})"));
    try testing.expectError(error.EvalFailed, engine.eval("(fbl.render/set-skybox! {:texture 99})"));
    _ = try engine.eval("(fbl.render/set-skybox! nil)");
    _ = try engine.eval("(fbl.ent/destroy! 1)");

    _ = try engine.eval("(fbl.render/set-scene-target! 1)");
    try testing.expectEqual(@as(?u32, rt_handle), engine.ui.scene_target);
    _ = try engine.eval("(fbl.render/set-scene-target! nil)");
    try testing.expect(engine.ui.scene_target == null);
    _ = try engine.eval("(fbl.render/set-scene-target! 1)");

    engine.draw.clear();
    _ = try engine.eval(
        \\(fbl.render/set-ui-scale! 2)
        \\(fbl.draw/begin-target! 1 [10 20 30 255])
        \\(fbl.draw/circle! [5 6] 4 [255 255 255])
        \\(fbl.draw/end-target!)
        \\(fbl.draw/circle! [5 6] 4 [255 255 255])
    );
    const items = engine.draw.items.items;
    try testing.expectEqual(@as(usize, 4), items.len);
    try testing.expectEqual(@as(@TypeOf(items[0].kind), .target_begin), items[0].kind);
    try testing.expectEqual(rt_handle, items[0].handle);
    try testing.expectEqual([4]u8{ 10, 20, 30, 255 }, items[0].color);
    // Inside the target the UI scale is bypassed (raw target pixels).
    try testing.expectEqual(@as(f32, 5), items[1].pos[0]);
    try testing.expectEqual(@as(f32, 6), items[1].pos[1]);
    try testing.expectEqual(@as(@TypeOf(items[2].kind), .target_end), items[2].kind);
    // Outside it applies again.
    try testing.expectEqual(@as(f32, 10), items[3].pos[0]);
    try testing.expectEqual(@as(f32, 12), items[3].pos[1]);
    engine.draw.clear();

    try testing.expectError(error.EvalFailed, engine.eval("(fbl.draw/end-target!)"));
    try testing.expectError(error.EvalFailed, engine.eval("(fbl.draw/begin-target! 99)"));
    try testing.expectError(error.EvalFailed, engine.eval(
        \\(fbl.draw/begin-target! 1)
        \\(fbl.draw/begin-target! 1)
    ));
    engine.draw.clear();

    _ = try engine.eval("(fbl.render/unload-render-texture! 1)");
    try testing.expectEqual(@as(u32, 1), host.unloaded_rt);
    try testing.expect(engine.ui.scene_target == null);
    try testing.expectError(error.EvalFailed, engine.eval("(fbl.render/unload-render-texture! 1)"));
}
