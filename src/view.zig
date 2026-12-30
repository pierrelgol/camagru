const std = @import("std");
const tk = @import("tokamak");

pub const Page = struct {
    title: []const u8,
    template: []const u8,
};

const card_template = @embedFile("views/card.html");

pub const gallery: Page = .{ .title = "Gallery", .template = @embedFile("views/gallery_top.html") ++ card_template ++ @embedFile("views/gallery_bottom.html") };
pub const photo: Page = .{ .title = "Photo", .template = "<div class=\"photo\">{{#card}}" ++ card_template ++ "{{/card}}" ++ @embedFile("views/comments.html") ++ "</div>" };
pub const studio: Page = .{ .title = "Studio", .template = @embedFile("views/studio.html") };
pub const register: Page = .{ .title = "Sign up", .template = @embedFile("views/register.html") };
pub const login: Page = .{ .title = "Log in", .template = @embedFile("views/login.html") };
pub const forgot: Page = .{ .title = "Forgotten password", .template = @embedFile("views/forgot.html") };
pub const reset: Page = .{ .title = "New password", .template = @embedFile("views/reset.html") };
pub const account: Page = .{ .title = "Account", .template = @embedFile("views/account.html") };
pub const failure: Page = .{ .title = "Oops", .template = "<p><a href=\"/\">Back to the gallery</a></p>" };

pub fn render(arena: std.mem.Allocator, comptime page: Page, data: anytype) ![]const u8 {
    const template = @embedFile("views/layout_top.html") ++ page.template ++ @embedFile("views/layout_bottom.html");

    return renderEscaped(arena, template, data);
}

/// Tokamak templates do not escape, so every runtime string is escaped before it reaches one.
fn renderEscaped(arena: std.mem.Allocator, comptime template: []const u8, data: anytype) ![]const u8 {
    return tk.tpl.raw(arena, template, try escape(arena, data));
}

fn escape(arena: std.mem.Allocator, value: anytype) std.mem.Allocator.Error!@TypeOf(value) {
    const Value = @TypeOf(value);

    if (Value == []const u8) {
        return escapeText(arena, value);
    }

    switch (@typeInfo(Value)) {
        .@"struct" => |info| {
            var escaped: Value = undefined;

            inline for (info.field_names, info.field_attrs) |field_name, field_attributes| {
                if (!field_attributes.@"comptime") {
                    @field(escaped, field_name) = try escape(arena, @field(value, field_name));
                }
            }

            return escaped;
        },
        .pointer => |info| {
            if (info.size != .slice or info.child == u8) {
                @compileError("cannot escape " ++ @typeName(Value));
            }

            const escaped = try arena.alloc(info.child, value.len);

            for (escaped, value) |*escaped_item, item| {
                escaped_item.* = try escape(arena, item);
            }

            return escaped;
        },
        .int, .bool => return value,
        else => @compileError("cannot escape " ++ @typeName(Value)),
    }
}

fn escapeText(arena: std.mem.Allocator, text: []const u8) ![]const u8 {
    var escaped: std.ArrayList(u8) = .empty;

    for (text) |character| {
        switch (character) {
            '&' => try escaped.appendSlice(arena, "&amp;"),
            '<' => try escaped.appendSlice(arena, "&lt;"),
            '>' => try escaped.appendSlice(arena, "&gt;"),
            '"' => try escaped.appendSlice(arena, "&quot;"),
            '\'' => try escaped.appendSlice(arena, "&#39;"),
            else => try escaped.append(arena, character),
        }
    }

    return escaped.items;
}

test "runtime strings are escaped at every depth" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();

    const Comment = struct { body: []const u8 };
    var comments: []const Comment = &.{.{ .body = "<script>alert('x')</script>" }};
    var title: []const u8 = "a \"b\" & c";
    _ = .{ &title, &comments };

    const html = try renderEscaped(
        arena_state.allocator(),
        "<p title=\"{{title}}\">{{#page}}{{#comments}}{{body}}{{/comments}}{{/page}}</p>",
        .{ .title = title, .page = .{ .comments = comments } },
    );

    try std.testing.expectEqualStrings(
        "<p title=\"a &quot;b&quot; &amp; c\">&lt;script&gt;alert(&#39;x&#39;)&lt;/script&gt;</p>",
        html,
    );
}
