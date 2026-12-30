const std = @import("std");
const tk = @import("tokamak");
const fr = @import("fridge");

const Config = @import("Config.zig");
const User = @import("models/User.zig");
const security = @import("security.zig");
const view = @import("view.zig");

const Self = @This();
const log = std.log.scoped(.camagru);

const session_cookie_name = "sid";
const session_lifetime_seconds = 7 * 24 * 60 * 60;

pub const Notice = enum {
    login_required,
    registered,
    confirmed,
    logged_out,
    reset_sent,
    password_reset,
    profile_saved,
    email_pending,
    notifications_saved,
    captured,
    photo_deleted,

    fn message(self: Notice) []const u8 {
        return switch (self) {
            .login_required => "Please log in first: the studio, likes and comments are for members.",
            .registered => "Almost there! Open the link we just emailed you to confirm your account.",
            .confirmed => "Your email address is confirmed.",
            .logged_out => "You are logged out.",
            .reset_sent => "If an account uses that address, a reset link is on its way.",
            .password_reset => "Your password is changed. You can log in now.",
            .profile_saved => "Your account is updated.",
            .email_pending => "Your account is updated. The new address takes effect once you open the link we sent to it.",
            .notifications_saved => "Your notification preference is saved.",
            .captured => "Your photo is in the gallery.",
            .photo_deleted => "The photo is deleted.",
        };
    }
};

io: std.Io,
arena: std.mem.Allocator,
request: *tk.Request,
response: *tk.Response,
database: *fr.Session,
config: *const Config,
session_token: []const u8,
csrf_token: security.Token,
maybe_user: ?User,
notice_message: []const u8,
error_message: []const u8,

pub fn middleware(children: []const tk.Route) tk.Route {
    const Middleware = struct {
        fn handle(context: *tk.Context) anyerror!void {
            var visit: Self = try .load(context);
            var injector: tk.Injector = .init(&.{.ref(&visit)}, context.injector);

            const parent_injector = context.injector;
            context.injector = &injector;
            context.error_handler = showError;

            defer {
                context.injector = parent_injector;
                context.error_handler = null;
            }

            visit.runChildren(context) catch |err| {
                return context.send(err);
            };

            if (!context.responded) {
                return context.send(error.NotFound);
            }
        }
    };

    return .{ .handler = Middleware.handle, .children = children };
}

fn load(context: *tk.Context) !Self {
    var self: Self = .{
        .io = context.server.http.io,
        .arena = context.allocator,
        .request = context.req,
        .response = context.res,
        .database = try context.injector.get(*fr.Session),
        .config = try context.injector.get(*const Config),
        .session_token = context.req.cookies().get(session_cookie_name) orelse "",
        .csrf_token = undefined,
        .maybe_user = null,
        .notice_message = "",
        .error_message = "",
    };

    // Pages differ per visitor and must not reappear from a cache after logging out.
    self.response.header("cache-control", "no-store");

    if (self.session_token.len == 0) {
        try self.renewSessionToken();
    } else {
        self.csrf_token = security.digest("csrf", self.session_token);
        self.maybe_user = try User.findBySession(self.database, &security.digest("session", self.session_token));
    }

    return self;
}

fn runChildren(self: *Self, context: *tk.Context) !void {
    const query = try self.request.query();
    const notice_name = query.get("notice") orelse "";

    if (std.meta.stringToEnum(Notice, notice_name)) |notice| {
        self.notice_message = notice.message();
    }

    if (self.request.method != .GET) {
        try self.checkCsrfToken();
    }

    try context.next();
}

fn checkCsrfToken(self: *Self) !void {
    const submitted_token = try self.field("csrf_token");

    if (submitted_token.len != self.csrf_token.len) {
        return error.Forbidden;
    }

    if (!std.crypto.timing_safe.eql(security.Token, submitted_token[0..self.csrf_token.len].*, self.csrf_token)) {
        return error.Forbidden;
    }
}

fn renewSessionToken(self: *Self) !void {
    const session_token = try security.randomToken(self.io);

    self.session_token = try self.arena.dupe(u8, &session_token);
    self.csrf_token = security.digest("csrf", self.session_token);

    try self.response.setCookie(session_cookie_name, self.session_token, .{
        .path = "/",
        .max_age = session_lifetime_seconds,
        .http_only = true,
        .secure = self.config.isHttps(),
        .same_site = .lax,
    });
}

