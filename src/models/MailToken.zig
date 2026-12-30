const std = @import("std");
const fr = @import("fridge");

const security = @import("../security.zig");

const Self = @This();

const lifetime_seconds = 60 * 60;

pub const Kind = enum { confirm_email, reset_password };

user_id: u32,
email: []const u8,

pub fn create(database: *fr.Session, io: std.Io, kind: Kind, user_id: u32, email: []const u8) !security.Token {
    const token = try security.randomToken(io);

    // Only the latest link of each kind works.
    try database.exec(
        "DELETE FROM mail_tokens WHERE expires_at <= unixepoch() OR (user_id = ? AND kind = ?)",
        .{ user_id, @tagName(kind) },
    );
    try database.exec(
        "INSERT INTO mail_tokens (token_hash, user_id, kind, email, expires_at) VALUES (?, ?, ?, ?, unixepoch() + ?)",
        .{ &security.digest("mail", &token), user_id, @tagName(kind), email, lifetime_seconds },
    );

    return token;
}

/// Links mailed before a password change may have been requested by whoever knew the old password.
pub fn deleteAll(database: *fr.Session, user_id: u32) !void {
    try database.exec("DELETE FROM mail_tokens WHERE user_id = ?", .{user_id});
}

/// Returns null for an unknown, expired or already used token.
pub fn consume(database: *fr.Session, kind: Kind, token: []const u8) !?Self {
    return database.raw(
        "DELETE FROM mail_tokens WHERE token_hash = ? AND kind = ? AND expires_at > unixepoch() RETURNING user_id, email",
        .{ &security.digest("mail", token), @tagName(kind) },
    ).fetchOne(Self);
}
