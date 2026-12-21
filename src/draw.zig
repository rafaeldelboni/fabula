const std = @import("std");
const ecs = @import("ecs.zig");

// The fbl.draw queue (docs/protocol.md draw/): immediate-mode
// primitives queued from Janet during update callbacks, flushed by the
// host harness at present. Cleared automatically after each flush, so
// scripts call the fbul draw cfuns from :update/:create freely.
//
// Color is stored as RGBA u8; script colors are [r g b] or [r g b a]
// 0-255 tuples. Geometry params pack per kind into `params`.

pub const Kind = enum {
    cube,
    cube_wires,
    sphere,
    sphere_wires,
    capsule,
    cylinder,
    plane,
    grid,
    text,
    line,
    circle_wires,
    rectangle,
    rectangle_wires,
    line2d,
    circle,
    ellipse,
    ellipse_wires,
    triangle,
    triangle_wires,
    polygon,
    polygon_wires,
    spline,
    texture,
    text_ex,
    target_begin,
    target_end,
};

pub const Item = struct {
    kind: Kind,
    pos: [3]f32 = .{ 0, 0, 0 },
    position_source: ?ecs.Entity = null,
    // cube/cube-wires: half-extents [hx hy hz]; sphere/sphere-wires:
    // params[0] = radius; capsule/cylinder: params[0] = half-height,
    // params[1] = radius; plane: params[0] = hx, params[1] = hz;
    // grid: spacing; line: 3D end point.
    params: [3]f32 = .{ 0, 0, 0 },
    pixels: [3]c_int = .{ 0, 0, 0 },
    color: [4]u8 = .{ 255, 255, 255, 255 },
    // Optional rotation for cube/cube-wires (quaternion [x y z w]);
    // identity draws axis-aligned.
    rot: [4]f32 = .{ 0, 0, 0, 1 },
    // Text bytes with a trailing NUL for raylib's DrawText/DrawTextEx.
    // .text and .text_ex items own their bytes (allocated with the
    // queue's allocator and freed by clear()); producers pass copies,
    // never GC-managed Janet bytes.
    text: [:0]const u8 = "",
    // Font or texture handle. 0 is the default font for .text_ex.
    handle: u32 = 0,
    // Texture source rect [x y w h]; w <= 0 means full texture.
    src: [4]f32 = .{ 0, 0, 0, 0 },
    // Texture rotation origin offset from the destination top-left.
    origin: [2]f32 = .{ 0, 0 },
    // Owned 2D point list for line2d/triangle/polygon/spline items.
    points: []const [2]f32 = &.{},
};

pub const Queue = struct {
    allocator: std.mem.Allocator,
    items: std.ArrayListUnmanaged(Item) = .empty,
    // Set between begin-target! and end-target! so 2D draws inside a
    // render texture stay in raw target pixels (UI scale does not apply).
    target_active: bool = false,

    pub fn init(allocator: std.mem.Allocator) Queue {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Queue) void {
        self.clear();
        self.items.deinit(self.allocator);
        self.* = undefined;
    }

    pub fn push(self: *Queue, item: Item) std.mem.Allocator.Error!void {
        try self.items.append(self.allocator, item);
    }

    // Host harness flush: read items then drop everything (frees owned
    // text and point copies too).
    pub fn clear(self: *Queue) void {
        for (self.items.items) |item| {
            switch (item.kind) {
                .text, .text_ex => self.allocator.free(item.text),
                .line2d, .triangle, .triangle_wires, .polygon, .polygon_wires, .spline => self.allocator.free(item.points),
                else => {},
            }
        }
        self.items.clearRetainingCapacity();
        self.target_active = false;
    }

    pub fn len(self: *const Queue) usize {
        return self.items.items.len;
    }
};

test "push and clear items; text copies are owned" {
    var q = Queue.init(std.testing.allocator);
    defer q.deinit();

    try q.push(.{ .kind = .cube, .pos = .{ 1, 2, 3 } });
    try q.push(.{ .kind = .text, .pixels = .{ 10, 20, 16 }, .text = try std.testing.allocator.dupeSentinel(u8, "hello", 0) });

    try std.testing.expectEqual(@as(usize, 2), q.len());
    try std.testing.expectEqual(Kind.cube, q.items.items[0].kind);
    try std.testing.expectEqualStrings("hello", q.items.items[1].text);
    try std.testing.expectEqual(@as(u8, 0), q.items.items[1].text[q.items.items[1].text.len]);

    q.clear();
    try std.testing.expectEqual(@as(usize, 0), q.len());
}

test "clear frees owned point lists and extended text" {
    var q = Queue.init(std.testing.allocator);
    defer q.deinit();
    const pts = try std.testing.allocator.dupe([2]f32, &.{ .{ 0, 0 }, .{ 2, 0 }, .{ 2, 2 } });
    try q.push(.{ .kind = .polygon, .points = pts });
    try q.push(.{ .kind = .text_ex, .text = try std.testing.allocator.dupeSentinel(u8, "hi", 0) });
    try q.push(.{ .kind = .texture });
    q.clear();
    try std.testing.expectEqual(@as(usize, 0), q.len());
}
