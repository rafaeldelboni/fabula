const std = @import("std");
const fbl = @import("fbl.zig");
const jz = @import("jz.zig");
const j = @import("janet_h.zig");
const draw = @import("draw.zig");
const ui = @import("ui.zig");

// The fbl.draw/ cfuns (docs/protocol.md draw/): immediate-mode
// primitives queued from Janet, flushed by the host harness at present
// and cleared automatically each frame. Geometry arguments are tuples
// of numbers ([x y z] positions, [r g b] / [r g b a] colors 0-255).

var registered: ?*draw.Queue = null;
var registered_ui: ?*ui.State = null;

pub fn register(env: [*c]j.JanetTable, q: *draw.Queue, ui_state: *ui.State) fbl.Error!void {
    registered = q;
    registered_ui = ui_state;
    const mod = try fbl.module(env, "draw");
    j.janet_def(mod, "cube!", j.janet_wrap_cfunction(&cfunCube), "(fbl.draw/cube! pos he color) / (fbl.draw/cube! pos he color rot)\n\nQueue a solid cube: pos [x y z], he [hx hy hz] half-extents, color [r g b] or [r g b a] 0-255, optional rot quaternion [x y z w].");
    j.janet_def(mod, "cube-wires!", j.janet_wrap_cfunction(&cfunCubeWires), "(fbl.draw/cube-wires! pos he color) / + optional rot\n\nQueue a wire cube. Same argument shapes as fbl.draw/cube!.");
    j.janet_def(mod, "sphere!", j.janet_wrap_cfunction(&cfunSphere), "(fbl.draw/sphere! pos radius color &opt position-source)\n\nQueue a solid sphere. With an entity id, pos is a world-axis offset from the entity's displayed position.");
    j.janet_def(mod, "sphere-wires!", j.janet_wrap_cfunction(jz.cfun("sphere-wires!", sphereWires)), "(fbl.draw/sphere-wires! pos radius color)\n\nQueue a wire sphere.");
    j.janet_def(mod, "capsule!", j.janet_wrap_cfunction(jz.cfun("capsule!", capsule)), "(fbl.draw/capsule! pos half-height radius color)\n\nQueue a solid capsule.");
    j.janet_def(mod, "cylinder!", j.janet_wrap_cfunction(jz.cfun("cylinder!", cylinder)), "(fbl.draw/cylinder! pos half-height radius color)\n\nQueue a solid cylinder.");
    j.janet_def(mod, "line!", j.janet_wrap_cfunction(jz.cfun("line!", line)), "(fbl.draw/line! from to color)\n\nQueue a 3D line segment from to.");
    j.janet_def(mod, "plane!", j.janet_wrap_cfunction(jz.cfun("plane!", plane)), "(fbl.draw/plane! pos [hx hz] color)\n\nQueue a solid ground plane.");
    j.janet_def(mod, "grid!", j.janet_wrap_cfunction(jz.cfun("grid!", grid)), "(fbl.draw/grid! rows spacing)\n\nQueue the debug grid rows x rows.");
    j.janet_def(mod, "text!", j.janet_wrap_cfunction(&cfunText), "(fbl.draw/text! string x y size color opts?) / (fbl.draw/text! string x y size color)\n\nQueue 2D text at x y in UI units (viewport pixels multiplied by fbl.render/ui-scale). The optional opts map supports :font (a handle from fbl.render/load-font!, default built-in), :align (:left :center :right), :valign (:top :middle :bottom), :width (wrap width in UI units), :line-height (multiplier, default 1.2), and :spacing (letter spacing in UI units, default 1). With :width, words wrap to the width; long words split by character.");
    j.janet_def(mod, "text-size", j.janet_wrap_cfunction(&cfunTextSize), "(fbl.draw/text-size string size opts?) -> {:width n :height n :lines n}\n\nMeasure text using the same size and opts as fbl.draw/text! (without align/valign). Returns the wrapped block width and height in UI units and the line count. Results compose with other fbl.draw calls at the current UI scale.");
    j.janet_def(mod, "circle-wires!", j.janet_wrap_cfunction(jz.cfun("circle-wires!", circleWires)), "(fbl.draw/circle-wires! center radius color)\n\nQueue a 2D circle outline in UI units. The center is [x y] and the radius must be positive.");
    j.janet_def(mod, "circle!", j.janet_wrap_cfunction(jz.cfun("circle!", circle)), "(fbl.draw/circle! center radius color)\n\nQueue a filled 2D circle in UI units.");
    j.janet_def(mod, "ellipse!", j.janet_wrap_cfunction(jz.cfun("ellipse!", ellipse)), "(fbl.draw/ellipse! center radii color)\n\nQueue a filled 2D ellipse. center is [x y] and radii is [rx ry] in UI units.");
    j.janet_def(mod, "ellipse-wires!", j.janet_wrap_cfunction(jz.cfun("ellipse-wires!", ellipseWires)), "(fbl.draw/ellipse-wires! center radii color)\n\nQueue a 2D ellipse outline.");
    j.janet_def(mod, "line-2d!", j.janet_wrap_cfunction(&cfunLine2d), "(fbl.draw/line-2d! from to color thickness?)\n\nQueue a 2D line segment in UI units. Optional thickness defaults to 1.");
    j.janet_def(mod, "triangle!", j.janet_wrap_cfunction(jz.cfun("triangle!", triangle)), "(fbl.draw/triangle! a b c color)\n\nQueue a filled 2D triangle from three [x y] points.");
    j.janet_def(mod, "triangle-wires!", j.janet_wrap_cfunction(jz.cfun("triangle-wires!", triangleWires)), "(fbl.draw/triangle-wires! a b c color)\n\nQueue a 2D triangle outline.");
    j.janet_def(mod, "polygon!", j.janet_wrap_cfunction(jz.cfun("polygon!", polygon)), "(fbl.draw/polygon! points color)\n\nQueue a filled convex 2D polygon. points is a sequence of at least three [x y] points.");
    j.janet_def(mod, "polygon-wires!", j.janet_wrap_cfunction(jz.cfun("polygon-wires!", polygonWires)), "(fbl.draw/polygon-wires! points color)\n\nQueue a closed 2D polygon outline.");
    j.janet_def(mod, "spline!", j.janet_wrap_cfunction(&cfunSpline), "(fbl.draw/spline! points color opts?)\n\nQueue a 2D spline through points. opts supports :kind (:catmull-rom default, :linear, :basis, :bezier-quadratic, :bezier-cubic) and :thickness (default 2). Catmull-rom and basis need four points; quadratic needs three; cubic needs four.");
    j.janet_def(mod, "texture!", j.janet_wrap_cfunction(&cfunTexture), "(fbl.draw/texture! handle pos opts?)\n\nQueue a textured quad. pos is [x y] top-left in UI units. opts supports :size [w h] (default texture size), :src [x y w h] source rectangle, :color tint, :rotation degrees, and :origin [ox oy] rotation offset from the top-left.");
    j.janet_def(mod, "sprite!", j.janet_wrap_cfunction(&cfunSprite), "(fbl.draw/sprite! handle frame cell pos opts?)\n\nQueue one frame of a sprite sheet laid out left-to-right, top-to-bottom. cell is [w h] frame pixels. opts supports :scale (default 1), :color tint, :rotation degrees, and :origin [ox oy] rotation offset.");
    j.janet_def(mod, "rectangle!", j.janet_wrap_cfunction(jz.cfun("rectangle!", rectangle)), "(fbl.draw/rectangle! bounds color)\n\nQueue a filled rectangle [x y width height] in UI units.");
    j.janet_def(mod, "rectangle-wires!", j.janet_wrap_cfunction(jz.cfun("rectangle-wires!", rectangleWires)), "(fbl.draw/rectangle-wires! bounds color)\n\nQueue a rectangle outline [x y width height] in UI units. The stroke scales with fbl.render/ui-scale.");
    j.janet_def(mod, "begin-target!", j.janet_wrap_cfunction(&cfunBeginTarget), "(fbl.draw/begin-target! handle clear?)\n\nRedirect subsequent queued 2D draws into a render texture handle from fbl.render/create-render-texture!. Optional clear is an [r g b] or [r g b a] 0-255 color (default transparent black). Coordinates inside the target use raw target pixels and ignore the overlay UI scale. Close it with fbl.draw/end-target!.");
    j.janet_def(mod, "end-target!", j.janet_wrap_cfunction(&cfunEndTarget), "(fbl.draw/end-target!)\n\nClose the current render texture draw target and return queued 2D draws to the viewport.");
    // Re-merge so the merged prefix bindings see the cfuns just bound.
    try fbl.merge(env, "draw");
}

