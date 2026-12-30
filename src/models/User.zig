const std = @import("std");
const fr = @import("fridge");

const Self = @This();

const columns = "users.id, username, email, password_hash, is_confirmed, notify_comments";
const unconfirmed_lifetime_seconds = 24 * 60 * 60;

id: u32,
username: []const u8,
email: []const u8,
password_hash: []const u8,
is_confirmed: bool,
notify_comments: bool,

pub fn findByUsername(database: *fr.Session, username: []const u8) !?Self {
    return database.raw("SELECT " ++ columns ++ " FROM users WHERE username = ?", .{username}).fetchOne(Self);
}

pub fn findByEmail(database: *fr.Session, email: []const u8) !?Self {
    return database.raw("SELECT " ++ columns ++ " FROM users WHERE email = ?", .{email}).fetchOne(Self);
}

pub fn findByPhoto(database: *fr.Session, photo_id: u32) !?Self {
    return database.raw(
        "SELECT " ++ columns ++ " FROM users JOIN photos ON photos.user_id = users.id WHERE photos.id = ?",
        .{photo_id},
    ).fetchOne(Self);
}

pub fn findBySession(database: *fr.Session, token_hash: []const u8) !?Self {
    return database.raw(
        "SELECT " ++ columns ++ " FROM users JOIN sessions ON sessions.user_id = users.id " ++
            "WHERE token_hash = ? AND expires_at > unixepoch()",
        .{token_hash},
    ).fetchOne(Self);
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

pub fn delete(database: *fr.Session, id: u32) !void {
    try database.exec("DELETE FROM users WHERE id = ?", .{id});
}

pub fn isTakenByAnother(database: *fr.Session, id: u32, username: []const u8, email: []const u8) !bool {
    return try database.raw(
        "SELECT EXISTS (SELECT 1 FROM users WHERE id != ? AND (username = ? OR email = ?))",
        .{ id, username, email },
    ).get(bool) orelse unreachable;
}

pub fn setUsername(database: *fr.Session, id: u32, username: []const u8) !void {
    try database.exec("UPDATE users SET username = ? WHERE id = ?", .{ username, id });
}

pub fn setPasswordHash(database: *fr.Session, id: u32, password_hash: []const u8) !void {
    try database.exec("UPDATE users SET password_hash = ? WHERE id = ?", .{ password_hash, id });
}

pub fn setNotifyComments(database: *fr.Session, id: u32, notify_comments: bool) !void {
    try database.exec("UPDATE users SET notify_comments = ? WHERE id = ?", .{ notify_comments, id });
}

/// Returns false when someone else confirmed the same address first.
pub fn confirmEmail(database: *fr.Session, id: u32, email: []const u8) !bool {
    if (try isTakenByAnother(database, id, "", email)) {
        return false;
    }

    try database.exec("UPDATE users SET email = ?, is_confirmed = 1 WHERE id = ?", .{ email, id });

    return true;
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
