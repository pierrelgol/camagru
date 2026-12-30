const std = @import("std");
const tokamak = @import("tokamak");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const exe = b.addExecutable(.{
        .name = "camagru",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    addDependencies(b, exe);
    b.installArtifact(exe);

    const run_command = b.addRunArtifact(exe);
    b.step("run", "Run the app").dependOn(&run_command.step);

    const unit_tests = b.addTest(.{ .root_module = exe.root_module });
    b.step("test", "Run the unit tests").dependOn(&b.addRunArtifact(unit_tests).step);

    const endpoint_tests = b.addTest(.{
        .name = "endpoints",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/endpoint_tests.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    addDependencies(b, endpoint_tests);

    const options = b.addOptions();
    options.addOptionPath("server_path", exe.getEmittedBin());
    options.addOption([]const u8, "lightpanda_path", b.option([]const u8, "lightpanda", "Lightpanda browser used by test-endpoints") orelse "lightpanda");
    endpoint_tests.root_module.addOptions("options", options);

    const run_endpoint_tests = b.addRunArtifact(endpoint_tests);
    // The server and the browser are outside what the build cache can see.
    run_endpoint_tests.has_side_effects = true;
    b.step("test-endpoints", "Test every route of a real server with the Lightpanda browser").dependOn(&run_endpoint_tests.step);
}

fn addDependencies(b: *std.Build, compile: *std.Build.Step.Compile) void {
    const module = compile.root_module;
    module.link_libc = true;

    tokamak.setup(compile, .{});
    patchHttpz(b, module.import_table.get("tokamak").?.import_table.get("httpz").?);

    const fridge = b.dependency("fridge", .{ .target = module.resolved_target, .optimize = module.optimize, .bundle = true });
    module.addImport("fridge", fridge.module("fridge"));

    // "gdlib" is the pkg-config name of libgd, the library behind PHP's GD extension.
    module.linkSystemLibrary("gdlib", .{ .use_pkg_config = .force });
}

const Patch = struct {
    file: []const u8,
    old: []const u8,
    new: []const u8,
    count: usize,
};

const httpz_patches: []const Patch = &.{
    // Two malformed multipart headers panic, so one anonymous request stops the server.
    .{ .file = "request.zig", .old = "if (pos == fields.len) {", .new = "if (pos + 1 == fields.len) {", .count = 1 },
    .{ .file = "request.zig", .old = "indexOfScalarPos(u8, fields, pos, ';')", .new = "indexOfScalarPos(u8, fields, value_start, ';')", .count = 1 },

    // A worker can still hold a connection's lock when the event loop frees the connection.
    .{
        .file = "worker.zig",
        .old = "            const http_conn = conn.protocol.http;\n            switch (http_conn._state) {\n                .request => self.request_list.remove(conn),",
        .new = "            const http_conn = conn.protocol.http;\n            http_conn._mut.lockUncancelable(io);\n            http_conn._mut.unlock(io);\n            switch (http_conn._state) {\n                .request => self.request_list.remove(conn),",
        .count = 1,
    },
    .{
        .file = "worker.zig",
        .old = "                const http_conn = conn.protocol.http;\n                switch (http_conn.handover) {",
        .new = "                const http_conn = conn.protocol.http;\n                http_conn._mut.lockUncancelable(io);\n                http_conn._mut.unlock(io);\n                switch (http_conn.handover) {",
        .count = 1,
    },

    // Visitors who never read their response would each block a thread forever.
    .{ .file = "worker.zig", .old = "        var blocking = false;\n\n        const socket", .new = "        const socket", .count = 1 },
    .{ .file = "worker.zig", .old = "                    blocking = true;\n", .new = "", .count = 1 },
    .{ .file = "worker.zig", .old = "                error.WouldBlock => {\n                    try self.blockingMode();", .new = "                error.WouldBlock => {\n                    try self.waitUntilWritable();", .count = 2 },
    .{
        .file = "worker.zig",
        .old = "    pub fn blockingMode(self: *HTTPConn) !void {",
        .new = "    fn waitUntilWritable(self: *HTTPConn) !void {\n        var descriptors = [_]std.posix.pollfd{.{ .fd = self.stream.socket.handle, .events = std.posix.POLL.OUT, .revents = 0 }};\n        if (try std.posix.poll(&descriptors, 10_000) == 0) return error.WriteTimeout;\n    }\n\n    pub fn blockingMode(self: *HTTPConn) !void {",
        .count = 1,
    },
};

/// Tokamak pins this httpz version. A patch that no longer applies stops the build instead of being skipped.
fn patchHttpz(b: *std.Build, httpz: *std.Build.Module) void {
    const source_directory = httpz.owner.path("src");
    const patched = b.addWriteFiles();
    const copied_directory = patched.addCopyDirectory(source_directory, "", .{ .exclude_extensions = &.{ "request.zig", "worker.zig" } });

    for ([_][]const u8{ "request.zig", "worker.zig" }) |file| {
        const path = httpz.owner.root.join(b.allocator, b.fmt("src/{s}", .{file})) catch @panic("OOM");
        var source: []const u8 = path.root_dir.handle.readFileAlloc(b.graph.io, path.sub_path, b.allocator, .unlimited) catch |err| {
            std.debug.panic("cannot read httpz {s}: {t}", .{ file, err });
        };

        for (httpz_patches) |patch| {
            if (std.mem.eql(u8, patch.file, file)) {
                if (std.mem.count(u8, source, patch.old) != patch.count) {
                    std.debug.panic("httpz has changed, review this patch of {s}: {s}", .{ file, patch.old });
                }

                source = std.mem.replaceOwned(u8, b.allocator, source, patch.old, patch.new) catch @panic("OOM");
            }
        }

        _ = patched.add(file, source);
    }

    httpz.root_source_file = copied_directory.path(b, "httpz.zig");
}