pub fn clearRegistered(q: *draw.Queue) void {
    if (registered == q) {
        registered = null;
        registered_ui = null;
    }
}

var msg_buf: [256]u8 = undefined;

fn uiScale() f32 {
    if (registered) |q| {
        if (q.target_active) return 1;
    }
    return registered_ui.?.ui_scale;
}

fn scaledVec2(v: [2]f32, scale: f32) [2]f32 {
    return .{ v[0] * scale, v[1] * scale };
}

fn scaledVec3(v: [3]f32, scale: f32) [3]f32 {
    return .{ v[0] * scale, v[1] * scale, v[2] * scale };
}

fn scaledPixel(value: j.Janet, name: []const u8, what: []const u8, min: c_int, max: c_int, scale: f32) c_int {
    const raw = readPixel(value, name, what, min, max);
    const scaled = @round(@as(f64, @floatFromInt(raw)) * @as(f64, scale));
    const low: f64 = @floatFromInt(min);
    const high: f64 = @floatFromInt(max);
    return @intFromFloat(@max(low, @min(high, scaled)));
}

fn seqLen(v: j.Janet) ?i32 {
    if (j.janet_checktype(v, j.JANET_TUPLE) != 0 or j.janet_checktype(v, j.JANET_ARRAY) != 0)
        return j.janet_length(v);
    return null;
}

// The panic helpers return noreturn, but the format may need a buffer
// sized to the name; a fixed buffer with a static fallback keeps every
// call site small.
fn numberAt(v: j.Janet, i: i32, name: []const u8, what: []const u8) f32 {
    return readScalar(j.janet_get(v, j.janet_wrap_integer(i)), name, what);
}

fn readVec3(v: j.Janet, name: []const u8, what: []const u8) [3]f32 {
    const n = seqLen(v) orelse {
        fbl.panicFmt(&msg_buf, "fbl.draw/{s}: {s} must be a number tuple", .{ name, what });
    };
    if (n != 3) {
        fbl.panicFmt(&msg_buf, "fbl.draw/{s}: {s} must have 3 numbers", .{ name, what });
    }
    return .{
        numberAt(v, 0, name, what),
        numberAt(v, 1, name, what),
        numberAt(v, 2, name, what),
    };
}

fn readScalar(v: j.Janet, name: []const u8, what: []const u8) f32 {
    return fbl.finiteFloat(v) orelse
        fbl.panicFmt(&msg_buf, "fbl.draw/{s}: {s} must be a finite number", .{ name, what });
}

fn readPixel(v: j.Janet, name: []const u8, what: []const u8, min: c_int, max: c_int) c_int {
    if (j.janet_checktype(v, j.JANET_NUMBER) != 0) {
        const n = j.janet_unwrap_number(v);
        if (n >= @as(f64, @floatFromInt(min)) and n <= @as(f64, @floatFromInt(max))) return @intFromFloat(n);
    }
    fbl.panicFmt(&msg_buf, "fbl.draw/{s}: {s} must be in {d}..{d}", .{ name, what, min, max });
}

fn readColor(v: j.Janet, name: []const u8) [4]u8 {
    const n = seqLen(v) orelse {
        fbl.panicFmt(&msg_buf, "fbl.draw/{s}: color must be [r g b] or [r g b a]", .{name});
    };
    if (n != 3 and n != 4) {
        fbl.panicFmt(&msg_buf, "fbl.draw/{s}: color must have 3 or 4 numbers", .{name});
    }
    var c: [4]u8 = .{ 255, 255, 255, 255 };
    for (0..@intCast(n)) |i| {
        const raw = numberAt(v, @intCast(i), name, "color");
        if (!(raw >= 0 and raw <= 255)) {
            fbl.panicFmt(&msg_buf, "fbl.draw/{s}: color entries must be in 0-255", .{name});
        }
        c[i] = @intFromFloat(raw);
    }
    return c;
}

fn push(item: draw.Item) j.Janet {
    const queue = registered.?;
    if (queue.push(item)) |_| {
        return j.janet_wrap_nil();
    } else |_| {
        switch (item.kind) {
            .text, .text_ex => queue.allocator.free(item.text),
            .line2d, .triangle, .triangle_wires, .polygon, .polygon_wires, .spline => queue.allocator.free(item.points),
            else => {},
        }
        j.janet_panic("fbl.draw: out of memory queueing a draw");
    }
}

// 3-arg or 4-arg (optional rotation quaternion). Raw cfuns: jz.cfun
// fixes arity, while a rotation knob must stay optional for existing
// scripts.
fn cfunCubeRaw(comptime kind: draw.Kind, comptime name: []const u8, argc: i32, argv: [*c]j.Janet) j.Janet {
    if (argc != 3 and argc != 4) j.janet_arity(argc, 3, 4);
    var rot: [4]f32 = .{ 0, 0, 0, 1 };
    if (argc == 4) rot = quatIfSet(argv[3], name);
    return push(.{
        .kind = kind,
        .pos = readVec3(argv[0], name, "pos"),
        .params = readVec3(argv[1], name, "he"),
        .color = readColor(argv[2], name),
        .rot = rot,
    });
}

fn cfunCube(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    return cfunCubeRaw(.cube, "cube!", argc, argv);
}

fn cfunCubeWires(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    return cfunCubeRaw(.cube_wires, "cube-wires!", argc, argv);
}

// Optional 4th argument: rotation quaternion [x y z w]; nil -> identity.
fn quatIfSet(v: j.Janet, comptime name: []const u8) [4]f32 {
    if (j.janet_checktype(v, j.JANET_NIL) != 0) return .{ 0, 0, 0, 1 };
    if (j.janet_checktype(v, j.JANET_TUPLE) == 0 and j.janet_checktype(v, j.JANET_ARRAY) == 0) {
        fbl.panicFmt(&msg_buf, "fbl.draw/{s}: rot must be a number tuple", .{name});
    }
    if (j.janet_length(v) != 4) {
        fbl.panicFmt(&msg_buf, "fbl.draw/{s}: rot must have 4 numbers", .{name});
    }
    var q: [4]f32 = undefined;
    inline for (0..4) |i| q[i] = numberAt(v, @intCast(i), name, "rot");
    const ql = @sqrt(q[0] * q[0] + q[1] * q[1] + q[2] * q[2] + q[3] * q[3]);
    if (ql > 0) {
        q = .{ q[0] / ql, q[1] / ql, q[2] / ql, q[3] / ql };
    } else {
        return .{ 0, 0, 0, 1 };
    }
    return q;
}