/// The token changes on login, so a session id planted before it is worthless.
pub fn logIn(self: *Self, user_id: u32) !void {
    try self.renewSessionToken();
    try User.createSession(self.database, user_id, &security.digest("session", self.session_token), session_lifetime_seconds);
}

pub fn logOut(self: *Self) !void {
    try User.deleteSession(self.database, &security.digest("session", self.session_token));
    try self.renewSessionToken();
}

pub fn requireUser(self: *const Self) !User {
    return self.maybe_user orelse error.Unauthorized;
}

pub fn field(self: *Self, name: []const u8) ![]const u8 {
    const value = try self.rawField(name);

    if (!std.unicode.utf8ValidateSlice(value) or std.mem.indexOfScalar(u8, value, 0) != null) {
        return error.BadRequest;
    }

    return value;
}

fn rawField(self: *Self, name: []const u8) ![]const u8 {
    if (self.isMultipart()) {
        const multipart_form = self.request.multiFormData() catch return error.BadRequest;
        const entry = multipart_form.get(name) orelse return "";

        return entry.value;
    }

    const form = self.request.formData() catch return error.BadRequest;

    return form.get(name) orelse "";
}

pub fn trimmedField(self: *Self, name: []const u8) ![]const u8 {
    return std.mem.trim(u8, try self.field(name), " \t\r\n");
}

pub fn files(self: *Self, name: []const u8) ![]const []const u8 {
    if (!self.isMultipart()) {
        return &.{};
    }

    var contents: std.ArrayList([]const u8) = .empty;
    const multipart_form = self.request.multiFormData() catch return error.BadRequest;
    var entries = multipart_form.getAll(name);

    while (entries.next()) |entry| {
        try contents.append(self.arena, entry.value);
    }

    return contents.items;
}

fn isMultipart(self: *const Self) bool {
    const content_type = self.request.header("content-type") orelse return false;

    return std.ascii.startsWithIgnoreCase(content_type, "multipart/form-data");
}

pub fn render(self: *Self, comptime page: view.Page, data: anytype) !void {
    self.response.content_type = .HTML;
    self.response.body = try view.render(self.arena, page, .{
        .title = page.title,
        .username = self.username(),
        .notice_message = self.notice_message,
        .error_message = self.error_message,
        .csrf_token = self.csrfToken(),
        .page = data,
    });
}

pub fn csrfToken(self: *const Self) []const u8 {
    return &self.csrf_token;
}

fn username(self: *const Self) []const u8 {
    const user = self.maybe_user orelse return "";

    return user.username;
}

pub fn redirect(self: *Self, path: []const u8, notice: Notice) !void {
    self.redirectWithoutNotice(try std.fmt.allocPrint(self.arena, "{s}?notice={t}", .{ path, notice }));
}

pub fn redirectToPhoto(self: *Self, photo_id: u32) !void {
    self.redirectWithoutNotice(try std.fmt.allocPrint(self.arena, "/photo/{d}", .{photo_id}));
}

pub fn redirectWithoutNotice(self: *Self, location: []const u8) void {
    self.response.setStatus(.see_other);
    self.response.header("location", location);
}

fn showError(context: *tk.Context, err: anyerror) anyerror!void {
    const self = try context.injector.get(*Self);
    context.responded = true;

    switch (err) {
        error.Unauthorized => return self.redirect("/login", .login_required),
        error.NotFound, error.InvalidCharacter, error.Overflow => {
            self.response.setStatus(.not_found);
            self.error_message = "There is nothing at this address.";
        },
        error.Forbidden => {
            self.response.setStatus(.forbidden);
            self.error_message = "This form has expired or did not come from Camagru. Go back, reload the page and try again.";
        },
        error.BadRequest, error.InvalidEscapeSequence => {
            self.response.setStatus(.bad_request);
            self.error_message = "We could not read what was sent.";
        },
        else => {
            log.err("{t} {s}: {t}", .{ self.request.method, self.request.url.path, err });
            self.response.setStatus(.internal_server_error);
            self.error_message = "Something broke on our side. Please try again.";
        },
    }

    try self.render(view.failure, .{});
}
