const std = @import("std");
const fr = @import("fridge");

pub const Token = [64]u8;

const attempt_window_seconds = 15 * 60;

pub fn randomToken(io: std.Io) !Token {
    var random_bytes: [32]u8 = undefined;
    try io.randomSecure(&random_bytes);

    return std.fmt.bytesToHex(random_bytes, .lower);
}

/// Only digests are stored, so a leaked database contains no usable session or mail link.
pub fn digest(comptime purpose: []const u8, token: []const u8) Token {
    var hasher: std.crypto.hash.sha2.Sha256 = .init(.{});
    hasher.update(purpose ++ ":");
    hasher.update(token);

    return std.fmt.bytesToHex(hasher.finalResult(), .lower);
}

pub fn hashPassword(allocator: std.mem.Allocator, io: std.Io, password: []const u8) ![]const u8 {
    const hash_buffer = try allocator.alloc(u8, 128);

    return std.crypto.pwhash.argon2.strHash(password, .{ .allocator = allocator, .params = .owasp_2id }, hash_buffer, io);
}

pub fn isPasswordCorrect(allocator: std.mem.Allocator, io: std.Io, maybe_password_hash: ?[]const u8, password: []const u8) !bool {
    const password_hash = maybe_password_hash orelse {
        // Same cost as a real check, so response times do not reveal which usernames exist.
        _ = try hashPassword(allocator, io, password);
        return false;
    };

    std.crypto.pwhash.argon2.strVerify(password_hash, password, .{ .allocator = allocator }, io) catch |err| switch (err) {
        error.PasswordVerificationFailed => return false,
        else => return err,
    };

    return true;
}

// shortcut: counts per account, not per IP, so someone can lock a victim's login for 15 minutes; add the IP once a trusted proxy provides it.
pub fn isAttemptAllowed(database: *fr.Session, comptime action: []const u8, account: []const u8, limit: u32) !bool {
    try database.exec("DELETE FROM attempts WHERE attempted_at <= unixepoch() - ?", .{attempt_window_seconds});
    try database.exec("INSERT INTO attempts (subject) VALUES (? || lower(?))", .{ action ++ ":", account });

    const attempt_count = try database.raw(
        "SELECT COUNT(*) FROM attempts WHERE subject = ? || lower(?)",
        .{ action ++ ":", account },
    ).get(u32) orelse unreachable;

    return attempt_count <= limit;
}

pub fn forgetAttempts(database: *fr.Session, comptime action: []const u8, account: []const u8) !void {
    try database.exec("DELETE FROM attempts WHERE subject = ? || lower(?)", .{ action ++ ":", account });
}