fn cfunSphere(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    j.janet_arity(argc, 3, 4);
    var item: draw.Item = .{
        .kind = .sphere,
        .pos = readVec3(argv[0], "sphere!", "pos"),
        .params = .{ readScalar(argv[1], "sphere!", "radius"), 0, 0 },
        .color = readColor(argv[2], "sphere!"),
    };
    if (argc == 4) {
        if (j.janet_checktype(argv[3], j.JANET_NUMBER) == 0)
            j.janet_panic("fbl.draw/sphere!: position-source must be an entity id");
        const id = j.janet_unwrap_number(argv[3]);
        if (!(id >= 1 and id <= std.math.maxInt(u32) and id == @floor(id)))
            j.janet_panic("fbl.draw/sphere!: position-source must be an entity id");
        item.position_source = @fromBackingInt(@intCast(@as(u32, @intFromFloat(id))));
    }
    return push(item);
}

fn sphereWires(pos: j.Janet, radius: j.Janet, color: j.Janet) j.Janet {
    return push(.{
        .kind = .sphere_wires,
        .pos = readVec3(pos, "sphere-wires!", "pos"),
        .params = .{ readScalar(radius, "sphere-wires!", "radius"), 0, 0 },
        .color = readColor(color, "sphere-wires!"),
    });
}

fn capsule(pos: j.Janet, half_height: j.Janet, radius: j.Janet, color: j.Janet) j.Janet {
    return push(.{
        .kind = .capsule,
        .pos = readVec3(pos, "capsule!", "pos"),
        .params = .{
            readScalar(half_height, "capsule!", "half-height"),
            readScalar(radius, "capsule!", "radius"),
            0,
        },
        .color = readColor(color, "capsule!"),
    });
}

fn cylinder(pos: j.Janet, half_height: j.Janet, radius: j.Janet, color: j.Janet) j.Janet {
    return push(.{
        .kind = .cylinder,
        .pos = readVec3(pos, "cylinder!", "pos"),
        .params = .{
            readScalar(half_height, "cylinder!", "half-height"),
            readScalar(radius, "cylinder!", "radius"),
            0,
        },
        .color = readColor(color, "cylinder!"),
    });
}

fn line(from: j.Janet, to: j.Janet, color: j.Janet) j.Janet {
    return push(.{
        .kind = .line,
        .pos = readVec3(from, "line!", "from"),
        .params = readVec3(to, "line!", "to"),
        .color = readColor(color, "line!"),
    });
}

fn plane(pos: j.Janet, hx_hz: j.Janet, color: j.Janet) j.Janet {
    const n = seqLen(hx_hz) orelse {
        fbl.panicFmt(&msg_buf, "fbl.draw/plane!: [hx hz] must be a number tuple", .{});
    };
    if (n != 2) {
        fbl.panicFmt(&msg_buf, "fbl.draw/plane!: [hx hz] must have 2 numbers", .{});
    }
    return push(.{
        .kind = .plane,
        .pos = readVec3(pos, "plane!", "pos"),
        .params = .{
            numberAt(hx_hz, 0, "plane!", "hx hz"),
            numberAt(hx_hz, 1, "plane!", "hx hz"),
            0,
        },
        .color = readColor(color, "plane!"),
    });
}

fn grid(rows: j.Janet, spacing: j.Janet) j.Janet {
    return push(.{
        .kind = .grid,
        .params = .{ readScalar(spacing, "grid!", "spacing"), 0, 0 },
        .pixels = .{ readPixel(rows, "grid!", "rows", 0, 65535), 0, 0 },
    });
}

fn circleWires(center: j.Janet, radius: j.Janet, color: j.Janet) j.Janet {
    if (seqLen(center) != 2) j.janet_panic("fbl.draw/circle-wires!: center must have 2 numbers");
    const r = readScalar(radius, "circle-wires!", "radius");
    if (r <= 0) j.janet_panic("fbl.draw/circle-wires!: radius must be positive");
    const scale = uiScale();
    return push(.{
        .kind = .circle_wires,
        .pos = scaledVec3(.{
            numberAt(center, 0, "circle-wires!", "center"),
            numberAt(center, 1, "circle-wires!", "center"),
            0,
        }, scale),
        .params = .{ r * scale, 0, 0 },
        .color = readColor(color, "circle-wires!"),
    });
}

fn queueRectangle(kind: draw.Kind, name: []const u8, bounds: j.Janet, color: j.Janet) j.Janet {
    if (seqLen(bounds) != 4) fbl.panicFmt(&msg_buf, "fbl.draw/{s}: bounds must be [x y width height]", .{name});
    const width = numberAt(bounds, 2, name, "width");
    const height = numberAt(bounds, 3, name, "height");
    if (width <= 0 or height <= 0) fbl.panicFmt(&msg_buf, "fbl.draw/{s}: width and height must be positive", .{name});
    const scale = uiScale();
    return push(.{
        .kind = kind,
        .pos = scaledVec3(.{ numberAt(bounds, 0, name, "x"), numberAt(bounds, 1, name, "y"), 0 }, scale),
        .params = .{ width * scale, height * scale, if (kind == .rectangle_wires) @max(1, scale) else 0 },
        .color = readColor(color, name),
    });
}

fn rectangle(bounds: j.Janet, color: j.Janet) j.Janet {
    return queueRectangle(.rectangle, "rectangle!", bounds, color);
}

fn rectangleWires(bounds: j.Janet, color: j.Janet) j.Janet {
    return queueRectangle(.rectangle_wires, "rectangle-wires!", bounds, color);
}

fn cfunBeginTarget(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    if (argc != 1 and argc != 2) j.janet_arity(argc, 1, 2);
    if (j.janet_checktype(argv[0], j.JANET_NUMBER) == 0)
        j.janet_panic("fbl.draw/begin-target!: expects a render texture handle");
    const n = j.janet_unwrap_number(argv[0]);
    if (!(n >= 1 and @floor(n) == n and n <= std.math.maxInt(u32)))
        j.janet_panic("fbl.draw/begin-target!: unknown render texture handle");
    const handle: u32 = @intFromFloat(n);
    if (!registered_ui.?.isRenderTexture(handle))
        j.janet_panic("fbl.draw/begin-target!: unknown render texture handle");
    const queue = registered.?;
    if (queue.target_active)
        j.janet_panic("fbl.draw/begin-target!: a draw target is already active");
    const clear: [4]u8 = if (argc == 2) readColor(argv[1], "begin-target!") else .{ 0, 0, 0, 0 };
    queue.target_active = true;
    return push(.{
        .kind = .target_begin,
        .handle = handle,
        .color = clear,
    });
}

fn cfunEndTarget(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    _ = argv;
    j.janet_fixarity(argc, 0);
    const queue = registered.?;
    if (!queue.target_active)
        j.janet_panic("fbl.draw/end-target!: no draw target is active");
    queue.target_active = false;
    return push(.{ .kind = .target_end });
}

