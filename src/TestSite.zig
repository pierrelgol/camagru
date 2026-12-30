const std = @import("std");
const fr = @import("fridge");
const options = @import("options");

const User = @import("models/User.zig");
const security = @import("security.zig");

const Self = @This();

const browser_prelude = @embedFile("endpoint_tests.js");

pub const password = "Launch42cat";

threaded: std.Io.Threaded,
arena_state: std.heap.ArenaAllocator,
temporary_directory: std.testing.TmpDir,
server: std.process.Child,
server_log_path: []const u8,
port: u16,
mail_server: std.Io.net.Server,
mails: std.ArrayList([]const u8),
mails_mutex: std.Io.Mutex,
password_hash: []const u8,
database: fr.Session,

/// Starts the real server on an empty database, with this process as its mail server.
pub fn start(self: *Self) !void {
    self.threaded = .init(std.heap.page_allocator, .{ .environ = std.testing.environ });
    self.arena_state = .init(std.heap.page_allocator);
    self.mails = .empty;
    self.mails_mutex = .init;

    const io = self.threaded.io();
    const arena = self.arena_state.allocator();

    self.temporary_directory = std.testing.tmpDir(.{});
    const directory_path = try self.temporary_directory.dir.realPathFileAlloc(io, ".", arena);
    const database_path = try std.fs.path.joinZ(arena, &.{ directory_path, "camagru.db" });
    self.server_log_path = try std.fs.path.join(arena, &.{ directory_path, "server.log" });

    const any_port: std.Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    self.mail_server = try any_port.listen(io, .{});
    const mail_thread = try std.Thread.spawn(.{}, receiveMails, .{self});
    mail_thread.detach();

    self.port = try findFreePort(io);

    var environment: std.process.Environ.Map = .init(arena);
    try environment.put("LISTEN_PORT", try std.fmt.allocPrint(arena, "{d}", .{self.port}));
    try environment.put("SMTP_PORT", try std.fmt.allocPrint(arena, "{d}", .{self.mail_server.socket.address.ip4.port}));
    try environment.put("APP_URL", try std.fmt.allocPrint(arena, "http://localhost:{d}", .{self.port}));
    try environment.put("DEMO_MEMBERS", "off");
    try environment.put("DATABASE_PATH", database_path);

    const server_log = try std.Io.Dir.cwd().createFile(io, self.server_log_path, .{});
    defer server_log.close(io);

    self.server = try std.process.spawn(io, .{
        .argv = &.{options.server_path},
        .environ_map = &environment,
        .stdin = .ignore,
        .stdout = .{ .file = server_log },
        .stderr = .{ .file = server_log },
    });
    try self.waitUntilReady();

    self.database = try .open(fr.SQLite3, io, std.heap.page_allocator, .{ .filename = database_path });
    self.password_hash = try security.hashPassword(arena, io, password);
}

fn findFreePort(io: std.Io) !u16 {
    const any_port: std.Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var listener = try any_port.listen(io, .{});
    defer listener.socket.close(io);

    return listener.socket.address.ip4.port;
}

fn waitUntilReady(self: *Self) !void {
    for (0..100) |_| {
        if (self.isServerReachable()) {
            return;
        }

        try std.Io.sleep(self.threaded.io(), .fromMilliseconds(100), .awake);
    }

    return error.ServerDidNotStart;
}

pub fn isServerReachable(self: *Self) bool {
    const io = self.threaded.io();
    const address: std.Io.net.IpAddress = .{ .ip4 = .loopback(self.port) };
    const stream = address.connect(io, .{ .mode = .stream }) catch return false;
    stream.close(io);

    return true;
}

pub fn stop(self: *Self) void {
    self.server.kill(self.threaded.io());
    self.database.deinit();
    self.temporary_directory.cleanup();
}

pub fn readServerLog(self: *Self) ![]const u8 {
    return std.Io.Dir.cwd().readFileAlloc(self.threaded.io(), self.server_log_path, self.arena_state.allocator(), .unlimited);
}

pub fn createUser(self: *Self, username: []const u8) !u32 {
    const email = try self.emailOf(username);
    const user_id = try User.create(&self.database, username, email, self.password_hash) orelse return error.UsernameTaken;
    try std.testing.expect(try User.confirmEmail(&self.database, user_id, email));

    return user_id;
}

pub fn emailOf(self: *Self, username: []const u8) ![]const u8 {
    return std.fmt.allocPrint(self.arena_state.allocator(), "{s}@example.org", .{username});
}

