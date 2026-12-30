const std = @import("std");

const header_size = 13;
const trailer = 0x3b;
const image_separator = 0x2c;
const extension_introducer = 0x21;

const Still = struct {
    screen_size: []const u8,
    palette_size_bits: u8,
    palette: []const u8,
    descriptor: []const u8,
    pixels: []const u8,
};

/// Joins single-image GIFs, as written by libgd, into one looping animation.
pub fn animate(arena: std.mem.Allocator, stills: []const []const u8, delay_centiseconds: u16) ![]const u8 {
    std.debug.assert(stills.len > 0);

    var writer_state: std.Io.Writer.Allocating = .init(arena);
    const writer = &writer_state.writer;
    const first = try parseStill(stills[0]);

    try writer.writeAll("GIF89a");
    try writer.writeAll(first.screen_size);
    try writer.writeAll(&.{ 0, 0, 0 });
    try writer.writeAll("\x21\xff\x0bNETSCAPE2.0\x03\x01\x00\x00\x00");

    for (stills) |encoded_still| {
        const still = try parseStill(encoded_still);

        try writer.writeAll(&.{ extension_introducer, 0xf9, 4, 4 });
        try writer.writeInt(u16, delay_centiseconds, .little);
        try writer.writeAll(&.{ 0, 0 });

        const has_local_palette = 0x80;

        try writer.writeAll(still.descriptor[0..9]);
        try writer.writeByte(has_local_palette | still.palette_size_bits);
        try writer.writeAll(still.palette);
        try writer.writeAll(still.pixels);
    }

    try writer.writeByte(trailer);

    return writer_state.written();
}

fn parseStill(encoded: []const u8) !Still {
    if (encoded.len < header_size or !std.mem.startsWith(u8, encoded, "GIF8")) {
        return error.InvalidGif;
    }

    const palette_size_bits = encoded[10] & 0x07;
    const palette_end = header_size + (@as(usize, 3) << @intCast(palette_size_bits + 1));
    var position = palette_end;

    while (position + 2 < encoded.len and encoded[position] == extension_introducer) {
        position = try skipSubBlocks(encoded, position + 2);
    }

    const pixels_start = position + 10;

    if (pixels_start >= encoded.len or encoded[position] != image_separator) {
        return error.InvalidGif;
    }

    const pixels_end = try skipSubBlocks(encoded, pixels_start + 1);

    return .{
        .screen_size = encoded[6..10],
        .palette_size_bits = palette_size_bits,
        .palette = encoded[header_size..palette_end],
        .descriptor = encoded[position..pixels_start],
        .pixels = encoded[pixels_start..pixels_end],
    };
}

fn skipSubBlocks(encoded: []const u8, start: usize) !usize {
    var position = start;

    while (position < encoded.len) {
        const block_size = encoded[position];
        position += @as(usize, block_size) + 1;

        if (block_size == 0) {
            return position;
        }
    }

    return error.InvalidGif;
}

test "animate keeps every still and rejects truncated ones" {
    const still = "GIF87a\x01\x00\x01\x00\x80\x00\x00" ++ "\x00\x00\x00\xff\xff\xff" ++
        "\x2c\x00\x00\x00\x00\x01\x00\x01\x00\x00" ++ "\x02\x02\x44\x01\x00" ++ "\x3b";

    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();

    const animation = try animate(arena_state.allocator(), &.{ still, still }, 20);

    try std.testing.expect(std.mem.startsWith(u8, animation, "GIF89a\x01\x00\x01\x00\x00"));
    try std.testing.expectEqual(2, std.mem.count(u8, animation, "\x21\xf9\x04\x04\x14\x00\x00\x00\x2c"));
    try std.testing.expectEqual(trailer, animation[animation.len - 1]);
    try std.testing.expectError(error.InvalidGif, animate(arena_state.allocator(), &.{still[0 .. still.len - 3]}, 20));
}