fn cfunText(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    if (argc != 5 and argc != 6) j.janet_arity(argc, 5, 6);
    const msg = stringBytesOf(argv[0], "text!");
    const scale = uiScale();
    if (argc == 5) {
        const pixels = [3]c_int{
            scaledPixel(argv[1], "text!", "x", std.math.minInt(c_int), std.math.maxInt(c_int), scale),
            scaledPixel(argv[2], "text!", "y", std.math.minInt(c_int), std.math.maxInt(c_int), scale),
            scaledPixel(argv[3], "text!", "size", 1, std.math.maxInt(c_int), scale),
        };
        const rgba = readColor(argv[4], "text!");
        const copied = registered.?.allocator.dupeSentinel(u8, msg, 0) catch
            j.janet_panic("fbl.draw: out of memory queueing a draw");
        return push(.{
            .kind = .text,
            .pixels = pixels,
            .color = rgba,
            .text = copied,
        });
    }
    const x = readScalar(argv[1], "text!", "x") * scale;
    const y = readScalar(argv[2], "text!", "y") * scale;
    const size = readTextSize(argv[3], "text!") * scale;
    const color = readColor(argv[4], "text!");
    if (!fbl.isMap(argv[5])) j.janet_panic("fbl.draw/text!: opts must be a table or struct");
    const opts = textOptions(argv[5], "text!");
    if (!registered_ui.?.fontExists(opts.font))
        j.janet_panic("fbl.draw/text!: unknown font handle");
    const queue = registered.?;
    var lines: std.ArrayListUnmanaged(ui.LayoutLine) = .empty;
    defer lines.deinit(queue.allocator);
    const spacing = opts.spacing * scale;
    const layout = registered_ui.?.layoutText(queue.allocator, msg, .{
        .font = opts.font,
        .size = size,
        .spacing = spacing,
        .line_height = opts.line_height,
        .wrap_width = if (opts.width) |w| w * scale else null,
    }, &lines) catch j.janet_panic("fbl.draw/text!: out of memory laying out text");
    const y_offset: f32 = switch (opts.valign_dir) {
        .top => 0,
        .middle => -layout.height / 2,
        .bottom => -layout.height,
    };
    for (layout.lines, 0..) |row_text, index| {
        const line_x = switch (opts.align_dir) {
            .left => x,
            .center => x - row_text.width / 2,
            .right => x - row_text.width,
        };
        const line_y = y + y_offset + @as(f32, @floatFromInt(index)) * layout.line_step;
        const copied = queue.allocator.dupeSentinel(u8, row_text.text, 0) catch
            j.janet_panic("fbl.draw/text!: out of memory queueing a draw");
        _ = push(.{
            .kind = .text_ex,
            .pos = .{ line_x, line_y, 0 },
            .params = .{ size, spacing, 0 },
            .color = color,
            .handle = opts.font,
            .text = copied,
        });
    }
    return j.janet_wrap_nil();
}

const TextOptions = struct {
    font: u32 = 0,
    align_dir: ui.Align = .left,
    valign_dir: ui.VAlign = .top,
    width: ?f32 = null,
    line_height: f32 = 1.2,
    spacing: f32 = 1,
};

fn cfunTextSize(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    if (argc != 2 and argc != 3) j.janet_arity(argc, 2, 3);
    const msg = stringBytesOf(argv[0], "text-size");
    const scale = uiScale();
    const size = readTextSize(argv[1], "text-size") * scale;
    var opts = TextOptions{};
    if (argc == 3) {
        if (!fbl.isMap(argv[2])) j.janet_panic("fbl.draw/text-size: opts must be a table or struct");
        opts = textOptions(argv[2], "text-size");
    }
    if (!registered_ui.?.fontExists(opts.font))
        j.janet_panic("fbl.draw/text-size: unknown font handle");
    const queue = registered.?;
    var lines: std.ArrayListUnmanaged(ui.LayoutLine) = .empty;
    defer lines.deinit(queue.allocator);
    const layout = registered_ui.?.layoutText(queue.allocator, msg, .{
        .font = opts.font,
        .size = size,
        .spacing = opts.spacing * scale,
        .line_height = opts.line_height,
        .wrap_width = if (opts.width) |w| w * scale else null,
    }, &lines) catch j.janet_panic("fbl.draw/text-size: out of memory measuring text");
    const kw = j.janet_ckeywordv;
    const out = j.janet_struct_begin(3);
    j.janet_struct_put(out, kw("width"), j.janet_wrap_number(layout.width / scale));
    j.janet_struct_put(out, kw("height"), j.janet_wrap_number(layout.height / scale));
    j.janet_struct_put(out, kw("lines"), j.janet_wrap_integer(@intCast(layout.lines.len)));
    return j.janet_wrap_struct(j.janet_struct_end(out));
}

fn stringBytesOf(v: j.Janet, fname: []const u8) []const u8 {
    const s = j.janet_to_string(v);
    const head = j.janet_string_head(s);
    _ = fname;
    return s[0..@intCast(head.*.length)];
}

fn readTextSize(v: j.Janet, fname: []const u8) f32 {
    const size = readScalar(v, fname, "size");
    if (!(size >= 1 and size <= 4096))
        fbl.panicFmt(&msg_buf, "fbl.draw/{s}: size must be in 1..4096", .{fname});
    return size;
}

fn optNum(props: j.Janet, key: [*:0]const u8, fname: []const u8, default: f32) f32 {
    const v = j.janet_get(props, j.janet_ckeywordv(key));
    if (j.janet_checktype(v, j.JANET_NIL) != 0) return default;
    if (j.janet_checktype(v, j.JANET_NUMBER) == 0)
        fbl.panicFmt(&msg_buf, "fbl.draw/{s}: :{s} must be a number", .{ fname, key });
    const n: f32 = @floatCast(j.janet_unwrap_number(v));
    if (!std.math.isFinite(n))
        fbl.panicFmt(&msg_buf, "fbl.draw/{s}: :{s} must be finite", .{ fname, key });
    return n;
}

fn textOptions(props: j.Janet, fname: []const u8) TextOptions {
    var opts = TextOptions{};
    const font_v = j.janet_get(props, j.janet_ckeywordv("font"));
    if (j.janet_checktype(font_v, j.JANET_NIL) == 0) {
        if (j.janet_checktype(font_v, j.JANET_NUMBER) == 0)
            fbl.panicFmt(&msg_buf, "fbl.draw/{s}: :font must be a font handle", .{fname});
        const n = j.janet_unwrap_number(font_v);
        if (!(n >= 0 and @floor(n) == n and n <= std.math.maxInt(u32)))
            fbl.panicFmt(&msg_buf, "fbl.draw/{s}: unknown font handle", .{fname});
        opts.font = @intFromFloat(n);
    }
    const align_v = j.janet_get(props, j.janet_ckeywordv("align"));
    if (j.janet_checktype(align_v, j.JANET_NIL) == 0) {
        const name = fbl.valueName(align_v) orelse
            fbl.panicFmt(&msg_buf, "fbl.draw/{s}: :align must be a keyword", .{fname});
        if (std.mem.eql(u8, name, "left")) {
            opts.align_dir = .left;
        } else if (std.mem.eql(u8, name, "center")) {
            opts.align_dir = .center;
        } else if (std.mem.eql(u8, name, "right")) {
            opts.align_dir = .right;
        } else {
            fbl.panicFmt(&msg_buf, "fbl.draw/{s}: :align must be :left, :center, or :right", .{fname});
        }
    }
    const valign_v = j.janet_get(props, j.janet_ckeywordv("valign"));
    if (j.janet_checktype(valign_v, j.JANET_NIL) == 0) {
        const name = fbl.valueName(valign_v) orelse
            fbl.panicFmt(&msg_buf, "fbl.draw/{s}: :valign must be a keyword", .{fname});
        if (std.mem.eql(u8, name, "top")) {
            opts.valign_dir = .top;
        } else if (std.mem.eql(u8, name, "middle")) {
            opts.valign_dir = .middle;
        } else if (std.mem.eql(u8, name, "bottom")) {
            opts.valign_dir = .bottom;
        } else {
            fbl.panicFmt(&msg_buf, "fbl.draw/{s}: :valign must be :top, :middle, or :bottom", .{fname});
        }
    }
    const width_v = j.janet_get(props, j.janet_ckeywordv("width"));
    if (j.janet_checktype(width_v, j.JANET_NIL) == 0) {
        const width = optNum(props, "width", fname, 0);
        if (!(width > 0)) fbl.panicFmt(&msg_buf, "fbl.draw/{s}: :width must be positive", .{fname});
        opts.width = width;
    }
    const lh = optNum(props, "line-height", fname, opts.line_height);
    if (!(lh > 0)) fbl.panicFmt(&msg_buf, "fbl.draw/{s}: :line-height must be positive", .{fname});
    opts.line_height = lh;
    const spacing = optNum(props, "spacing", fname, opts.spacing);
    if (!(spacing >= 0)) fbl.panicFmt(&msg_buf, "fbl.draw/{s}: :spacing must be >= 0", .{fname});
    opts.spacing = spacing;
    return opts;
}

