const std = @import("std");

pub const max_password_length = 128;
pub const max_comment_length = 500;

const email_local_symbols = "!#$%&'*+-/=?^_`{|}~.";

pub fn usernameProblem(username: []const u8) ?[]const u8 {
    const problem = "Usernames have 3 to 20 letters, digits or underscores.";

    if (username.len < 3 or username.len > 20) {
        return problem;
    }

    for (username) |character| {
        if (!std.ascii.isAlphanumeric(character) and character != '_') {
            return problem;
        }
    }

    return null;
}

pub fn emailProblem(email: []const u8) ?[]const u8 {
    if (isEmail(email)) {
        return null;
    }

    return "Enter a valid email address.";
}

fn isEmail(email: []const u8) bool {
    const at_index = std.mem.indexOfScalar(u8, email, '@') orelse return false;
    const local_part = email[0..at_index];
    const domain = email[at_index + 1 ..];

    if (local_part.len == 0 or local_part.len > 64 or domain.len > 190) {
        return false;
    }

    for (local_part) |character| {
        if (!std.ascii.isAlphanumeric(character) and std.mem.indexOfScalar(u8, email_local_symbols, character) == null) {
            return false;
        }
    }

    var label_count: usize = 0;
    var labels = std.mem.splitScalar(u8, domain, '.');

    while (labels.next()) |label| {
        if (!isDomainLabel(label)) {
            return false;
        }

        label_count += 1;
    }

    return label_count >= 2;
}

fn isDomainLabel(label: []const u8) bool {
    if (label.len == 0 or label.len > 63 or label[0] == '-' or label[label.len - 1] == '-') {
        return false;
    }

    for (label) |character| {
        if (!std.ascii.isAlphanumeric(character) and character != '-') {
            return false;
        }
    }

    return true;
}

pub fn passwordProblem(password: []const u8) ?[]const u8 {
    var has_lowercase = false;
    var has_uppercase = false;
    var has_digit = false;

    for (password) |character| {
        has_lowercase = has_lowercase or std.ascii.isLower(character);
        has_uppercase = has_uppercase or std.ascii.isUpper(character);
        has_digit = has_digit or std.ascii.isDigit(character);
    }

    const is_length_valid = password.len >= 8 and password.len <= max_password_length;

    if (is_length_valid and has_lowercase and has_uppercase and has_digit) {
        return null;
    }

    return "Passwords need 8 to 128 characters with a lowercase letter, an uppercase letter and a digit.";
}

test usernameProblem {
    try std.testing.expect(usernameProblem("space_cat42") == null);
    try std.testing.expect(usernameProblem("ab") != null);
    try std.testing.expect(usernameProblem("abcdefghijklmnopqrstu") != null);
    try std.testing.expect(usernameProblem("<b>cat</b>") != null);
}

test emailProblem {
    try std.testing.expect(emailProblem("cat+launch@mail.example.org") == null);
    try std.testing.expect(emailProblem("cat@localhost") != null);
    try std.testing.expect(emailProblem("cat@@example.org") != null);
    try std.testing.expect(emailProblem("cat@example..org") != null);
    try std.testing.expect(emailProblem("cat@example.org\r\nBcc: x@example.org") != null);
    try std.testing.expect(emailProblem("a b@example.org") != null);
}

test passwordProblem {
    try std.testing.expect(passwordProblem("Launch42cat") == null);
    try std.testing.expect(passwordProblem("Lau42") != null);
    try std.testing.expect(passwordProblem("launch42cat") != null);
    try std.testing.expect(passwordProblem("LAUNCH42CAT") != null);
    try std.testing.expect(passwordProblem("LaunchTheCat") != null);
}