/// Logs in, then runs a Lightpanda script.
pub fn browseAs(self: *Self, username: []const u8, script: []const u8) !void {
    const arena = self.arena_state.allocator();

    try self.browse(try std.fmt.allocPrint(arena, "await logIn('{s}', '{s}');\n{s}", .{ username, password, script }));
}

/// Runs a Lightpanda script in a browser without any session.
pub fn browse(self: *Self, script: []const u8) !void {
    const io = self.threaded.io();
    const arena = self.arena_state.allocator();
    const script_path = try std.fmt.allocPrint(arena, "{s}.script.js", .{self.server_log_path});
    const full_script = try std.fmt.allocPrint(
        arena,
        "const SITE = 'http://localhost:{d}';\n{s}\n{s}",
        .{ self.port, browser_prelude, script },
    );
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = script_path, .data = full_script });

    const result = try std.process.run(arena, io, .{
        .argv = &.{ options.lightpanda_path, "run", script_path },
        .timeout = .{ .duration = .{ .raw = .fromSeconds(60), .clock = .awake } },
    });

    if (!result.term.success()) {
        std.debug.print("{s}{s}\nserver log: {s}\n", .{ result.stdout, result.stderr, try self.readServerLog() });
        return error.BrowserCheckFailed;
    }
}

pub fn countMails(self: *Self, recipient: []const u8) !usize {
    const io = self.threaded.io();
    try self.mails_mutex.lock(io);
    defer self.mails_mutex.unlock(io);

    var mail_count: usize = 0;

    for (self.mails.items) |mail| {
        mail_count += @intFromBool(std.mem.indexOf(u8, mail, recipient) != null);
    }

    return mail_count;
}

/// Returns the path of the link in the latest mail, such as "/confirm?token=...".
pub fn latestMailedPath(self: *Self, recipient: []const u8) ![]const u8 {
    const io = self.threaded.io();
    try self.mails_mutex.lock(io);
    defer self.mails_mutex.unlock(io);

    const site_url = try std.fmt.allocPrint(self.arena_state.allocator(), "http://localhost:{d}", .{self.port});
    var index = self.mails.items.len;

    while (index > 0) {
        index -= 1;
        const mail = self.mails.items[index];

        if (std.mem.indexOf(u8, mail, recipient) != null) {
            const url_start = std.mem.indexOf(u8, mail, site_url) orelse return error.NoLinkInMail;
            const path_start = url_start + site_url.len;
            const path_end = std.mem.indexOfScalarPos(u8, mail, path_start, '\r') orelse return error.NoLinkInMail;

            return mail[path_start..path_end];
        }
    }

    return error.NoMail;
}

fn receiveMails(self: *Self) void {
    const io = self.threaded.io();

    while (true) {
        const stream = self.mail_server.accept(io) catch return;
        defer stream.close(io);

        self.receiveMail(stream) catch |err| {
            std.debug.print("test mail server: {t}\n", .{err});
        };
    }
}

fn receiveMail(self: *Self, stream: std.Io.net.Stream) !void {
    const io = self.threaded.io();
    const arena = std.heap.page_allocator;
    var read_buffer: [4096]u8 = undefined;
    var stream_reader = stream.reader(io, &read_buffer);
    var stream_writer = stream.writer(io, &.{});
    const reader = &stream_reader.interface;
    const writer = &stream_writer.interface;

    var mail: std.ArrayList(u8) = .empty;
    var is_in_message = false;

    try writer.writeAll("220 test\r\n");

    while (true) {
        const line = try reader.takeDelimiterInclusive('\n');

        if (is_in_message) {
            if (std.mem.eql(u8, line, ".\r\n")) {
                is_in_message = false;
                try self.storeMail(mail.items);
                try writer.writeAll("250 stored\r\n");
            } else {
                try mail.appendSlice(arena, line);
            }
        } else if (std.mem.startsWith(u8, line, "DATA")) {
            is_in_message = true;
            try writer.writeAll("354 go on\r\n");
        } else if (std.mem.startsWith(u8, line, "QUIT")) {
            return;
        } else {
            try writer.writeAll("250-multiline\r\n250 ok\r\n");
        }
    }
}

fn storeMail(self: *Self, mail: []const u8) !void {
    const io = self.threaded.io();
    try self.mails_mutex.lock(io);
    defer self.mails_mutex.unlock(io);

    try self.mails.append(std.heap.page_allocator, mail);
}