fn readVec2(v: j.Janet, name: []const u8, what: []const u8) [2]f32 {
    if (seqLen(v) != 2)
        fbl.panicFmt(&msg_buf, "fbl.draw/{s}: {s} must have 2 numbers", .{ name, what });
    return .{
        numberAt(v, 0, name, what),
        numberAt(v, 1, name, what),
    };
}

fn optVec2(props: j.Janet, key: [*:0]const u8, fname: []const u8, default: [2]f32) [2]f32 {
    const v = j.janet_get(props, j.janet_ckeywordv(key));
    if (j.janet_checktype(v, j.JANET_NIL) != 0) return default;
    return readVec2(v, fname, std.mem.span(key));
}

fn optVec4(props: j.Janet, key: [*:0]const u8, fname: []const u8) ?[4]f32 {
    const v = j.janet_get(props, j.janet_ckeywordv(key));
    if (j.janet_checktype(v, j.JANET_NIL) != 0) return null;
    if (seqLen(v) != 4)
        fbl.panicFmt(&msg_buf, "fbl.draw/{s}: :{s} must have 4 numbers", .{ fname, key });
    var out: [4]f32 = undefined;
    for (&out, 0..) |*entry, i| entry.* = numberAt(v, @intCast(i), fname, std.mem.span(key));
    return out;
}

fn optColor(props: j.Janet, fname: []const u8) [4]u8 {
    const v = j.janet_get(props, j.janet_ckeywordv("color"));
    if (j.janet_checktype(v, j.JANET_NIL) != 0) return .{ 255, 255, 255, 255 };
    return readColor(v, fname);
}

fn ownPoints(points: []const [2]f32) []const [2]f32 {
    const owned = registered.?.allocator.dupe([2]f32, points) catch
        j.janet_panic("fbl.draw: out of memory queueing a draw");
    return owned;
}

fn pointListOf(v: j.Janet, name: []const u8, min_count: usize) []const [2]f32 {
    const n = seqLen(v) orelse
        fbl.panicFmt(&msg_buf, "fbl.draw/{s}: points must be an array or tuple", .{name});
    if (n < @as(i32, @intCast(min_count)))
        fbl.panicFmt(&msg_buf, "fbl.draw/{s}: needs at least {d} points", .{ name, min_count });
    var i: i32 = 0;
    while (i < n) : (i += 1) {
        _ = readVec2(j.janet_get(v, j.janet_wrap_integer(i)), name, "points");
    }
    const scale = uiScale();
    const owned = registered.?.allocator.alloc([2]f32, @intCast(n)) catch
        j.janet_panic("fbl.draw: out of memory queueing a draw");
    i = 0;
    while (i < n) : (i += 1) {
        owned[@intCast(i)] = scaledVec2(readVec2(j.janet_get(v, j.janet_wrap_integer(i)), name, "points"), scale);
    }
    return owned;
}

fn readTextureHandle(v: j.Janet, fname: []const u8) struct { handle: u32, size: [2]f32 } {
    if (j.janet_checktype(v, j.JANET_NUMBER) == 0)
        fbl.panicFmt(&msg_buf, "fbl.draw/{s}: expects a texture handle", .{fname});
    const n = j.janet_unwrap_number(v);
    if (!(n >= 1 and @floor(n) == n and n <= std.math.maxInt(u32)))
        fbl.panicFmt(&msg_buf, "fbl.draw/{s}: unknown texture handle", .{fname});
    const handle: u32 = @intFromFloat(n);
    const size = registered_ui.?.textureSize(handle) orelse
        fbl.panicFmt(&msg_buf, "fbl.draw/{s}: unknown texture handle", .{fname});
    return .{ .handle = handle, .size = size };
}

fn cfunLine2d(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    if (argc != 3 and argc != 4) j.janet_arity(argc, 3, 4);
    const scale = uiScale();
    const from = scaledVec2(readVec2(argv[0], "line-2d!", "from"), scale);
    const to = scaledVec2(readVec2(argv[1], "line-2d!", "to"), scale);
    const color = readColor(argv[2], "line-2d!");
    const thickness = if (argc == 4) blk: {
        const t = readScalar(argv[3], "line-2d!", "thickness");
        if (!(t > 0)) fbl.panicFmt(&msg_buf, "fbl.draw/line-2d!: thickness must be positive", .{});
        break :blk t * scale;
    } else scale;
    const points = [_][2]f32{ from, to };
    return push(.{
        .kind = .line2d,
        .params = .{ thickness, 0, 0 },
        .color = color,
        .points = ownPoints(&points),
    });
}

fn circle(center: j.Janet, radius: j.Janet, color: j.Janet) j.Janet {
    if (seqLen(center) != 2) j.janet_panic("fbl.draw/circle!: center must have 2 numbers");
    const r = readScalar(radius, "circle!", "radius");
    if (!(r > 0)) j.janet_panic("fbl.draw/circle!: radius must be positive");
    const scale = uiScale();
    return push(.{
        .kind = .circle,
        .pos = scaledVec3(.{
            numberAt(center, 0, "circle!", "center"),
            numberAt(center, 1, "circle!", "center"),
            0,
        }, scale),
        .params = .{ r * scale, 0, 0 },
        .color = readColor(color, "circle!"),
    });
}

fn ellipseRaw(kind: draw.Kind, name: []const u8, center: j.Janet, radii: j.Janet, color: j.Janet) j.Janet {
    if (seqLen(center) != 2) fbl.panicFmt(&msg_buf, "fbl.draw/{s}: center must have 2 numbers", .{name});
    if (seqLen(radii) != 2) fbl.panicFmt(&msg_buf, "fbl.draw/{s}: radii must be [rx ry]", .{name});
    const rx = numberAt(radii, 0, name, "radii");
    const ry = numberAt(radii, 1, name, "radii");
    if (!(rx > 0 and ry > 0)) fbl.panicFmt(&msg_buf, "fbl.draw/{s}: radii must be positive", .{name});
    const scale = uiScale();
    return push(.{
        .kind = kind,
        .pos = scaledVec3(.{
            numberAt(center, 0, name, "center"),
            numberAt(center, 1, name, "center"),
            0,
        }, scale),
        .params = .{ rx * scale, ry * scale, 0 },
        .color = readColor(color, name),
    });
}

