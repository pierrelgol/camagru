const std = @import("std");
const fr = @import("fridge");

const Photo = @import("../models/Photo.zig");
const Visit = @import("../Visit.zig");
const image = @import("../image.zig");
const security = @import("../security.zig");
const view = @import("../view.zig");

pub const max_upload_size = 12 * 1024 * 1024;

const max_frame_count = 12;
const min_scale = 10;

const Sticker = struct {
    name: []const u8,
    label: []const u8,
    default_scale: u8,
};

const stickers: []const Sticker = &.{
    .{ .name = "cat", .label = "Space cat", .default_scale = 50 },
    .{ .name = "helmet", .label = "Space helmet", .default_scale = 60 },
    .{ .name = "sunglasses", .label = "Sunglasses", .default_scale = 35 },
    .{ .name = "moustache", .label = "Moustache", .default_scale = 25 },
    .{ .name = "crown", .label = "Crown", .default_scale = 35 },
    .{ .name = "party-hat", .label = "Party hat", .default_scale = 30 },
    .{ .name = "hearts", .label = "Hearts", .default_scale = 60 },
    .{ .name = "frame", .label = "Picture frame", .default_scale = 100 },
};

pub fn showStudio(database: *fr.Session, visit: *Visit) !void {
    const user = try visit.requireUser();

    try visit.render(view.studio, .{
        .csrf_token = visit.csrfToken(),
        .stickers = stickers,
        .photos = try Photo.listByUser(database, user.id),
    });
}

pub fn createPhoto(database: *fr.Session, visit: *Visit) !void {
    const user = try visit.requireUser();
    const frames = try visit.files("frame");

    const sticker = findSticker(try visit.field("sticker")) orelse {
        visit.error_message = "Pick a sticker first.";
        return showStudio(database, visit);
    };

    const placement: image.Placement = .{
        .x = try percentage(visit, "x", 0),
        .y = try percentage(visit, "y", 0),
        .scale = try percentage(visit, "scale", min_scale),
    };

    if (frames.len == 0 or frames.len > max_frame_count) {
        visit.error_message = "Take a picture or choose an image first.";
        return showStudio(database, visit);
    }

    if (!try security.isAttemptAllowed(database, "capture", user.username, 60)) {
        visit.error_message = "That is a lot of photos. Please wait a few minutes.";
        return showStudio(database, visit);
    }

    const sticker_path = try std.fmt.allocPrint(visit.arena, "public/stickers/{s}.png", .{sticker.name});
    const sticker_png = try std.Io.Dir.cwd().readFileAlloc(visit.io, sticker_path, visit.arena, .unlimited);

    const picture = image.compose(visit.io, visit.arena, frames, sticker_png, placement) catch |err| switch (err) {
        error.InvalidImage => {
            visit.error_message = "We can only use PNG or JPEG images of up to 25 megapixels.";
            return showStudio(database, visit);
        },
        else => return err,
    };

    try Photo.create(database, user.id, picture);
    try visit.redirect("/studio", "captured");
}

fn findSticker(name: []const u8) ?Sticker {
    for (stickers) |sticker| {
        if (std.mem.eql(u8, sticker.name, name)) {
            return sticker;
        }
    }

    return null;
}

fn percentage(visit: *Visit, name: []const u8, minimum: u8) !u8 {
    const value = std.fmt.parseInt(u8, try visit.field(name), 10) catch return error.BadRequest;

    if (value < minimum or value > 100) {
        return error.BadRequest;
    }

    return value;
}

pub fn deletePhoto(database: *fr.Session, visit: *Visit, id: u32) !void {
    const user = try visit.requireUser();

    if (!try Photo.delete(database, user.id, id)) {
        return error.NotFound;
    }

    try visit.redirect("/studio", "photo_deleted");
}
