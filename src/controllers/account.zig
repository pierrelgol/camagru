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

const taken_message = "That username or email address is already in use.";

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
        return visit.refuse(problem, showAccount);
    }

    if (new_password.len > 0) {
        if (validation.passwordProblem(new_password)) |problem| {
            return visit.refuse(problem, showAccount);
        }
    }

    if (!try security.isAttemptAllowed(database, "account", user.username, 10)) {
        return visit.refuse("Too many attempts. Please wait 15 minutes.", showAccount);
    }

    if (current_password.len > validation.max_password_length or
        !try security.isPasswordCorrect(visit.arena, visit.io, user.password_hash, current_password))
    {
        return visit.refuse("Your current password is wrong.", showAccount);
    }

    if (try User.isTakenByAnother(database, user.id, username, email)) {
        return visit.refuse(taken_message, showAccount);
    }

    if (new_password.len > 0) {
        try MailToken.deleteAll(database, user.id);
    }

    const is_email_changed = !std.mem.eql(u8, email, user.email);

    if (is_email_changed) {
        auth.sendConfirmation(database, visit, mailer, user.id, username, email) catch |err| {
            log.err("confirmation mail not sent: {t}", .{err});

            return visit.refuse("We could not send an email to that address. Nothing was changed.", showAccount);
        };
    }

    if (!try User.rename(database, user.id, username)) {
        return visit.refuse(taken_message, showAccount);
    }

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
