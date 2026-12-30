const std = @import("std");

const gif = @import("gif.zig");

const max_source_side = 8000;
const max_source_pixels = 25_000_000;
const jpeg_quality = 90;
const jpeg_end_marker = "\xff\xd9";
const jpeg_scan_marker = "\xff\xda";
const max_jpeg_scans = 100;
const gif_delay_centiseconds = 20;
const gif_palette_size = 256;

const still_size: Size = .{ .width = 800, .height = 600 };
const animation_size: Size = .{ .width = 400, .height = 300 };

const Size = struct {
    width: c_int,
    height: c_int,
};

pub const Picture = struct {
    mime: []const u8,
    bytes: []const u8,
};

/// All values are percentages of the picture: the sticker's centre, and its width.
pub const Placement = struct {
    x: u8,
    y: u8,
    scale: u8,
};

const Canvas = opaque {};

var picture_mutex: std.Io.Mutex = .init;

extern fn gdImageCreateFromPngPtr(size: c_int, data: [*]const u8) ?*Canvas;
extern fn gdImageCreateFromJpegPtr(size: c_int, data: [*]const u8) ?*Canvas;
extern fn gdImageCreateTrueColor(width: c_int, height: c_int) ?*Canvas;
extern fn gdImageCopyResampled(target: *Canvas, source: *Canvas, target_x: c_int, target_y: c_int, source_x: c_int, source_y: c_int, target_width: c_int, target_height: c_int, source_width: c_int, source_height: c_int) void;
extern fn gdImageTrueColorToPalette(canvas: *Canvas, dither: c_int, color_count: c_int) c_int;
extern fn gdImageJpegPtr(canvas: *Canvas, size: *c_int, quality: c_int) ?[*]u8;
extern fn gdImageGifPtr(canvas: *Canvas, size: *c_int) ?[*]u8;
extern fn gdImageDestroy(canvas: *Canvas) void;
extern fn gdFree(pointer: *anyopaque) void;
extern fn gdSetErrorMethod(method: *const fn () callconv(.c) void) void;

/// libgd prints a warning on stderr for every corrupt upload, and those are already reported to the user.
pub fn silenceLibraryWarnings() void {
    const Silence = struct {
        fn ignore() callconv(.c) void {}
    };

    gdSetErrorMethod(Silence.ignore);
}

/// One frame gives a JPEG, several give an animated GIF.
pub fn compose(io: std.Io, arena: std.mem.Allocator, frames: []const []const u8, sticker_png: []const u8, placement: Placement) !Picture {
    std.debug.assert(frames.len > 0);

    if (frames.len == 1) {
        const canvas = try superpose(io, frames[0], sticker_png, placement, still_size);
        defer gdImageDestroy(canvas);

        var size: c_int = 0;
        const encoded = gdImageJpegPtr(canvas, &size, jpeg_quality) orelse return error.OutOfMemory;

        return .{ .mime = "image/jpeg", .bytes = try takeEncoded(arena, encoded, size) };
    }

    const stills = try arena.alloc([]const u8, frames.len);

    for (stills, frames) |*still, frame| {
        const canvas = try superpose(io, frame, sticker_png, placement, animation_size);
        defer gdImageDestroy(canvas);

        if (gdImageTrueColorToPalette(canvas, 1, gif_palette_size) == 0) {
            return error.OutOfMemory;
        }

        var size: c_int = 0;
        const encoded = gdImageGifPtr(canvas, &size) orelse return error.OutOfMemory;
        still.* = try takeEncoded(arena, encoded, size);
    }

    return .{ .mime = "image/gif", .bytes = try gif.animate(arena, stills, gif_delay_centiseconds) };
}

fn takeEncoded(arena: std.mem.Allocator, encoded: [*]u8, size: c_int) ![]const u8 {
    defer gdFree(encoded);

    return arena.dupe(u8, encoded[0..@intCast(size)]);
}

/// Works on one picture at a time: a decoded picture takes up to 100 MB, and the console is shared.
fn superpose(io: std.Io, frame: []const u8, sticker_png: []const u8, placement: Placement, size: Size) !*Canvas {
    try picture_mutex.lock(io);
    defer picture_mutex.unlock(io);

    // libpng and libjpeg print warnings straight to stderr, even about pictures they can read.
    const console = std.c.dup(std.posix.STDERR_FILENO);

    if (console < 0) {
        return error.SystemResources;
    }

    defer {
        _ = std.c.dup2(console, std.posix.STDERR_FILENO);
        _ = std.c.close(console);
    }

    const nowhere = std.c.open("/dev/null", .{ .ACCMODE = .WRONLY });

    if (nowhere < 0) {
        return error.SystemResources;
    }

    _ = std.c.dup2(nowhere, std.posix.STDERR_FILENO);
    _ = std.c.close(nowhere);

    return draw(frame, sticker_png, placement, size);
}

fn draw(frame: []const u8, sticker_png: []const u8, placement: Placement, size: Size) !*Canvas {
    const frame_size = try readSize(frame);
    const photo = try decode(frame);
    defer gdImageDestroy(photo);

    const sticker_size = try readSize(sticker_png);
    const sticker = try decode(sticker_png);
    defer gdImageDestroy(sticker);

    const canvas = gdImageCreateTrueColor(size.width, size.height) orelse return error.OutOfMemory;

    const crop_width = @max(1, @min(frame_size.width, @divTrunc(frame_size.height * size.width, size.height)));
    const crop_height = @max(1, @min(frame_size.height, @divTrunc(frame_size.width * size.height, size.width)));

    gdImageCopyResampled(
        canvas,
        photo,
        0,
        0,
        @divTrunc(frame_size.width - crop_width, 2),
        @divTrunc(frame_size.height - crop_height, 2),
        size.width,
        size.height,
        crop_width,
        crop_height,
    );

    const sticker_width = @divTrunc(size.width * placement.scale, 100);
    const sticker_height = @divTrunc(sticker_width * sticker_size.height, sticker_size.width);

    gdImageCopyResampled(
        canvas,
        sticker,
        @divTrunc(size.width * placement.x, 100) - @divTrunc(sticker_width, 2),
        @divTrunc(size.height * placement.y, 100) - @divTrunc(sticker_height, 2),
        0,
        0,
        sticker_width,
        sticker_height,
        sticker_size.width,
        sticker_size.height,
    );

    return canvas;
}

