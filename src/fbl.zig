// The fbl.<ns> bridge (docs/protocol.md): every cfun is a member of a
// real Janet module `fbl.<ns>`. Editor-facing stubs ship in
// scripts/lib/fbl/<ns>.janet; the engine imports each namespace at boot
// and the *_api modules fill the members with the real cfuns.
const std = @import("std");
const j = @import("janet_h.zig");

pub const namespaces = [_][]const u8{
    "scene",   "ent",    "input", "phys",   "nav",  "audio",
    "storage", "render", "draw",  "camera", "game", "level",
    "keys",    "assets",
};

pub const Error = error{ EvalFailed, OutOfMemory };

// Host libc allocator seam: std.heap.c_allocator is not linkable on the
// wasm32-freestanding build (see em_alloc.zig for the wasm side).
const builtin = @import("builtin");
const em_alloc = @import("em_alloc.zig");
pub const allocator = if (builtin.target.cpu.arch == .wasm32)
    em_alloc.allocator
else
    std.heap.c_allocator;

pub fn resolve(env: [*c]j.JanetTable, name: [*:0]const u8) j.Janet {
    var value = j.janet_wrap_nil();
    _ = j.janet_resolve(env, j.janet_csymbol(name), &value);
    return value;
}

pub fn addModulePath(env: [*c]j.JanetTable, root: []const u8) Error!void {
    const value = resolve(env, "module/paths");
    if (j.janet_checktype(value, j.JANET_ARRAY) == 0) return error.EvalFailed;
    const paths = j.janet_unwrap_array(value);
    const suffix = if (std.mem.endsWith(u8, root, "/")) ":all:.janet" else "/:all:.janet";
    const template = try std.mem.concat(allocator, u8, &.{ root, suffix });
    defer allocator.free(template);
    const template_len = std.math.cast(i32, template.len) orelse return error.OutOfMemory;
    const entry = [_]j.Janet{
        j.janet_stringv(template.ptr, template_len),
        j.janet_ckeywordv("source"),
        j.janet_wrap_nil(),
    };
    const count: usize = @intCast(paths.*.count);
    j.janet_array_push(paths, j.janet_wrap_nil());
    @memmove(paths.*.data[1 .. count + 1], paths.*.data[0..count]);
    paths.*.data[0] = j.janet_wrap_tuple(j.janet_tuple_n(&entry, entry.len));
}

pub fn importAll(env: [*c]j.JanetTable, lib: []const u8) Error!void {
    // Prepend so the engine's stubs win over any system-wide janet
    // libpath. :all: keeps the fbl/<ns> directory prefix; nil checker =
    // always try, file existence is checked by module/find itself.
    try addModulePath(env, lib);
    inline for (namespaces) |ns| try merge(env, ns);
}

// import binds the stub's members into the env under the aliased prefix
// (merge-module copies each binding, chaining the module's binding as
// prototype). Scripts resolve fbl.<ns>/fn through these merged prefix
// bindings, so an api module must merge() AFTER janet-def'ing the real
// cfuns — the prefix bindings then see them through the proto chain.
pub fn merge(env: [*c]j.JanetTable, comptime ns: []const u8) Error!void {
    _ = try doStringZ(env, "(import fbl/" ++ ns ++ " :as fbl." ++ ns ++ ")");
}

// The module table for fbl.<ns>: require returns the module's own env
// table (cached by janet). cfuns bind into it: janet_def(mod, "configure!",
// ...) reaches scripts as fbl.input/configure! once merged above.
pub fn module(env: [*c]j.JanetTable, comptime ns: []const u8) Error![*c]j.JanetTable {
    const v = try doStringZ(env, "(require \"fbl/" ++ ns ++ "\")");
    if (j.janet_checktype(v, j.JANET_TABLE) == 0) {
        logError("fbl/" ++ ns, v);
        return error.EvalFailed;
    }
    return j.janet_unwrap_table(v);
}

// {:map ...} literals are structs; table arguments work too.
pub fn asStruct(v: j.Janet) ?j.JanetStruct {
    if (j.janet_checktype(v, j.JANET_TABLE) != 0)
        return j.janet_table_to_struct(j.janet_unwrap_table(v));
    if (j.janet_checktype(v, j.JANET_STRUCT) != 0)
        return j.janet_unwrap_struct(v);
    return null;
}

pub fn isMap(v: j.Janet) bool {
    return j.janet_checktype(v, j.JANET_TABLE) != 0 or j.janet_checktype(v, j.JANET_STRUCT) != 0;
}

pub fn finiteFloat(v: j.Janet) ?f32 {
    if (j.janet_checktype(v, j.JANET_NUMBER) == 0) return null;
    const value: f32 = @floatCast(j.janet_unwrap_number(v));
    return if (std.math.isFinite(value)) value else null;
}

