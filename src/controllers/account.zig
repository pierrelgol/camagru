const std = @import("std");
const fr = @import("fridge");

const MailToken = @import("../models/MailToken.zig");
const Mailer = @import("../Mailer.zig");
const User = @import("../models/User.zig");
const Visit = @import("../Visit.zig");
const auth = @import("auth.zig");
const security = @import("../security.zig");
const validation = @import("../validation.zig");
const view = @import("../view.zig");

const log = std.log.scoped(.camagru);

pub fn showAccount(visit: *Visit) !void {
    const user = try visit.requireUser();

    try visit.render(view.account, .{
        .csrf_token = visit.csrfToken(),
        .username = user.username,
        .email = user.email,
        .notify_comments = user.notify_comments,
    });
}

pub fn updateProfile(database: *fr.Session, visit: *Visit, mailer: *const Mailer) !void {
    const user = try visit.requireUser();
    const username = try visit.trimmedField("username");
    const email = try visit.trimmedField("email");
    const new_password = try visit.field("new_password");
    const current_password = try visit.field("current_password");

    if (validation.usernameProblem(username) orelse validation.emailProblem(email)) |problem| {
        visit.error_message = problem;
        return showAccount(visit);
    }

    if (new_password.len > 0) {
        if (validation.passwordProblem(new_password)) |problem| {
            visit.error_message = problem;
            return showAccount(visit);
        }
    }

    if (!try security.isAttemptAllowed(database, "account", user.username, 10)) {
        visit.error_message = "Too many attempts. Please wait 15 minutes.";
        return showAccount(visit);
    }

    if (current_password.len > validation.max_password_length or
        !try security.isPasswordCorrect(visit.arena, visit.io, user.password_hash, current_password))
    {
        visit.error_message = "Your current password is wrong.";
        return showAccount(visit);
    }

    if (try User.isTakenByAnother(database, user.id, username, email)) {
        visit.error_message = "That username or email address is already in use.";
        return showAccount(visit);
    }

    if (new_password.len > 0) {
        try MailToken.deleteAll(database, user.id);
    }

    const is_email_changed = !std.ascii.eqlIgnoreCase(email, user.email);

    if (is_email_changed) {
        auth.sendConfirmation(database, visit, mailer, user.id, username, email) catch |err| {
            log.err("confirmation mail not sent: {t}", .{err});

            visit.error_message = "We could not send an email to that address. Nothing was changed.";
            return showAccount(visit);
        };
    }

    try database.update(User, user.id, .{ .username = username });

    if (new_password.len > 0) {
        const password_hash = try security.hashPassword(visit.arena, visit.io, new_password);
        try database.update(User, user.id, .{ .password_hash = password_hash });

        // Whoever knew the old password is logged out everywhere; this visitor gets a fresh session.
        try User.deleteAllSessions(database, user.id);
        try visit.logIn(user.id);
    }

    if (is_email_changed) {
        return visit.redirect("/account", "email_pending");
    }

    try visit.redirect("/account", "profile_saved");
}

pub fn updateNotifications(database: *fr.Session, visit: *Visit) !void {
    const user = try visit.requireUser();
    const choice = try visit.field("notify_comments");

    try User.setNotifyComments(database, user.id, std.mem.eql(u8, choice, "on"));
    try visit.redirect("/account", "notifications_saved");
}
