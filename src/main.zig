const std = @import("std");
const tk = @import("tokamak");
const fr = @import("fridge");

const Config = @import("Config.zig");
const Mailer = @import("Mailer.zig");
const Visit = @import("Visit.zig");
const account = @import("controllers/account.zig");
const auth = @import("controllers/auth.zig");
const demo = @import("demo.zig");
const gallery = @import("controllers/gallery.zig");
const image = @import("image.zig");
const studio = @import("controllers/studio.zig");

const Pool = fr.Pool(fr.SQLite3);

// The subject forbids any log line on the server console unless something is broken.
pub const std_options: std.Options = .{ .log_level = .err };

const content_security_policy =
    "default-src 'none'; script-src 'self'; style-src 'self'; connect-src 'self'; " ++
    "img-src 'self' blob: data:; media-src 'self' blob:; " ++
    "form-action 'self'; frame-ancestors 'none'; base-uri 'none'";

const routes: []const tk.Route = &.{
    securityHeaders(&.{
        .group("/public", &.{tk.static.dir("public", .{ .index = null })}),
        .provide(Pool.getSession, &.{
            .get("/photo/:id/image", gallery.showImage),
            Visit.middleware(&.{
                .get("/?", gallery.showGallery),
                .get("/photo/:id", gallery.showPhoto),
                .post0("/photo/:id/like", gallery.toggleLike),
                .post0("/photo/:id/comments", gallery.addComment),
                .post0("/photo/:id/delete", studio.deletePhoto),
                .get("/studio", studio.showStudio),
                .post0("/studio", studio.createPhoto),
                .get("/register", auth.showRegister),
                .post0("/register", auth.register),
                .get("/confirm", auth.confirm),
                .get("/login", auth.showLogin),
                .post0("/login", auth.login),
                .post0("/logout", auth.logout),
                .get("/forgot", auth.showForgot),
                .post0("/forgot", auth.forgot),
                .get("/reset", auth.showReset),
                .post0("/reset", auth.reset),
                .get("/account", account.showAccount),
                .post0("/account", account.updateProfile),
                .post0("/account/notifications", account.updateNotifications),
            }),
        }),
    }),
};

fn securityHeaders(children: []const tk.Route) tk.Route {
    const Middleware = struct {
        fn handle(context: *tk.Context) anyerror!void {
            context.res.header("content-security-policy", content_security_policy);
            context.res.header("x-content-type-options", "nosniff");
            context.res.header("x-frame-options", "DENY");
            context.res.header("referrer-policy", "same-origin");

            context.next() catch |err| switch (err) {
                // Tokamak's static handler fails on a directory, and its router on an id that is not a number.
                error.IsDir, error.InvalidCharacter, error.Overflow => return error.NotFound,
                else => return err,
            };
        }
    };

    return .{ .handler = Middleware.handle, .children = children };
}

pub fn main(init: std.process.Init) !void {
    image.silenceLibraryWarnings();

    const config: Config = try .fromEnvironment(init.arena.allocator(), init.environ_map);
    const mailer: Mailer = .{ .io = init.io, .config = &config };

    var pool: Pool = try .init(init.io, init.gpa, .{ .max_count = 8 }, .{ .filename = config.database_path });

    // No pool.deinit(): it crashes on a connection that failed to open, and the pool lives as long as the process.
    try createSchema(init.gpa, &pool);

    if (config.has_demo_members) {
        try addDemoMembers(init, &pool);
    }

    var injector: tk.Injector = .init(&.{ .ref(&config), .ref(&mailer), .ref(&pool) }, null);

    var server: tk.Server = try .init(init.io, init.gpa, routes, .{
        .injector = &injector,
        .listen = .{ .hostname = config.listen_host, .port = config.listen_port },
        // Each connection can reserve a whole upload before sending it, so their number bounds the memory.
        .workers = .{ .large_buffer_size = 64 * 1024, .max_conn = 100 },
        .request = .{
            .max_body_size = studio.max_upload_size,
            .buffer_size = 16 * 1024,
            .max_form_count = 16,
            .max_multiform_count = 32,
            .max_header_count = 64,
        },
        .timeout = .{ .request = 30, .keepalive = 30 },
    });
    defer server.deinit();

    try server.start();
}

fn createSchema(gpa: std.mem.Allocator, pool: *Pool) !void {
    var database = try pool.getSession(gpa);
    defer database.deinit();

    try database.conn.execAll(@embedFile("schema.sql"));
}

fn addDemoMembers(init: std.process.Init, pool: *Pool) !void {
    var database = try pool.getSession(init.gpa);
    defer database.deinit();

    var arena_state: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena_state.deinit();

    try demo.fillEmptyGallery(init.io, arena_state.allocator(), &database);
}

test {
    _ = demo;
    _ = @import("gif.zig");
    _ = @import("image.zig");
    _ = @import("validation.zig");
    _ = @import("view.zig");
}
