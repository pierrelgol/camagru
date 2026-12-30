const std = @import("std");
const tk = @import("tokamak");

const Config = @import("Config.zig");
const security = @import("security.zig");

const Self = @This();
const line_buffer_size = 1024;
const delivery_timeout: std.Io.Duration = .fromSeconds(5);
const month_names = [_][]const u8{ "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" };

pub const Mail = struct {
    recipient: []const u8,
    subject: []const u8,
    greeting_name: []const u8,
    text: []const u8,
    /// Path on this site, starting with a slash.
    link_path: []const u8,
};

io: std.Io,
config: *const Config,

/// Speaks plain SMTP to the mail container, which handles TLS and authentication when it relays.
pub fn send(self: *const Self, mail: Mail) !void {
    const Outcome = union(enum) { delivered: anyerror!void, expired: std.Io.Cancelable!void };
    var outcomes: [2]Outcome = undefined;
    var select: std.Io.Select(Outcome) = .init(self.io, &outcomes);
    defer select.cancelDiscard();

    // A mail server that never answers would otherwise hold a server thread and a database connection forever.
    try select.concurrent(.expired, std.Io.sleep, .{ self.io, delivery_timeout, .awake });
    try select.concurrent(.delivered, deliver, .{ self, mail });

    switch (try select.await()) {
        .delivered => |result| return result,
        .expired => return error.MailTimeout,
    }
}

fn deliver(self: *const Self, mail: Mail) anyerror!void {
    const host_name: std.Io.net.HostName = try .init(self.config.smtp_host);
    const stream = try host_name.connect(self.io, self.config.smtp_port, .{ .mode = .stream });
    defer stream.close(self.io);

    var read_buffer: [line_buffer_size]u8 = undefined;
    var write_buffer: [line_buffer_size]u8 = undefined;
    var stream_reader = stream.reader(self.io, &read_buffer);
    var stream_writer = stream.writer(self.io, &write_buffer);
    const reader = &stream_reader.interface;
    const writer = &stream_writer.interface;

    try expectReply(reader, '2');
    try command(reader, writer, '2', "EHLO camagru\r\n", .{});
    try command(reader, writer, '2', "MAIL FROM:<{s}>\r\n", .{self.config.mail_from});
    try command(reader, writer, '2', "RCPT TO:<{s}>\r\n", .{mail.recipient});
    try command(reader, writer, '3', "DATA\r\n", .{});

    try self.writeMessage(writer, mail);
    try command(reader, writer, '2', ".\r\n", .{});

    try writer.writeAll("QUIT\r\n");
    try writer.flush();
}

fn command(reader: *std.Io.Reader, writer: *std.Io.Writer, expected_class: u8, comptime format: []const u8, arguments: anytype) !void {
    try writer.print(format, arguments);
    try writer.flush();
    try expectReply(reader, expected_class);
}

fn writeMessage(self: *const Self, writer: *std.Io.Writer, mail: Mail) !void {
    const now: tk.time.Time = .unix(std.Io.Timestamp.now(self.io, .real).toSeconds());
    const today = now.date();
    const message_id = try security.randomToken(self.io);

    try writer.print("From: Camagru <{s}>\r\nTo: <{s}>\r\nSubject: {s}\r\n", .{
        self.config.mail_from,
        mail.recipient,
        mail.subject,
    });
    try writer.print("Date: {d} {s} {d} {d:0>2}:{d:0>2}:{d:0>2} +0000\r\n", .{
        today.day,
        month_names[today.month - 1],
        @as(u32, @intCast(today.year)),
        now.hour(),
        now.minute(),
        now.second(),
    });
    try writer.print("Message-ID: <{s}@camagru>\r\n", .{&message_id});
    try writer.writeAll("MIME-Version: 1.0\r\nContent-Type: text/plain; charset=utf-8\r\n\r\n");
    try writer.print("Hello {s},\r\n\r\n{s}\r\n\r\n{s}{s}\r\n\r\nCamagru\r\n", .{
        mail.greeting_name,
        mail.text,
        self.config.site_url,
        mail.link_path,
    });
}

fn expectReply(reader: *std.Io.Reader, expected_class: u8) !void {
    while (true) {
        const line = try reader.takeDelimiterInclusive('\n');

        if (line.len < 4 or line[0] != expected_class) {
            return error.MailRejected;
        }

        const is_last_line = line[3] != '-';

        if (is_last_line) {
            return;
        }
    }
}
