const std = @import("std");

const Self = @This();

site_url: []const u8,
listen_host: []const u8,
listen_port: u16,
database_path: [:0]const u8,
smtp_host: []const u8,
smtp_port: u16,
mail_from: []const u8,
has_demo_members: bool,

pub fn fromEnvironment(arena: std.mem.Allocator, environment: *const std.process.Environ.Map) !Self {
    const site_url = environment.get("APP_URL") orelse "http://localhost:8080";

    return .{
        .site_url = std.mem.trimEnd(u8, site_url, "/"),
        .listen_host = environment.get("LISTEN_HOST") orelse "127.0.0.1",
        .listen_port = try std.fmt.parseInt(u16, environment.get("LISTEN_PORT") orelse "8080", 10),
        .database_path = try arena.dupeSentinel(u8, environment.get("DATABASE_PATH") orelse "camagru.db", 0),
        .smtp_host = environment.get("SMTP_HOST") orelse "127.0.0.1",
        .smtp_port = try std.fmt.parseInt(u16, environment.get("SMTP_PORT") orelse "1025", 10),
        .mail_from = environment.get("MAIL_FROM") orelse "camagru@localhost.localdomain",
        .has_demo_members = !std.mem.eql(u8, environment.get("DEMO_MEMBERS") orelse "on", "off"),
    };
}

pub fn isHttps(self: *const Self) bool {
    return std.mem.startsWith(u8, self.site_url, "https://");
}
