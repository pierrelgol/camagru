const std = @import("std");
const fr = @import("fridge");

const Self = @This();

pub const sql_table_name = "users";

const unconfirmed_lifetime_seconds = 24 * 60 * 60;

id: u32,
username: []const u8,
email: []const u8,
password_hash: []const u8,
is_confirmed: bool,
notify_comments: bool,

pub fn findByUsername(database: *fr.Session, username: []const u8) !?Self {
    return database.query(Self).findBy("username", username);
}

pub fn findByPhoto(database: *fr.Session, photo_id: u32) !?Self {
    return database.query(Self).whereRaw("id = (SELECT user_id FROM photos WHERE id = ?)", .{photo_id}).findOne();
}

pub fn findBySession(database: *fr.Session, token_hash: []const u8) !?Self {
    return database.query(Self).whereRaw(
        "id = (SELECT user_id FROM sessions WHERE token_hash = ? AND expires_at > unixepoch())",
        .{token_hash},
    ).findOne();
}

/// Returns null when the username or the email already belongs to someone.
pub fn create(database: *fr.Session, username: []const u8, email: []const u8, password_hash: []const u8) !?u32 {
    // An address nobody confirmed must not stay reserved forever.
    try database.exec(
        "DELETE FROM users WHERE is_confirmed = 0 AND created_at < unixepoch() - ?",
        .{unconfirmed_lifetime_seconds},
    );

    return database.raw(
        "INSERT INTO users (username, email, password_hash) VALUES (?, ?, ?) ON CONFLICT DO NOTHING RETURNING id",
        .{ username, email, password_hash },
    ).get(u32);
}

pub fn isTakenByAnother(database: *fr.Session, id: u32, username: []const u8, email: []const u8) !bool {
    return database.query(Self).whereRaw("id != ? AND (username = ? OR email = ?)", .{ id, username, email }).exists();
}

pub fn setNotifyComments(database: *fr.Session, id: u32, notify_comments: bool) !void {
    try database.update(Self, id, .{ .notify_comments = notify_comments });
}

/// Returns false when someone else took the same username first.
pub fn rename(database: *fr.Session, id: u32, username: []const u8) !bool {
    try database.exec("UPDATE OR IGNORE users SET username = ? WHERE id = ?", .{ username, id });

    return try database.conn.rowsAffected() == 1;
}

/// Returns false when someone else confirmed the same address first.
pub fn confirmEmail(database: *fr.Session, id: u32, email: []const u8) !bool {
    try database.exec("UPDATE OR IGNORE users SET email = ?, is_confirmed = 1 WHERE id = ?", .{ email, id });

    return try database.conn.rowsAffected() == 1;
}

pub fn createSession(database: *fr.Session, id: u32, token_hash: []const u8, lifetime_seconds: u32) !void {
    try database.exec("DELETE FROM sessions WHERE expires_at <= unixepoch()", .{});
    try database.exec(
        "INSERT INTO sessions (token_hash, user_id, expires_at) VALUES (?, ?, unixepoch() + ?)",
        .{ token_hash, id, lifetime_seconds },
    );
}

pub fn deleteSession(database: *fr.Session, token_hash: []const u8) !void {
    try database.exec("DELETE FROM sessions WHERE token_hash = ?", .{token_hash});
}

pub fn deleteAllSessions(database: *fr.Session, id: u32) !void {
    try database.exec("DELETE FROM sessions WHERE user_id = ?", .{id});
}
