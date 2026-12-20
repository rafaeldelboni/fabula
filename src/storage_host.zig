const eng = @import("engine");
const storage = eng.storage;

// Browser storage adapter for fbl.storage on wasm: the JS library in
// scripts/web/js/storage.js maps keys onto localStorage with a per-game
// prefix and base64 byte values. Native builds leave the engine's file
// backend in place.

extern fn fabula_web_storage_init(ptr: [*]const u8, len: usize) void;
extern fn fabula_web_storage_size(key: [*]const u8, len: usize) c_int;
extern fn fabula_web_storage_read(key: [*]const u8, key_len: usize, out: [*]u8, out_len: usize) c_int;
extern fn fabula_web_storage_write(key: [*]const u8, key_len: usize, data: [*]const u8, data_len: usize) c_int;
extern fn fabula_web_storage_delete(key: [*]const u8, key_len: usize) c_int;

pub fn installWeb(engine: *eng.Engine, prefix: []const u8) void {
    fabula_web_storage_init(prefix.ptr, prefix.len);
    engine.storage.setHooks(.{
        .ctx = engine.storage,
        .size = size,
        .read = read,
        .write = write,
        .remove = remove,
    });
}

fn size(_: *anyopaque, key: []const u8) i64 {
    return fabula_web_storage_size(key.ptr, key.len);
}

fn read(_: *anyopaque, key: []const u8, out: []u8) i64 {
    return fabula_web_storage_read(key.ptr, key.len, out.ptr, out.len);
}

fn write(_: *anyopaque, key: []const u8, data: []const u8) bool {
    return fabula_web_storage_write(key.ptr, key.len, data.ptr, data.len) != 0;
}

fn remove(_: *anyopaque, key: []const u8) bool {
    return fabula_web_storage_delete(key.ptr, key.len) != 0;
}
