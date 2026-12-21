const std = @import("std");

// Preload manifest and lazy loading request queue behind fbl.assets/
// (docs/protocol.md assets/). Pure module: the engine steps one job per
// frame, and the loader hook resolves jobs against the asset states
// (which in turn call their host hooks). Jobs own their paths so a
// manifest can drop its Janet tables after queueing.

pub const Kind = enum { gltf, image, texture, font, shader, sound, music };
pub const Status = enum { pending, ready, failed };

pub const Descriptor = struct {
    kind: Kind,
    path: []const u8 = "",
    aux_path: []const u8 = "",
    path_es2: []const u8 = "",
    aux_es2: []const u8 = "",
    size: f32 = 16,
};

pub const Job = struct {
    key: []u8,
    kind: Kind,
    path: [:0]u8,
    aux_path: [:0]u8,
    path_es2: [:0]u8,
    aux_es2: [:0]u8,
    size: f32 = 16,
    status: Status = .pending,
    handle: u32 = 0,
};

pub const LoadError = error{ LoadFailed, OutOfMemory };

pub const Loader = struct {
    ctx: *anyopaque,
    load: *const fn (ctx: *anyopaque, job: *const Job) LoadError!u32,
    unload: *const fn (ctx: *anyopaque, kind: Kind, handle: u32) void,
};

pub const Progress = struct {
    total: usize,
    pending: usize,
    ready: usize,
    failed: usize,
};

pub const AddError = error{ DuplicateKey, OutOfMemory };

pub const State = struct {
    allocator: std.mem.Allocator,
    jobs: std.ArrayListUnmanaged(Job) = .empty,
    cursor: usize = 0,
    loader: ?Loader = null,

    pub fn init(allocator: std.mem.Allocator) State {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *State) void {
        self.clear();
        self.jobs.deinit(self.allocator);
        self.* = undefined;
    }

    pub fn setLoader(self: *State, loader: Loader) void {
        self.loader = loader;
    }

    fn freeJob(self: *State, job: *Job) void {
        self.allocator.free(job.key);
        self.allocator.free(job.path[0..job.path.len :0]);
        self.allocator.free(job.aux_path[0..job.aux_path.len :0]);
        self.allocator.free(job.path_es2[0..job.path_es2.len :0]);
        self.allocator.free(job.aux_es2[0..job.aux_es2.len :0]);
    }

    pub fn hasKey(self: *const State, key: []const u8) bool {
        for (self.jobs.items) |job| {
            if (std.mem.eql(u8, job.key, key)) return true;
        }
        return false;
    }

    pub fn jobOf(self: *State, key: []const u8) ?*Job {
        for (self.jobs.items) |*job| {
            if (std.mem.eql(u8, job.key, key)) return job;
        }
        return null;
    }

    pub fn constJobOf(self: *const State, key: []const u8) ?*const Job {
        for (self.jobs.items) |*job| {
            if (std.mem.eql(u8, job.key, key)) return job;
        }
        return null;
    }

    pub fn add(self: *State, key: []const u8, desc: Descriptor) AddError!void {
        if (self.hasKey(key)) return error.DuplicateKey;
        const key_copy = try self.allocator.dupe(u8, key);
        errdefer self.allocator.free(key_copy);
        const path = try self.allocator.dupeSentinel(u8, desc.path, 0);
        errdefer self.allocator.free(path);
        const aux = try self.allocator.dupeSentinel(u8, desc.aux_path, 0);
        errdefer self.allocator.free(aux);
        const path_es2 = try self.allocator.dupeSentinel(u8, desc.path_es2, 0);
        errdefer self.allocator.free(path_es2);
        const aux_es2 = try self.allocator.dupeSentinel(u8, desc.aux_es2, 0);
        errdefer self.allocator.free(aux_es2);
        try self.jobs.append(self.allocator, .{
            .key = key_copy,
            .kind = desc.kind,
            .path = path,
            .aux_path = aux,
            .path_es2 = path_es2,
            .aux_es2 = aux_es2,
            .size = desc.size,
        });
    }

    /// Loads one pending job. Returns true when a job was attempted.
    pub fn step(self: *State) bool {
        const loader = self.loader orelse return false;
        const n = self.jobs.items.len;
        if (n == 0) return false;
        var offset: usize = 0;
        while (offset < n) : (offset += 1) {
            const index = (self.cursor + offset) % n;
            const job = &self.jobs.items[index];
            if (job.status != .pending) continue;
            self.cursor = (index + 1) % n;
            if (loader.load(loader.ctx, job)) |handle| {
                job.status = .ready;
                job.handle = handle;
            } else |_| {
                job.status = .failed;
                job.handle = 0;
            }
            return true;
        }
        return false;
    }

    pub fn release(self: *State, key: []const u8) bool {
        for (self.jobs.items, 0..) |*job, index| {
            if (!std.mem.eql(u8, job.key, key)) continue;
            if (job.status == .ready) {
                if (self.loader) |loader| loader.unload(loader.ctx, job.kind, job.handle);
            }
            const removed = self.jobs.orderedRemove(index);
            var copy = removed;
            self.freeJob(&copy);
            self.cursor = if (self.jobs.items.len == 0) 0 else self.cursor % self.jobs.items.len;
            return true;
        }
        return false;
    }

    pub fn clear(self: *State) void {
        for (self.jobs.items) |*job| {
            if (job.status == .ready) {
                if (self.loader) |loader| loader.unload(loader.ctx, job.kind, job.handle);
            }
            self.freeJob(job);
        }
        self.jobs.clearRetainingCapacity();
        self.cursor = 0;
    }

    pub fn progress(self: *const State) Progress {
        var out = Progress{ .total = self.jobs.items.len, .pending = 0, .ready = 0, .failed = 0 };
        for (self.jobs.items) |job| switch (job.status) {
            .pending => out.pending += 1,
            .ready => out.ready += 1,
            .failed => out.failed += 1,
        };
        return out;
    }
};

