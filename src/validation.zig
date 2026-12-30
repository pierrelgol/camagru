const std = @import("std");

pub const max_password_length = 128;
pub const max_comment_length = 500;

const alphanumeric = std.ascii.letters ++ "0123456789";

pub fn usernameProblem(username: []const u8) ?[]const u8 {
    const is_length_valid = username.len >= 3 and username.len <= 20;

    if (is_length_valid and std.mem.findNone(u8, username, alphanumeric ++ "_") == null) {
        return null;
    }

    return "Usernames have 3 to 20 letters, digits or underscores.";
}

pub fn emailProblem(email: []const u8) ?[]const u8 {
    if (isEmail(email)) {
        return null;
    }

    return "Enter a valid email address.";
}

fn isEmail(email: []const u8) bool {
    const at_index = std.mem.findScalar(u8, email, '@') orelse return false;
    const local_part = email[0..at_index];
    const domain = email[at_index + 1 ..];

    if (local_part.len == 0 or local_part.len > 64 or domain.len > 190) {
        return false;
    }

    if (std.mem.findNone(u8, local_part, alphanumeric ++ "!#$%&'*+-/=?^_`{|}~.") != null) {
        return false;
    }

    if (local_part[0] == '.' or local_part[local_part.len - 1] == '.' or std.mem.find(u8, local_part, "..") != null) {
        return false;
    }

    std.Io.net.HostName.validate(domain) catch return false;

    // A host name may lack a dot, or end with one.
    return std.mem.findScalar(u8, domain, '.') != null and domain[domain.len - 1] != '.';
}

pub fn passwordProblem(password: []const u8) ?[]const u8 {
    const is_length_valid = password.len >= 8 and password.len <= max_password_length;
    const has_lowercase = std.mem.findAny(u8, password, std.ascii.lowercase) != null;
    const has_uppercase = std.mem.findAny(u8, password, std.ascii.uppercase) != null;
    const has_digit = std.mem.findAny(u8, password, "0123456789") != null;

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
    try std.testing.expect(emailProblem("space.cat@example.org") == null);
    try std.testing.expect(emailProblem("space..cat@example.org") != null);
    try std.testing.expect(emailProblem(".cat@example.org") != null);
    try std.testing.expect(emailProblem("cat.@example.org") != null);
}

test passwordProblem {
    try std.testing.expect(passwordProblem("Launch42cat") == null);
    try std.testing.expect(passwordProblem("Lau42") != null);
    try std.testing.expect(passwordProblem("launch42cat") != null);
    try std.testing.expect(passwordProblem("LAUNCH42CAT") != null);
    try std.testing.expect(passwordProblem("LaunchTheCat") != null);
}