fn ellipse(center: j.Janet, radii: j.Janet, color: j.Janet) j.Janet {
    return ellipseRaw(.ellipse, "ellipse!", center, radii, color);
}

fn ellipseWires(center: j.Janet, radii: j.Janet, color: j.Janet) j.Janet {
    return ellipseRaw(.ellipse_wires, "ellipse-wires!", center, radii, color);
}

fn triangleRaw(kind: draw.Kind, name: []const u8, a: j.Janet, b: j.Janet, c: j.Janet, color: j.Janet) j.Janet {
    const points = [_][2]f32{
        readVec2(a, name, "a"),
        readVec2(b, name, "b"),
        readVec2(c, name, "c"),
    };
    return push(.{
        .kind = kind,
        .color = readColor(color, name),
        .points = ownPoints(&points),
    });
}

fn triangle(a: j.Janet, b: j.Janet, c: j.Janet, color: j.Janet) j.Janet {
    return triangleRaw(.triangle, "triangle!", a, b, c, color);
}

fn triangleWires(a: j.Janet, b: j.Janet, c: j.Janet, color: j.Janet) j.Janet {
    return triangleRaw(.triangle_wires, "triangle-wires!", a, b, c, color);
}

fn polygon(points: j.Janet, color: j.Janet) j.Janet {
    return push(.{
        .kind = .polygon,
        .color = readColor(color, "polygon!"),
        .points = pointListOf(points, "polygon!", 3),
    });
}

fn polygonWires(points: j.Janet, color: j.Janet) j.Janet {
    return push(.{
        .kind = .polygon_wires,
        .color = readColor(color, "polygon-wires!"),
        .points = pointListOf(points, "polygon-wires!", 3),
    });
}

fn cfunSpline(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    if (argc != 2 and argc != 3) j.janet_arity(argc, 2, 3);
    // raylib spline kind index: 0 linear, 1 basis, 2 catmull-rom, 3 quadratic, 4 cubic.
    var subkind: c_int = 2;
    var min_points: usize = 4;
    var thickness: f32 = 2;
    if (argc == 3) {
        if (!fbl.isMap(argv[2])) j.janet_panic("fbl.draw/spline!: opts must be a table or struct");
        const props = argv[2];
        const kind_v = j.janet_get(props, j.janet_ckeywordv("kind"));
        if (j.janet_checktype(kind_v, j.JANET_NIL) == 0) {
            const name = fbl.valueName(kind_v) orelse
                j.janet_panic("fbl.draw/spline!: :kind must be a keyword");
            if (std.mem.eql(u8, name, "linear")) {
                subkind = 0;
                min_points = 2;
            } else if (std.mem.eql(u8, name, "basis")) {
                subkind = 1;
                min_points = 4;
            } else if (std.mem.eql(u8, name, "catmull-rom")) {
                subkind = 2;
                min_points = 4;
            } else if (std.mem.eql(u8, name, "bezier-quadratic")) {
                subkind = 3;
                min_points = 3;
            } else if (std.mem.eql(u8, name, "bezier-cubic")) {
                subkind = 4;
                min_points = 4;
            } else {
                j.janet_panic("fbl.draw/spline!: unknown :kind");
            }
        }
        thickness = optNum(props, "thickness", "spline!", thickness);
        if (!(thickness > 0)) j.janet_panic("fbl.draw/spline!: :thickness must be positive");
    }
    const color = readColor(argv[1], "spline!");
    const points = pointListOf(argv[0], "spline!", min_points);
    const scale = uiScale();
    return push(.{
        .kind = .spline,
        .params = .{ thickness * scale, 0, 0 },
        .pixels = .{ subkind, 0, 0 },
        .color = color,
        .points = points,
    });
}

fn cfunTexture(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    if (argc != 2 and argc != 3) j.janet_arity(argc, 2, 3);
    const tex = readTextureHandle(argv[0], "texture!");
    const pos = readVec2(argv[1], "texture!", "pos");
    var opts: ?j.Janet = null;
    if (argc == 3) {
        if (!fbl.isMap(argv[2])) j.janet_panic("fbl.draw/texture!: opts must be a table or struct");
        opts = argv[2];
    }
    var dest = tex.size;
    var src: [4]f32 = .{ 0, 0, tex.size[0], tex.size[1] };
    var color: [4]u8 = .{ 255, 255, 255, 255 };
    var rotation: f32 = 0;
    var origin: [2]f32 = .{ 0, 0 };
    if (opts) |props| {
        if (j.janet_checktype(j.janet_get(props, j.janet_ckeywordv("size")), j.JANET_NIL) == 0) {
            dest = optVec2(props, "size", "texture!", dest);
            if (!(dest[0] > 0 and dest[1] > 0)) j.janet_panic("fbl.draw/texture!: :size must be positive");
        }
        if (optVec4(props, "src", "texture!")) |s| {
            if (!(s[2] > 0 and s[3] > 0)) j.janet_panic("fbl.draw/texture!: :src must have positive width and height");
            if (s[0] < 0 or s[1] < 0 or s[0] + s[2] > tex.size[0] + 0.01 or s[1] + s[3] > tex.size[1] + 0.01)
                j.janet_panic("fbl.draw/texture!: :src rectangle is outside the texture");
            src = s;
        }
        color = optColor(props, "texture!");
        rotation = optNum(props, "rotation", "texture!", rotation);
        origin = optVec2(props, "origin", "texture!", origin);
    }
    const scale = uiScale();
    const scaled_pos = scaledVec2(pos, scale);
    const scaled_origin = scaledVec2(origin, scale);
    return push(.{
        .kind = .texture,
        .pos = .{ scaled_pos[0], scaled_pos[1], 0 },
        .params = .{ dest[0] * scale, dest[1] * scale, rotation },
        .src = src,
        .origin = scaled_origin,
        .color = color,
        .handle = tex.handle,
    });
}

fn cfunSprite(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
    if (argc != 4 and argc != 5) j.janet_arity(argc, 4, 5);
    const tex = readTextureHandle(argv[0], "sprite!");
    if (j.janet_checktype(argv[1], j.JANET_NUMBER) == 0)
        j.janet_panic("fbl.draw/sprite!: frame must be a non-negative integer");
    const frame_n = j.janet_unwrap_number(argv[1]);
    if (!(frame_n >= 0 and @floor(frame_n) == frame_n and frame_n <= std.math.maxInt(i32)))
        j.janet_panic("fbl.draw/sprite!: frame must be a non-negative integer");
    const frame: i64 = @intFromFloat(frame_n);
    const cell = readVec2(argv[2], "sprite!", "cell");
    if (!(cell[0] > 0 and cell[1] > 0)) j.janet_panic("fbl.draw/sprite!: cell must be positive");
    const pos = readVec2(argv[3], "sprite!", "pos");
    var opts: ?j.Janet = null;
    if (argc == 5) {
        if (!fbl.isMap(argv[4])) j.janet_panic("fbl.draw/sprite!: opts must be a table or struct");
        opts = argv[4];
    }
    const cols: i64 = @intFromFloat(@floor(tex.size[0] / cell[0]));
    const rows: i64 = @intFromFloat(@floor(tex.size[1] / cell[1]));
    if (cols < 1 or rows < 1 or frame >= cols * rows)
        j.janet_panic("fbl.draw/sprite!: frame is outside the sprite sheet");
    const src: [4]f32 = .{
        @as(f32, @floatFromInt(@mod(frame, cols))) * cell[0],
        @as(f32, @floatFromInt(@divTrunc(frame, cols))) * cell[1],
        cell[0],
        cell[1],
    };
    var sprite_scale: f32 = 1;
    var color: [4]u8 = .{ 255, 255, 255, 255 };
    var rotation: f32 = 0;
    var origin: [2]f32 = .{ 0, 0 };
    if (opts) |props| {
        sprite_scale = optNum(props, "scale", "sprite!", sprite_scale);
        if (!(sprite_scale > 0)) j.janet_panic("fbl.draw/sprite!: :scale must be positive");
        color = optColor(props, "sprite!");
        rotation = optNum(props, "rotation", "sprite!", rotation);
        origin = optVec2(props, "origin", "sprite!", origin);
    }
    const scale = uiScale();
    const scaled_pos = scaledVec2(pos, scale);
    const scaled_origin = scaledVec2(origin, scale);
    return push(.{
        .kind = .texture,
        .pos = .{ scaled_pos[0], scaled_pos[1], 0 },
        .params = .{ cell[0] * sprite_scale * scale, cell[1] * sprite_scale * scale, rotation },
        .src = src,
        .origin = scaled_origin,
        .color = color,
        .handle = tex.handle,
    });
}

