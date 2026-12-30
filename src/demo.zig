const std = @import("std");
const fr = @import("fridge");

const Photo = @import("models/Photo.zig");
const User = @import("models/User.zig");
const image = @import("image.zig");
const security = @import("security.zig");

const Member = struct {
    username: []const u8,
    sticker: []const u8,
    placement: image.Placement,
    comment: []const u8,
};

const members: []const Member = &.{
    .{ .username = "alexanderj", .sticker = "moustache", .placement = .{ .x = 50, .y = 70, .scale = 28 }, .comment = "This one made my day." },
    .{ .username = "ethanm", .sticker = "crown", .placement = .{ .x = 50, .y = 12, .scale = 40 }, .comment = "Long live the king!" },
    .{ .username = "avat", .sticker = "hearts", .placement = .{ .x = 50, .y = 30, .scale = 90 }, .comment = "So good, I need that sticker." },
    .{ .username = "sophiab", .sticker = "party-hat", .placement = .{ .x = 50, .y = 12, .scale = 30 }, .comment = "Whose birthday is it?" },
    .{ .username = "jamesd", .sticker = "frame", .placement = .{ .x = 50, .y = 50, .scale = 100 }, .comment = "That belongs in a museum." },
    .{ .username = "charlottem", .sticker = "cat", .placement = .{ .x = 80, .y = 70, .scale = 40 }, .comment = "The cat approves." },
    .{ .username = "evelyns", .sticker = "crown", .placement = .{ .x = 55, .y = 12, .scale = 40 }, .comment = "Looking great, everyone." },
    .{ .username = "danielc", .sticker = "sunglasses", .placement = .{ .x = 50, .y = 53, .scale = 45 }, .comment = "Too cool." },
    .{ .username = "liamg", .sticker = "helmet", .placement = .{ .x = 50, .y = 50, .scale = 75 }, .comment = "Ready for launch." },
    .{ .username = "isabellad", .sticker = "sunglasses", .placement = .{ .x = 50, .y = 53, .scale = 45 }, .comment = "Summer mood." },
    .{ .username = "averyp", .sticker = "party-hat", .placement = .{ .x = 50, .y = 12, .scale = 30 }, .comment = "Best photo booth ever." },
    .{ .username = "chloem", .sticker = "hearts", .placement = .{ .x = 50, .y = 30, .scale = 90 }, .comment = "Love it!" },
};

/// Fills an empty gallery with made-up members. Nobody can log in as them: their password is random.
pub fn fillEmptyGallery(io: std.Io, arena: std.mem.Allocator, database: *fr.Session) !void {
    const photo_count = try database.raw("SELECT COUNT(*) FROM photos", .{}).get(u32) orelse unreachable;

    if (photo_count > 0) {
        return;
    }

    const password_hash = try security.hashPassword(arena, io, &try security.randomToken(io));
    var user_ids: [members.len]u32 = undefined;
    var photo_ids: [members.len]u32 = undefined;

    for (members, &user_ids, &photo_ids) |member, *user_id, *photo_id| {
        // example.org is reserved, so no real mailbox can ever receive their notifications.
        const email = try std.fmt.allocPrint(arena, "{s}@example.org", .{member.username});

        // The administrator deleted the demo photos, or a real member has this name.
        user_id.* = try User.create(database, member.username, email, password_hash) orelse return;
        _ = try User.confirmEmail(database, user_id.*, email);
        try User.setNotifyComments(database, user_id.*, false);

        try Photo.create(database, user_id.*, try takePhoto(io, arena, member));
        photo_id.* = @intCast(try database.conn.lastInsertRowId());
    }

    for (user_ids, members, 0..) |user_id, member, index| {
        for (0..index % 5 + 1) |distance| {
            try Photo.toggleLike(database, user_id, photo_ids[(index + distance * 2 + 1) % members.len]);
        }

        try Photo.addComment(database, user_id, photo_ids[(index * 5 + 3) % members.len], member.comment);
    }
}

fn takePhoto(io: std.Io, arena: std.mem.Allocator, member: Member) !image.Picture {
    const face_path = try std.fmt.allocPrint(arena, "demo/{s}.jpg", .{member.username});
    const sticker_path = try std.fmt.allocPrint(arena, "public/stickers/{s}.png", .{member.sticker});
    const face = try std.Io.Dir.cwd().readFileAlloc(io, face_path, arena, .unlimited);
    const sticker = try std.Io.Dir.cwd().readFileAlloc(io, sticker_path, arena, .unlimited);

    return image.compose(io, arena, &.{face}, sticker, member.placement);
}

test fillEmptyGallery {
    const io = std.testing.io;
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();

    var database: fr.Session = try .open(fr.SQLite3, io, std.testing.allocator, .{ .filename = ":memory:" });
    defer database.deinit();
    try database.conn.execAll(@embedFile("schema.sql"));

    try fillEmptyGallery(io, arena_state.allocator(), &database);
    try std.testing.expectEqual(@as(?usize, members.len), try database.raw("SELECT COUNT(*) FROM photos", .{}).get(usize));
    try std.testing.expectEqual(@as(?usize, members.len), try database.raw("SELECT COUNT(*) FROM comments", .{}).get(usize));

    try fillEmptyGallery(io, arena_state.allocator(), &database);
    try std.testing.expectEqual(@as(?usize, members.len), try database.raw("SELECT COUNT(*) FROM users", .{}).get(usize));
}
