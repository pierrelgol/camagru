const std = @import("std");
const fr = @import("fridge");

const image = @import("../image.zig");

const Self = @This();

pub const page_size = 6;

const no_viewer = 0;

const select_cards =
    \\SELECT photos.id, username, strftime('%Y-%m-%d %H:%M', photos.created_at, 'unixepoch') AS created_at,
    \\    photos.created_at AS version,
    \\    (SELECT COUNT(*) FROM likes WHERE photo_id = photos.id) AS like_count,
    \\    (SELECT COUNT(*) FROM comments WHERE photo_id = photos.id) AS comment_count,
    \\    EXISTS (SELECT 1 FROM likes WHERE photo_id = photos.id AND user_id = ?1) AS is_liked,
    \\    photos.user_id = ?1 AS is_mine,
    \\    ?1 != 0 AS is_logged_in
    \\FROM photos JOIN users ON users.id = photos.user_id
    \\
;

id: u32,
username: []const u8,
created_at: []const u8,
/// Part of the image address: ids start over with a new database, but browsers keep the old images.
version: u32,
like_count: u32,
comment_count: u32,
is_liked: bool,
is_mine: bool,
is_logged_in: bool,

pub const Comment = struct {
    username: []const u8,
    created_at: []const u8,
    body: []const u8,
};

const OwnedBlob = struct {
    bytes: []const u8,

    // fridge's own Blob points into the statement, which is gone once the row is returned.
    pub fn fromValue(value: fr.Value, arena: std.mem.Allocator) !OwnedBlob {
        return .{ .bytes = try arena.dupe(u8, value.blob) };
    }
};

/// Newest first. A photo id as the cursor keeps pages stable while others keep posting.
pub fn listBefore(database: *fr.Session, maybe_viewer_id: ?u32, maybe_before_id: ?u32, limit: u32) ![]const Self {
    return database.raw(
        select_cards ++ "WHERE photos.id < ?2 ORDER BY photos.id DESC LIMIT ?3",
        .{ maybe_viewer_id orelse no_viewer, maybe_before_id orelse std.math.maxInt(u32), limit },
    ).fetchAll(Self);
}

pub fn listByUser(database: *fr.Session, user_id: u32) ![]const Self {
    return database.raw(select_cards ++ "WHERE photos.user_id = ?1 ORDER BY photos.id DESC", .{user_id}).fetchAll(Self);
}

pub fn find(database: *fr.Session, maybe_viewer_id: ?u32, id: u32) !?Self {
    return database.raw(select_cards ++ "WHERE photos.id = ?2", .{ maybe_viewer_id orelse no_viewer, id }).fetchOne(Self);
}

pub fn findPicture(database: *fr.Session, arena: std.mem.Allocator, id: u32) !?image.Picture {
    const Row = struct { mime: []const u8, bytes: OwnedBlob };
    const row = try database.raw("SELECT mime, bytes FROM photos WHERE id = ?", .{id}).fetchOne(Row) orelse return null;

    return .{ .mime = try arena.dupe(u8, row.mime), .bytes = try arena.dupe(u8, row.bytes.bytes) };
}

pub fn create(database: *fr.Session, user_id: u32, picture: image.Picture) !void {
    try database.exec(
        "INSERT INTO photos (user_id, mime, bytes) VALUES (?, ?, ?)",
        .{ user_id, picture.mime, fr.Blob{ .bytes = picture.bytes } },
    );
}

/// Returns false when the photo does not exist or belongs to someone else.
pub fn delete(database: *fr.Session, user_id: u32, id: u32) !bool {
    try database.exec("DELETE FROM photos WHERE id = ? AND user_id = ?", .{ id, user_id });

    return try database.conn.rowsAffected() == 1;
}

pub fn toggleLike(database: *fr.Session, user_id: u32, id: u32) !void {
    try database.exec("DELETE FROM likes WHERE photo_id = ? AND user_id = ?", .{ id, user_id });

    if (try database.conn.rowsAffected() == 1) {
        return;
    }

    try database.exec(
        "INSERT INTO likes (photo_id, user_id) SELECT id, ? FROM photos WHERE id = ? ON CONFLICT DO NOTHING",
        .{ user_id, id },
    );
}

pub fn addComment(database: *fr.Session, user_id: u32, id: u32, body: []const u8) !void {
    try database.exec(
        "INSERT INTO comments (photo_id, user_id, body) SELECT id, ?, ? FROM photos WHERE id = ?",
        .{ user_id, body, id },
    );
}

pub fn listComments(database: *fr.Session, id: u32) ![]const Comment {
    return database.raw(
        "SELECT username, strftime('%Y-%m-%d %H:%M', comments.created_at, 'unixepoch') AS created_at, body " ++
            "FROM comments JOIN users ON users.id = comments.user_id WHERE photo_id = ? ORDER BY comments.id",
        .{id},
    ).fetchAll(Comment);
}