test "draw cfuns queue geometry and text" {
    const engine = try @import("engine.zig").Engine.boot(.{});
    defer engine.shutdown();
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.draw/cube! [0 0 0] [1 1 1] [300 0 0])"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.draw/cube! [0 0 0] [1 1 1] [300 0 0] [0 0 0 1])"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.draw/cube! [0 0 0] [1 1 1] [1 0 0] [0 0 0])"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.draw/sphere! [0 0 0] :r [10 20 30])"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.draw/grid! 1e30 1)"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.draw/text! \"hi\" 10 20 1e30 [0 255 0])"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.draw/circle-wires! [10 20 30] 6 [255 0 0])"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.draw/circle-wires! [10 20] 0 [255 0 0])"));

    _ = try engine.eval("(fbl.draw/cube! [1 2 3] [1 1 1] [255 0 0 128])");
    _ = try engine.eval("(fbl.draw/cube! [0 0 0] [1 1 1] [255 0 0] [0 0 0.70710678 0.70710678])");
    _ = try engine.eval("(fbl.draw/line! [0 0 0] [1 2 3] [10 20 30])");
    _ = try engine.eval("(fbl.draw/grid! 12 1)");
    _ = try engine.eval("(fbl.draw/text! \"hi\" 10 20 24 [0 255 0])");
    _ = try engine.eval("(fbl.draw/circle-wires! [10.5 20] 6 [255 0 0 128])");
    const items = engine.draw.items.items;
    try std.testing.expectEqual(@as(usize, 6), items.len);
    try std.testing.expectEqual(draw.Kind.cube, items[0].kind);
    try std.testing.expectEqual(@as(f32, 2), items[0].pos[1]);
    try std.testing.expectEqual(@as(u8, 128), items[0].color[3]);
    try std.testing.expectApproxEqAbs(@as(f32, 0.70710678), items[1].rot[2], 0.0001);
    try std.testing.expectEqual(draw.Kind.line, items[2].kind);
    try std.testing.expectEqual(@as(f32, 3), items[2].params[2]);
    try std.testing.expectEqual(draw.Kind.grid, items[3].kind);
    try std.testing.expectEqual(draw.Kind.text, items[4].kind);
    try std.testing.expectEqualStrings("hi", items[4].text);
    try std.testing.expectEqual(draw.Kind.circle_wires, items[5].kind);
    try std.testing.expectEqual([3]f32{ 10.5, 20, 0 }, items[5].pos);
    try std.testing.expectEqual(@as(f32, 6), items[5].params[0]);
    try std.testing.expectEqual(@as(u8, 128), items[5].color[3]);

    engine.draw.clear();
    try std.testing.expectEqual(@as(usize, 0), engine.draw.len());
}

test "draw 2D primitives, splines, textures, and text layout queue items" {
    var stub = ui.TestHooks{ .char_width = 8, .line_height = 10 };
    const engine = try @import("engine.zig").Engine.boot(.{});
    defer engine.shutdown();
    engine.ui.setHooks(stub.hooks());
    _ = try engine.eval("(do (fbl.render/load-font! \"fonts/demo.ttf\" 24) (fbl.render/load-texture! \"sprites/sheet.png\") nil)");

    // Validation failures do not leave half queued items.
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.draw/circle! [10 10] 0 [255 0 0])"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.draw/ellipse! [10 10] [1 0] [255 0 0])"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.draw/polygon! [[0 0] [1 0]] [255 0 0])"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.draw/spline! [[0 0] [10 10] [20 0]] [255 0 0] {:kind :catmull-rom})"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.draw/texture! 1 [0 0])"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.draw/texture! 2 [0 0] {:src [0 0 100 10]})"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.draw/sprite! 2 9 [32 32] [0 0])"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.draw/text! \"hi\" 10 10 16 [255 255 255] {:font 99})"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.draw/text-size \"hi\" 16 {:align :bogus})"));

    _ = try engine.eval("(fbl.draw/line-2d! [0 0] [10 10] [255 255 255] 3)");
    _ = try engine.eval("(fbl.draw/circle! [10 10] 4 [255 0 0])");
    _ = try engine.eval("(fbl.draw/ellipse! [20 20] [5 3] [0 255 0])");
    _ = try engine.eval("(fbl.draw/ellipse-wires! [20 20] [5 3] [0 255 0])");
    _ = try engine.eval("(fbl.draw/triangle! [0 0] [10 0] [5 8] [0 0 255])");
    _ = try engine.eval("(fbl.draw/triangle-wires! [0 0] [10 0] [5 8] [0 0 255])");
    _ = try engine.eval("(fbl.draw/polygon! [[0 0] [10 0] [10 10] [0 10]] [50 60 70])");
    _ = try engine.eval("(fbl.draw/polygon-wires! [[0 0] [10 0] [10 10] [0 10]] [50 60 70])");
    _ = try engine.eval("(fbl.draw/spline! [[0 0] [10 10] [20 0] [30 10]] [255 200 0] {:kind :catmull-rom :thickness 3})");
    _ = try engine.eval("(fbl.draw/spline! [[0 0] [10 10] [20 0]] [255 200 0] {:kind :bezier-quadratic})");
    _ = try engine.eval("(fbl.draw/texture! 2 [20 30] {:size [64 64] :rotation 15 :origin [32 32] :color [255 0 0 200]})");
    _ = try engine.eval("(fbl.draw/sprite! 2 1 [32 32] [10 20] {:scale 2})");
    _ = try engine.eval("(fbl.draw/text! \"one two three\" 100 50 16 [255 255 255] {:font 1 :width 40 :align :center :valign :middle})");

    const items = engine.draw.items.items;
    var saw_spline = false;
    var saw_texture = false;
    var sprite_count: usize = 0;
    var text_x: f32 = 0;
    var text_count: usize = 0;
    for (items) |item| switch (item.kind) {
        .line2d => try std.testing.expectEqual(@as(f32, 3), item.params[0]),
        .circle => try std.testing.expectEqual(@as(f32, 4), item.params[0]),
        .ellipse => try std.testing.expectEqual(@as(f32, 5), item.params[0]),
        .ellipse_wires => {},
        .triangle => try std.testing.expectEqual(@as(usize, 3), item.points.len),
        .triangle_wires => {},
        .polygon => try std.testing.expectEqual(@as(usize, 4), item.points.len),
        .polygon_wires => {},
        .spline => {
            saw_spline = true;
            try std.testing.expect(item.points.len >= 3);
        },
        .texture => {
            saw_texture = true;
            if (item.src[0] == 32 and item.src[1] == 0 and item.src[2] == 32) {
                sprite_count += 1;
                try std.testing.expectEqual(@as(f32, 64), item.params[0]);
                try std.testing.expectEqual(@as(u32, 2), item.handle);
            } else {
                try std.testing.expectEqual(@as(f32, 64), item.params[0]);
                try std.testing.expectEqual(@as(u32, 2), item.handle);
                try std.testing.expectEqual(@as(u8, 200), item.color[3]);
            }
        },
        .text_ex => {
            text_count += 1;
            try std.testing.expectEqual(@as(u32, 1), item.handle);
            try std.testing.expectEqual(@as(f32, 1), item.params[1]);
            text_x = item.pos[0];
        },
        else => {},
    };
    try std.testing.expect(saw_spline);
    try std.testing.expect(saw_texture);
    try std.testing.expectEqual(@as(usize, 1), sprite_count);
    // "one two three" wrapped at 40px with 8px chars yields three centered lines.
    try std.testing.expectEqual(@as(usize, 3), text_count);
    try std.testing.expectApproxEqAbs(@as(f32, 100 - 20), text_x, 0.001);

    const size = try engine.eval("(fbl.draw/text-size \"one two three\" 16 {:font 1 :width 40 :line-height 2})");
    const kw = j.janet_ckeywordv;
    try std.testing.expectEqual(@as(c_int, 3), j.janet_unwrap_integer(j.janet_get(size, kw("lines"))));
    try std.testing.expectApproxEqAbs(@as(f64, 40), j.janet_unwrap_number(j.janet_get(size, kw("width"))), 0.001);
    try std.testing.expectApproxEqAbs(@as(f64, 50), j.janet_unwrap_number(j.janet_get(size, kw("height"))), 0.001);
}