fn decode(encoded: []const u8) !*Canvas {
    const size: c_int = @intCast(encoded.len);

    if (isPng(encoded)) {
        return gdImageCreateFromPngPtr(size, encoded.ptr) orelse error.InvalidImage;
    }

    // Each scan costs a pass over the whole picture, and empty scans are nearly free to upload.
    if (std.mem.count(u8, encoded, jpeg_scan_marker) > max_jpeg_scans) {
        return error.InvalidImage;
    }

    // libgd accepts a truncated JPEG and paints the missing part grey.
    if (std.mem.lastIndexOf(u8, encoded, jpeg_end_marker) == null) {
        return error.InvalidImage;
    }

    return gdImageCreateFromJpegPtr(size, encoded.ptr) orelse error.InvalidImage;
}

fn isPng(encoded: []const u8) bool {
    return std.mem.startsWith(u8, encoded, "\x89PNG\r\n\x1a\n");
}

/// Reads the size from the header alone, so an image bomb is refused before any pixel is decoded.
fn readSize(encoded: []const u8) !Size {
    const size = try readHeaderSize(encoded);

    if (size.width < 1 or size.height < 1 or size.width > max_source_side or size.height > max_source_side) {
        return error.InvalidImage;
    }

    if (size.width * size.height > max_source_pixels) {
        return error.InvalidImage;
    }

    return size;
}

fn readHeaderSize(encoded: []const u8) !Size {
    if (isPng(encoded)) {
        // libpng tolerates chunks before IHDR, which would hide the real size from this check.
        if (encoded.len < 24 or !std.mem.eql(u8, encoded[12..16], "IHDR")) {
            return error.InvalidImage;
        }

        return .{
            .width = std.mem.readInt(i32, encoded[16..20], .big),
            .height = std.mem.readInt(i32, encoded[20..24], .big),
        };
    }

    if (!std.mem.startsWith(u8, encoded, "\xff\xd8\xff")) {
        return error.InvalidImage;
    }

    var position: usize = 2;

    while (position + 9 <= encoded.len) {
        if (encoded[position] != 0xff) {
            return error.InvalidImage;
        }

        const marker = encoded[position + 1];

        switch (marker) {
            0xff => position += 1,
            // These markers have no length, and libjpeg skips them.
            0x01, 0xd0...0xd7 => position += 2,
            0xc0...0xc3, 0xc5...0xc7, 0xc9...0xcb, 0xcd...0xcf => return .{
                .width = std.mem.readInt(u16, encoded[position + 7 ..][0..2], .big),
                .height = std.mem.readInt(u16, encoded[position + 5 ..][0..2], .big),
            },
            else => position += 2 + @as(usize, std.mem.readInt(u16, encoded[position + 2 ..][0..2], .big)),
        }
    }

    return error.InvalidImage;
}

test "readSize refuses anything that is not a reasonable PNG or JPEG" {
    const png_header = "\x89PNG\r\n\x1a\n\x00\x00\x00\x0dIHDR";
    const jpeg_start = "\xff\xd8\xff\xe0\x00\x04\x00\x00\xff\xc0\x00\x11\x08";

    try std.testing.expectEqual(Size{ .width = 640, .height = 480 }, try readSize(png_header ++ "\x00\x00\x02\x80\x00\x00\x01\xe0"));
    try std.testing.expectEqual(Size{ .width = 640, .height = 480 }, try readSize(jpeg_start ++ "\x01\xe0\x02\x80\x03"));

    try std.testing.expectError(error.InvalidImage, readSize(png_header ++ "\x7f\xff\xff\xff\x7f\xff\xff\xff"));
    try std.testing.expectError(error.InvalidImage, readSize(png_header));
    const hidden_png_size = "\x89PNG\r\n\x1a\n\x00\x00\x00\x08abCd\x00\x00\x02\x80\x00\x00\x01\xe0";
    try std.testing.expectError(error.InvalidImage, readSize(hidden_png_size));

    const hidden_jpeg_size = "\xff\xd8\xff\xd0\xff\xc0\x00\x11\x08\x75\x30\x75\x30\x03" ++ jpeg_start[2..] ++ "\x01\xe0\x02\x80\x03";
    try std.testing.expectError(error.InvalidImage, readSize(hidden_jpeg_size));

    try std.testing.expectError(error.InvalidImage, readSize("<?php system($_GET['x']); ?>"));
    try std.testing.expectError(error.InvalidImage, readSize("GIF89a"));
    try std.testing.expectError(error.InvalidImage, readSize(""));
}

test "decode refuses a JPEG with endless scans" {
    const scans: [max_jpeg_scans + 1][2]u8 = @splat(jpeg_scan_marker.*);

    try std.testing.expectError(error.InvalidImage, decode("\xff\xd8" ++ @as([scans.len * 2]u8, @bitCast(scans)) ++ jpeg_end_marker));
}
