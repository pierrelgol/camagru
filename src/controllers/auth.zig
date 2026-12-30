const std = @import("std");
const fr = @import("fridge");

const MailToken = @import("../models/MailToken.zig");
const Mailer = @import("../Mailer.zig");
const User = @import("../models/User.zig");
const Visit = @import("../Visit.zig");
const account = @import("account.zig");
const security = @import("../security.zig");
const validation = @import("../validation.zig");
const view = @import("../view.zig");

const log = std.log.scoped(.camagru);

const expired_link_message = "This link has expired or was already used. Please ask for a new one.";

pub fn showRegister(visit: *Visit) !void {
    try visit.render(view.register, .{
        .csrf_token = visit.csrfToken(),
        .username = try visit.trimmedField("username"),
        .email = try visit.trimmedField("email"),
    });
}

pub fn register(database: *fr.Session, visit: *Visit, mailer: *const Mailer) !void {
    const username = try visit.trimmedField("username");
    const email = try visit.trimmedField("email");
    const password = try visit.field("password");

    const maybe_problem = validation.usernameProblem(username) orelse
        validation.emailProblem(email) orelse
        validation.passwordProblem(password);

    if (maybe_problem) |problem| {
        return visit.refuse(problem, showRegister);
    }

    const password_hash = try security.hashPassword(visit.arena, visit.io, password);

    const user_id = try User.create(database, username, email, password_hash) orelse {
        return visit.refuse("That username or email address is already in use.", showRegister);
    };

    sendConfirmation(database, visit, mailer, user_id, username, email) catch |err| {
        log.err("confirmation mail not sent: {t}", .{err});
        try database.delete(User, user_id);

        return visit.refuse("We could not send an email to that address. Please try again later.", showRegister);
    };

    try visit.redirect("/login", "registered");
}

pub fn sendConfirmation(database: *fr.Session, visit: *Visit, mailer: *const Mailer, user_id: u32, username: []const u8, email: []const u8) !void {
    const token = try MailToken.create(database, visit.io, .confirm_email, user_id, email);

    try mailer.send(.{
        .recipient = email,
        .subject = "Confirm your email address",
        .greeting_name = username,
        .text = "Open this link within an hour to confirm your email address:",
        .link_path = try std.fmt.allocPrint(visit.arena, "/confirm?token={s}", .{&token}),
    });
}

pub fn confirm(database: *fr.Session, visit: *Visit) !void {
    const mail_token = try MailToken.consume(database, .confirm_email, try queryToken(visit)) orelse {
        return visit.refuse(expired_link_message, showAccountOrLogin);
    };

    if (!try User.confirmEmail(database, mail_token.user_id, mail_token.email)) {
        return visit.refuse("That email address is already in use.", showAccountOrLogin);
    }

    // A reset link sent to the previous address must not give the account back to whoever reads that mailbox.
    try MailToken.deleteAll(database, mail_token.user_id);

    if (visit.maybe_user) |user| {
        if (user.id == mail_token.user_id) {
            return visit.redirect("/account", "confirmed");
        }
    }

    try visit.redirect("/login", "confirmed");
}

fn showAccountOrLogin(visit: *Visit) !void {
    if (visit.maybe_user != null) {
        return account.showAccount(visit);
    }

    try showLogin(visit);
}

fn queryToken(visit: *Visit) ![]const u8 {
    const query = try visit.request.query();

    return query.get("token") orelse "";
}

pub fn showLogin(visit: *Visit) !void {
    try visit.render(view.login, .{
        .csrf_token = visit.csrfToken(),
        .username = try visit.trimmedField("username"),
    });
}

pub fn login(database: *fr.Session, visit: *Visit, mailer: *const Mailer) !void {
    const username = try visit.trimmedField("username");
    const password = try visit.field("password");
    const wrong_credentials_message = "Wrong username or password.";

    if (validation.usernameProblem(username) != null or password.len > validation.max_password_length) {
        return visit.refuse(wrong_credentials_message, showLogin);
    }

    if (!try security.isAttemptAllowed(database, "login", username, 10)) {
        return visit.refuse("Too many attempts. Please wait 15 minutes.", showLogin);
    }

    var maybe_password_hash: ?[]const u8 = null;
    const maybe_user = try User.findByUsername(database, username);

    if (maybe_user) |found_user| {
        maybe_password_hash = found_user.password_hash;
    }

    if (!try security.isPasswordCorrect(visit.arena, visit.io, maybe_password_hash, password)) {
        return visit.refuse(wrong_credentials_message, showLogin);
    }

    const user = maybe_user orelse unreachable;

    if (!user.is_confirmed) {
        visit.error_message = "Confirm your email address first. We just sent you a new link.";

        sendConfirmation(database, visit, mailer, user.id, user.username, user.email) catch |err| {
            log.err("confirmation mail not sent: {t}", .{err});
            visit.error_message = "Confirm your email address first. We could not send you a new link, please try again later.";
        };

        return showLogin(visit);
    }

    try security.forgetAttempts(database, "login", username);
    try visit.logIn(user.id);
    visit.redirectWithoutNotice("/studio");
}

pub fn logout(visit: *Visit) !void {
    try visit.logOut();
    try visit.redirect("/", "logged_out");
}

pub fn showForgot(visit: *Visit) !void {
    try visit.render(view.forgot, .{ .csrf_token = visit.csrfToken() });
}

pub fn forgot(database: *fr.Session, visit: *Visit, mailer: *const Mailer) !void {
    const email = try visit.trimmedField("email");

    if (validation.emailProblem(email)) |problem| {
        return visit.refuse(problem, showForgot);
    }

    if (try database.query(User).findBy("email", email)) |user| {
        if (try security.isAttemptAllowed(database, "forgot", user.username, 3)) {
            const token = try MailToken.create(database, visit.io, .reset_password, user.id, user.email);

            mailer.send(.{
                .recipient = user.email,
                .subject = "Reset your password",
                .greeting_name = user.username,
                .text = "Open this link within an hour to choose a new password. If you did not ask for it, ignore this email.",
                .link_path = try std.fmt.allocPrint(visit.arena, "/reset?token={s}", .{&token}),
            }) catch |err| {
                // Telling the visitor would reveal that the address has an account.
                log.err("reset mail not sent: {t}", .{err});
            };
        }
    }

    try visit.redirect("/login", "reset_sent");
}

pub fn showReset(visit: *Visit) !void {
    try renderReset(visit, try queryToken(visit));
}

fn renderReset(visit: *Visit, token: []const u8) !void {
    try visit.render(view.reset, .{ .csrf_token = visit.csrfToken(), .token = token });
}

pub fn reset(database: *fr.Session, visit: *Visit) !void {
    const token = try visit.field("token");
    const password = try visit.field("password");

    if (validation.passwordProblem(password)) |problem| {
        visit.error_message = problem;
        return renderReset(visit, token);
    }

    const mail_token = try MailToken.consume(database, .reset_password, token) orelse {
        return visit.refuse(expired_link_message, showForgot);
    };

    const password_hash = try security.hashPassword(visit.arena, visit.io, password);
    try database.update(User, mail_token.user_id, .{ .password_hash = password_hash });
    try User.deleteAllSessions(database, mail_token.user_id);
    try MailToken.deleteAll(database, mail_token.user_id);

    // Opening the link proved who owns the address.
    _ = try User.confirmEmail(database, mail_token.user_id, mail_token.email);

    const user = try database.query(User).findBy("id", mail_token.user_id) orelse return error.NotFound;
    try security.forgetAttempts(database, "login", user.username);

    try visit.redirect("/login", "password_reset");
}