test "ui scale multiplies overlay draws and text-size returns UI units" {
    var stub = ui.TestHooks{ .char_width = 8, .line_height = 10 };
    const engine = try @import("engine.zig").Engine.boot(.{});
    defer engine.shutdown();
    engine.ui.setHooks(stub.hooks());
    _ = try engine.eval("(do (fbl.render/load-font! \"fonts/demo.ttf\" 24) (fbl.render/load-texture! \"sprites/sheet.png\") nil)");

    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/set-ui-scale! 0)"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/set-ui-scale! 9)"));
    try std.testing.expectError(error.EvalFailed, engine.eval("(fbl.render/set-ui-scale! :big)"));
    try std.testing.expect(try engine.evalBoolean("(= 1 (fbl.render/ui-scale))"));
    try std.testing.expect(try engine.evalBoolean("(= 1 ((fbl.render/settings) :ui-scale))"));
    _ = try engine.eval("(fbl.render/set-ui-scale! 2)");
    try std.testing.expect(try engine.evalBoolean("(= 2 (fbl.render/ui-scale))"));
    try std.testing.expect(try engine.evalBoolean("(= 2 ((fbl.render/settings) :ui-scale))"));

    _ = try engine.eval("(fbl.draw/rectangle! [10 20 30 40] [255 255 255])");
    _ = try engine.eval("(fbl.draw/rectangle-wires! [10 20 30 40] [255 255 255])");
    _ = try engine.eval("(fbl.draw/circle! [5 6] 7 [255 0 0])");
    _ = try engine.eval("(fbl.draw/line-2d! [1 2] [3 4] [255 255 255] 5)");
    _ = try engine.eval("(fbl.draw/polygon! [[1 2] [3 4] [5 6]] [255 255 255])");
    _ = try engine.eval("(fbl.draw/spline! [[0 0] [10 10] [20 0]] [255 200 0] {:kind :bezier-quadratic :thickness 3})");
    _ = try engine.eval("(fbl.draw/texture! 2 [10 20] {:size [30 40] :origin [5 6] :src [1 2 3 4]})");
    _ = try engine.eval("(fbl.draw/sprite! 2 0 [16 16] [4 8] {:scale 2 :origin [3 4]})");
    _ = try engine.eval("(fbl.draw/text! \"hi\" 10 20 16 [255 255 255])");
    _ = try engine.eval("(fbl.draw/text! \"abcd\" 10 20 8 [255 255 255] {:font 1 :spacing 1 :width 10})");

    const items = engine.draw.items.items;
    try std.testing.expectEqual([3]f32{ 20, 40, 0 }, items[0].pos);
    try std.testing.expectEqual([3]f32{ 60, 80, 0 }, items[0].params);
    try std.testing.expectEqual(@as(f32, 0), items[0].params[2]);
    try std.testing.expectEqual([3]f32{ 20, 40, 0 }, items[1].pos);
    try std.testing.expectEqual([3]f32{ 60, 80, 2 }, items[1].params);
    try std.testing.expectEqual([3]f32{ 10, 12, 0 }, items[2].pos);
    try std.testing.expectEqual(@as(f32, 14), items[2].params[0]);
    try std.testing.expectEqual([2]f32{ 2, 4 }, items[3].points[0]);
    try std.testing.expectEqual([2]f32{ 6, 8 }, items[3].points[1]);
    try std.testing.expectEqual(@as(f32, 10), items[3].params[0]);
    try std.testing.expectEqual([2]f32{ 2, 4 }, items[4].points[0]);
    try std.testing.expectEqual([2]f32{ 10, 12 }, items[4].points[2]);
    try std.testing.expectEqual([2]f32{ 20, 20 }, items[5].points[1]);
    try std.testing.expectEqual(@as(f32, 6), items[5].params[0]);
    try std.testing.expectEqual([3]f32{ 20, 40, 0 }, items[6].pos);
    try std.testing.expectEqual([3]f32{ 60, 80, 0 }, items[6].params);
    try std.testing.expectEqual([4]f32{ 1, 2, 3, 4 }, items[6].src);
    try std.testing.expectEqual([2]f32{ 10, 12 }, items[6].origin);
    try std.testing.expectEqual([3]f32{ 8, 16, 0 }, items[7].pos);
    try std.testing.expectEqual([4]f32{ 0, 0, 16, 16 }, items[7].src);
    try std.testing.expectEqual([3]f32{ 64, 64, 0 }, items[7].params);
    try std.testing.expectEqual([2]f32{ 6, 8 }, items[7].origin);
    try std.testing.expectEqual([3]c_int{ 20, 40, 32 }, items[8].pixels);
    try std.testing.expectEqual(@as(f32, 20), items[9].pos[0]);
    try std.testing.expectEqual(@as(f32, 40), items[9].pos[1]);
    try std.testing.expectEqual(@as(f32, 16), items[9].params[0]);
    try std.testing.expectEqual(@as(f32, 2), items[9].params[1]);

    // Stub metrics: 8px per char at any size; actual wrap is 10*2=20px,
    // so 2 chars per line at actual size 16, reported back in UI units.
    const measured = try engine.eval("(fbl.draw/text-size \"abcd\" 8 {:font 1 :spacing 1 :width 10})");
    const kw = j.janet_ckeywordv;
    try std.testing.expectEqual(@as(c_int, 2), j.janet_unwrap_integer(j.janet_get(measured, kw("lines"))));
    try std.testing.expectApproxEqAbs(@as(f64, 8), j.janet_unwrap_number(j.janet_get(measured, kw("width"))), 0.001);
}