// Keyword/symbol bytes without a leading ':' (Janet carries none
// internally), or janet string bytes.
pub fn valueName(v: j.Janet) ?[]const u8 {
    var ptr: [*c]const u8 = null;
    if (j.janet_checktype(v, j.JANET_KEYWORD) != 0) {
        ptr = j.janet_unwrap_keyword(v);
    } else if (j.janet_checktype(v, j.JANET_SYMBOL) != 0) {
        ptr = j.janet_unwrap_symbol(v);
    } else if (j.janet_checktype(v, j.JANET_STRING) != 0) {
        ptr = j.janet_unwrap_string(v);
    } else {
        return null;
    }
    const head = j.janet_string_head(ptr);
    return ptr[0..@intCast(head.*.length)];
}

// Formats and panics (the standard cfun rejection path); falls back to
// a static message instead of failing the format.
pub fn panicFmt(buf: []u8, comptime fmt: []const u8, args: anytype) noreturn {
    const msg = std.mem.printSentinel(buf, fmt, args, 0) catch
        "out of memory formatting error message";
    j.janet_panic(msg.ptr);
}

// Reads a whole file through libc stdio: fopen/fread exist natively
// (glibc) and on the wasm build (emscripten's virtual FS maps them).
// Same host seam as getenv/fputs above; std.fs is not linkable on
// wasm32-freestanding.
extern fn fopen(path: [*:0]const u8, mode: [*:0]const u8) ?*anyopaque;
extern fn fread(ptr: [*]u8, size: usize, n: usize, stream: *anyopaque) usize;
extern fn fseek(stream: *anyopaque, offset: c_long, whence: c_int) c_int;
extern fn ftell(stream: *anyopaque) c_long;
extern fn fclose(stream: *anyopaque) c_int;
const seek_end = 2;
const seek_start = 0;

pub const ReadFileError = error{ FileOpenFailed, OutOfMemory };

pub fn readFile(alloc: std.mem.Allocator, path: []const u8) ReadFileError![]u8 {
    var pbuf: [1024]u8 = undefined;
    const z = std.mem.printSentinel(&pbuf, "{s}", .{path}, 0) catch return error.OutOfMemory;
    const f = fopen(z.ptr, "rb") orelse return error.FileOpenFailed;
    defer _ = fclose(f);
    if (fseek(f, 0, seek_end) != 0) return error.FileOpenFailed;
    const size = std.math.cast(usize, ftell(f)) orelse return error.FileOpenFailed;
    if (fseek(f, 0, seek_start) != 0) return error.FileOpenFailed;
    const buf = try alloc.alloc(u8, size);
    errdefer alloc.free(buf);
    if (fread(buf.ptr, 1, size, f) != size) return error.FileOpenFailed;
    return buf;
}

pub fn doStringZ(env: [*c]j.JanetTable, src: [:0]const u8) Error!j.Janet {
    var out: j.Janet = undefined;
    if (j.janet_dostring(env, src.ptr, "fbl boot", &out) != 0) {
        logError(src, out);
        return error.EvalFailed;
    }
    return out;
}

// Writes to the host stderr; std.debug.print is not linkable on the
// wasm32-freestanding build, libc's stderr is (emcc/libc native).
extern var stderr: ?*anyopaque;
extern var __stderrp: ?*anyopaque;
extern var stdout: ?*anyopaque;
const stderr_stream = if (builtin.os.tag == .macos) &__stderrp else &stderr;
extern fn fputs(s: [*:0]const u8, stream: ?*anyopaque) c_int;

pub fn logError(what: []const u8, out: j.Janet) void {
    const s = j.janet_to_string(out);
    const head = j.janet_string_head(s);
    var buf: [2048]u8 = undefined;
    const line = std.mem.printSentinel(&buf, "fabula: {s}: {s}\n", .{ what, s[0..@intCast(head.*.length)] }, 0) catch
        return;
    _ = fputs(line.ptr, stderr_stream.*);
}

// Writes a pre-formatted, NUL-terminated line to the host stderr (plain
// messages; logError is for Janet error values).
//
// Web console levels: emscripten maps stdout to info and stderr to an
// error entry in the browser console, so status lines (reload applied,
// bridge state...) take stdout there — they must not read as failures.
// Native keeps stderr, the engine's diagnostic channel.
pub fn logLine(line: [:0]const u8) void {
    if (@import("builtin").cpu.arch.isWasm()) {
        _ = fputs(line.ptr, stdout);
        return;
    }
    _ = fputs(line.ptr, stderr_stream.*);
}
