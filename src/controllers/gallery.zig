const std = @import("std");
const tk = @import("tokamak");
const fr = @import("fridge");

const Config = @import("../Config.zig");
const Mailer = @import("../Mailer.zig");
const Photo = @import("../models/Photo.zig");
const User = @import("../models/User.zig");
const Visit = @import("../Visit.zig");
const security = @import("../security.zig");
const validation = @import("../validation.zig");
const view = @import("../view.zig");

const log = std.log.scoped(.camagru);

const GalleryQuery = struct {
    // Tokamak reads a field without a default as mandatory.
    before: ?u32 = null,
};

pub fn showGallery(database: *fr.Session, visit: *Visit, query: GalleryQuery) !void {
    const found = try Photo.listBefore(database, viewerId(visit), query.before, Photo.page_size + 1);
    const cards = found[0..@min(found.len, Photo.page_size)];
    const has_older = found.len > cards.len;
    var oldest_id: u32 = 0;

    if (has_older) {
        oldest_id = cards[cards.len - 1].id;
    }

    try visit.render(view.gallery, .{
        .cards = cards,
        .oldest_id = oldest_id,
        .is_past_first_page = query.before != null,
    });
}

pub fn showPhoto(database: *fr.Session, visit: *Visit, config: *const Config, id: u32) !void {
    try renderPhoto(database, visit, config, id, "");
}

fn renderPhoto(database: *fr.Session, visit: *Visit, config: *const Config, id: u32, comment_draft: []const u8) !void {
    const card = try Photo.find(database, viewerId(visit), id) orelse return error.NotFound;
    const url: []const u8 = try std.fmt.allocPrint(visit.arena, "{s}/photo/{d}", .{ config.site_url, id });

    try visit.render(view.photo, .{
        .card = card,
        .id = id,
        .comment_draft = comment_draft,
        .comments = try Photo.listComments(database, id),
        .is_logged_in = card.is_logged_in,
        .csrf_token = visit.csrfToken(),
        .share_url = url,
        .encoded_share_url = try percentEncode(visit.arena, url),
    });
}

fn viewerId(visit: *const Visit) ?u32 {
    const viewer = visit.maybe_user orelse return null;

    return viewer.id;
}

fn percentEncode(arena: std.mem.Allocator, text: []const u8) ![]const u8 {
    var writer_state: std.Io.Writer.Allocating = .init(arena);
    try std.Uri.Component.percentEncode(&writer_state.writer, text, std.ascii.isAlphanumeric);

    return writer_state.written();
}

pub fn showImage(context: *tk.Context, database: *fr.Session, id: u32) !void {
    const picture = try Photo.findPicture(database, context.allocator, id) orelse return error.NotFound;

    context.res.header("content-type", picture.mime);
    context.res.header("cache-control", "public, max-age=3600");
    context.res.body = picture.bytes;
}

pub fn toggleLike(database: *fr.Session, visit: *Visit, id: u32) !void {
    const user = try visit.requireUser();

    try Photo.toggleLike(database, user.id, id);
    try visit.redirectToPhoto(id);
}

pub fn addComment(database: *fr.Session, visit: *Visit, mailer: *const Mailer, config: *const Config, id: u32) !void {
    const user = try visit.requireUser();
    const author = try User.findByPhoto(database, id) orelse return error.NotFound;
    // Browsers send two characters for each line break but count one.
    const body = try std.mem.replaceOwned(u8, visit.arena, try visit.trimmedField("body"), "\r\n", "\n");
    const character_count = std.unicode.utf8CountCodepoints(body) catch unreachable;

    if (character_count == 0 or character_count > validation.max_comment_length) {
        visit.error_message = "Comments have 1 to 500 characters.";
        return renderPhoto(database, visit, config, id, body);
    }

    if (!try security.isAttemptAllowed(database, "comment", user.username, 30)) {
        visit.error_message = "That is a lot of comments. Please wait a few minutes.";
        return renderPhoto(database, visit, config, id, body);
    }

    try Photo.addComment(database, user.id, id, body);

    if (author.notify_comments) {
        mailer.send(.{
            .recipient = author.email,
            .subject = "New comment on your photo",
            .greeting_name = author.username,
            .text = try std.fmt.allocPrint(visit.arena, "{s} commented on your photo. Read it here:", .{user.username}),
            .link_path = try std.fmt.allocPrint(visit.arena, "/photo/{d}", .{id}),
        }) catch |err| {
            // The comment is saved, so a mail outage must not look like a failure to its author.
            log.err("comment notification not sent: {t}", .{err});
        };
    }

    try visit.redirectToPhoto(id);
}
