// Sugar for game cfuns: comptime-marshals a plain Zig fn into Janet's
// C ABI. Supported parameter types: []const u8 (any value as bytes,
// via janet_to_string), f64, i32, bool (strict), and j.Janet (raw
// passthrough for tables/tuples). Supported return types: void (nil),
// bool, i32, f64, and j.Janet. Arity is fixed to the parameter count.
// Hand-written cfuns stay possible; this covers the common shape.
const std = @import("std");
pub const j = @import("janet_h.zig");

extern var stdout: ?*anyopaque;
extern fn fputs(s: [*:0]const u8, stream: ?*anyopaque) c_int;
extern fn fflush(stream: ?*anyopaque) c_int;

// Host stdout with janet-side newline formatting (console.log on web).
// Oversized lines drop with a marker instead of failing the game.
pub fn printZ(comptime fmt: []const u8, args: anytype) void {
    var buf: [2048]u8 = undefined;
    const line = std.fmt.bufPrintZ(&buf, fmt, args) catch {
        _ = fputs("jz.printZ: line too long\n", stdout);
        return;
    };
    _ = fputs(line.ptr, stdout);
    // Debug-channel prints flush per line: redirected runs then show
    // them live instead of at exit.
    _ = fflush(stdout);
}

fn extractArg(comptime T: type, v: j.Janet, comptime name: []const u8, comptime idx: usize) T {
    if (T == j.Janet) return v;
    if (T == []const u8) {
        const s = j.janet_to_string(v);
        const head = j.janet_string_head(s);
        return s[0..@intCast(head.*.length)];
    }
    if (T == f64) {
        if (j.janet_checktype(v, j.JANET_NUMBER) == 0)
            j.janet_panicf("%s: argument %d must be a number", name.ptr, @as(c_uint, @intCast(idx + 1)));
        return j.janet_unwrap_number(v);
    }
    if (T == i32) {
        if (j.janet_checktype(v, j.JANET_NUMBER) == 0)
            j.janet_panicf("%s: argument %d must be a number", name.ptr, @as(c_uint, @intCast(idx + 1)));
        const n = j.janet_unwrap_number(v);
        if (!(n >= @as(f64, @floatFromInt(std.math.minInt(i32))) and n <= @as(f64, @floatFromInt(std.math.maxInt(i32)))))
            j.janet_panicf("%s: argument %d is out of integer range", name.ptr, @as(c_uint, @intCast(idx + 1)));
        return @intFromFloat(n);
    }
    if (T == bool) {
        if (j.janet_checktype(v, j.JANET_BOOLEAN) == 0)
            j.janet_panicf("%s: argument %d must be a boolean", name.ptr, @as(c_uint, @intCast(idx + 1)));
        return j.janet_unwrap_boolean(v) != 0;
    }
    @compileError("jz.cfun: unsupported parameter type " ++ @typeName(T));
}

fn wrapRet(comptime T: type, v: T) j.Janet {
    if (T == void) return j.janet_wrap_nil();
    if (T == j.Janet) return v;
    if (T == bool) return j.janet_wrap_boolean(@intFromBool(v));
    if (T == i32) return j.janet_wrap_integer(v);
    if (T == f64) return j.janet_wrap_number(v);
    @compileError("jz.cfun: unsupported return type " ++ @typeName(T));
}

pub fn cfun(comptime name: []const u8, comptime func: anytype) j.JanetCFunction {
    const F = @TypeOf(func);
    const info = switch (@typeInfo(F)) {
        .@"fn" => |f| f,
        .pointer => |p| @typeInfo(p.child).@"fn",
        else => @compileError("jz.cfun expects a function"),
    };
    const impl = struct {
        fn call(argc: i32, argv: [*c]j.Janet) callconv(.c) j.Janet {
            j.janet_fixarity(argc, @intCast(info.params.len));
            const ParamTypes = comptime std.meta.Tuple(&mapTypes());
            var a: ParamTypes = undefined;
            inline for (0..info.params.len) |i| {
                a[i] = extractArg(info.params[i].type.?, argv[i], name, i);
            }
            return wrapRet(info.return_type.?, @call(.auto, func, a));
        }
        fn mapTypes() [info.params.len]type {
            comptime var types: [info.params.len]type = undefined;
            inline for (0..info.params.len) |i| {
                types[i] = info.params[i].type.?;
            }
            return types;
        }
    };
    return &impl.call;
}