test "preload jobs load one per step, dedup keys, and unload on release" {
    const H = struct {
        var load_calls: usize = 0;
        var unload_calls: usize = 0;
        var unloaded_handle: u32 = 0;
        fn load(_: *anyopaque, job: *const Job) LoadError!u32 {
            load_calls += 1;
            if (job.kind == .font and job.size > 100) return error.LoadFailed;
            return @intCast(load_calls);
        }
        fn unload(_: *anyopaque, _: Kind, handle: u32) void {
            unload_calls += 1;
            unloaded_handle = handle;
        }
    };
    var st = State.init(std.testing.allocator);
    defer st.deinit();
    st.setLoader(.{ .ctx = @ptrCast(&st), .load = H.load, .unload = H.unload });

    try st.add("a", .{ .kind = .gltf, .path = "a.glb" });
    try st.add("b", .{ .kind = .texture, .path = "b.png" });
    try st.add("c", .{ .kind = .font, .path = "c.ttf", .size = 200 });
    try std.testing.expectError(error.DuplicateKey, st.add("a", .{ .kind = .image, .path = "x.png" }));
    try std.testing.expectEqual(@as(usize, 0), st.progress().ready);

    try std.testing.expect(st.step());
    try std.testing.expectEqual(Status.ready, st.jobOf("a").?.status);
    try std.testing.expect(st.step());
    try std.testing.expectEqual(Status.ready, st.jobOf("b").?.status);
    try std.testing.expect(st.step());
    try std.testing.expectEqual(Status.failed, st.jobOf("c").?.status);
    try std.testing.expect(!st.step());
    const p = st.progress();
    try std.testing.expectEqual(@as(usize, 3), p.total);
    try std.testing.expectEqual(@as(usize, 2), p.ready);
    try std.testing.expectEqual(@as(usize, 1), p.failed);

    try std.testing.expect(st.release("a"));
    try std.testing.expectEqual(@as(usize, 1), H.unload_calls);
    try std.testing.expectEqual(@as(u32, 1), H.unloaded_handle);
    try std.testing.expect(!st.hasKey("a"));
    // Failed jobs release without calling the unload hook.
    try std.testing.expect(st.release("c"));
    try std.testing.expectEqual(@as(usize, 1), H.unload_calls);
    st.clear();
    try std.testing.expectEqual(@as(usize, 2), H.unload_calls);
    try std.testing.expectEqual(@as(usize, 0), st.progress().total);
}
