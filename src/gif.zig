const std = @import("std");

const header_size = 13;
const descriptor_size = 10;
const trailer = 0x3b;
const image_separator = 0x2c;

/// Joins single-image GIFs, as written by libgd, into one looping animation.
pub fn animate(arena: std.mem.Allocator, stills: []const []const u8, delay_centiseconds: u16) ![]const u8 {
    std.debug.assert(stills.len > 0 and stills[0].len > header_size);

    var writer_state: std.Io.Writer.Allocating = .init(arena);
    const writer = &writer_state.writer;

    try writer.writeAll("GIF89a");
    try writer.writeAll(stills[0][6..10]);
    try writer.writeAll(&.{ 0, 0, 0 });
    try writer.writeAll("\x21\xff\x0bNETSCAPE2.0\x03\x01\x00\x00\x00");

    for (stills) |still| {
        const palette_size_bits = still[10] & 0x07;
        const palette_end = header_size + (@as(usize, 3) << @intCast(palette_size_bits + 1));
        const pixels_start = palette_end + descriptor_size;

        // libgd writes one image without extensions, so its data runs from the palette to the trailer.
        if (still.len <= pixels_start or still[palette_end] != image_separator or still[still.len - 1] != trailer) {
            return error.InvalidGif;
        }

        try writer.writeAll("\x21\xf9\x04\x04");
        try writer.writeInt(u16, delay_centiseconds, .little);
        try writer.writeAll(&.{ 0, 0 });

        const has_local_palette = 0x80;

        try writer.writeAll(still[palette_end .. pixels_start - 1]);
        try writer.writeByte(has_local_palette | palette_size_bits);
        try writer.writeAll(still[header_size..palette_end]);
        try writer.writeAll(still[pixels_start .. still.len - 1]);
    }

    try writer.writeByte(trailer);

    return writer_state.written();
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
