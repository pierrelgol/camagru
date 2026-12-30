const std = @import("std");

const Photo = @import("models/Photo.zig");
const TestSite = @import("TestSite.zig");
const User = @import("models/User.zig");

pub const std_options: std.Options = .{ .log_level = .err };

// One server for the whole file: a crash caused by any request fails every later test.
var site: TestSite = undefined;

const picture = "\xff\xd8\xff\xd9";

fn createPhoto(user_id: u32) !u32 {
    try Photo.create(&site.database, user_id, .{ .mime = "image/jpeg", .bytes = picture });

    return @intCast(try site.database.conn.lastInsertRowId());
}

fn format(comptime template: []const u8, arguments: anytype) ![]const u8 {
    return std.fmt.allocPrint(site.arena_state.allocator(), template, arguments);
}

test "start the server" {
    try site.start();
}

test "GET / on an empty gallery" {
    try site.browse(
        \\await open('/');
        \\includes(await read('document.body.textContent'), 'No photos here yet');
        \\check(await count('header') === 1 && await count('main') === 1 && await count('footer') === 1, 'a header, a main section and a footer');
        \\check(await count('nav a[href="/login"]') === 1, 'a log in link');
        \\const gallery = await get('/');
        \\includes(gallery.policy, "script-src 'self'");
        \\check(gallery.nosniff === 'nosniff', 'nosniff header');
    );
}

test "GET / paginates newest first" {
    const author_id = try site.createUser("paginator");

    for (0..Photo.page_size * 2) |_| {
        _ = try createPhoto(author_id);
    }

    try site.browse(
        \\await open('/');
        \\const first = await get('/');
        \\check(first.html.split('class="card"').length - 1 === 6, '6 photos on the first page');
        \\const next = first.html.match(/href="(\/\?before=\d+)"/)[1];
        \\const second = await get(next);
        \\check(second.html.split('class="card"').length - 1 === 6, '6 photos on the second page');
        \\const ids = html => [...html.matchAll(/id="like-(\d+)"/g)].map(match => Number(match[1]));
        \\const all = ids(first.html).concat(ids(second.html));
        \\check(all.every((id, index) => index === 0 || id < all[index - 1]), 'newest first without duplicates: ' + all);
        \\page.waitForScript("document.querySelectorAll('.card').length >= 12");
    );
}

test "GET / rejects a malformed page" {
    try site.browse(
        \\await open('/');
        \\for (const before of ['x', '-1', '4294967296', '%00']) {
        \\  check((await get('/?before=' + before)).status === 404, '404 for before=' + before);
        \\}
        \\check((await get('/?notice=%zz')).status === 400, '400 for a malformed query');
        \\check((await get('/?before=0')).status === 200, 'an empty page before the first photo');
        \\check((await get('/?notice=%3Cscript%3E')).flash === '', 'unknown notices are ignored');
    );
}

test "GET /public/*" {
    try site.browse(
        \\await open('/');
        \\check((await get('/public/style.css')).type.startsWith('text/css'), 'the style sheet');
        \\check((await get('/public/app.js')).status === 200, 'the script');
        \\for (const path of ['/public', '/public/', '/public/stickers', '/public/nope.css', '/public/..%2fsrc/main.zig']) {
        \\  check((await get(path)).status === 404, '404 for ' + path);
        \\}
    );
}

test "GET /register, POST /register, GET /confirm" {
    try site.browse(
        \\await open('/register');
        \\page.fill('#username', 'newcomer');
        \\page.fill('#email', 'newcomer@example.org');
        \\page.fill('#password', 'Launch42cat');
        \\page.click('.panel button');
        \\includes(await flash(), 'Open the link we just emailed you');
        \\includes(await location(), '/login');
        \\
        \\const early = await post('/login', { username: 'newcomer', password: 'Launch42cat' });
        \\includes(early.flash, 'Confirm your email address first');
    );

    const link_path = try site.latestMailedPath("newcomer@example.org");
    try site.browse(try format(
        \\await open('{s}');
        \\includes(await flash(), 'Your email address is confirmed');
        \\await open('{s}');
        \\includes(await flash(), 'expired or was already used');
        \\page.fill('#username', 'newcomer');
        \\page.fill('#password', 'Launch42cat');
        \\page.click('.panel button');
        \\check(await location() === '/studio', 'logged in');
    , .{ link_path, link_path }));
}

test "POST /register refuses invalid or taken details" {
    _ = try site.createUser("occupied");

    try site.browse(
        \\await open('/register');
        \\const refuse = async (fields, message) => {
        \\  const response = await post('/register', Object.assign({ username: 'valid_name', email: 'valid@example.org', password: 'Launch42cat' }, fields));
        \\  includes(response.flash, message);
        \\  check(response.location === '/register', 'back on the form');
        \\  return response;
        \\};
        \\await refuse({ username: 'ab' }, 'Usernames have');
        \\const echoed = await refuse({ username: '"><script>1</script>' }, 'Usernames have');
        \\check(!echoed.html.includes('"><script>1'), 'the refused username is escaped');
        \\await refuse({ email: 'nope' }, 'valid email');
        \\await refuse({ email: 'a@example.org\r\nBcc: b@example.org' }, 'valid email');
        \\await refuse({ password: 'short' }, 'Passwords need');
        \\await refuse({ password: 'nouppercase42' }, 'Passwords need');
        \\await refuse({ username: 'OCCUPIED' }, 'already in use');
        \\await refuse({ email: 'Occupied@example.org' }, 'already in use');
        \\check((await get('/confirm')).flash.includes('expired'), 'a missing token is refused');
    );
}

test "GET /login, POST /login" {
    _ = try site.createUser("member");

    try site.browse(
        \\await open('/login');
        \\includes((await post('/login', { username: 'member', password: 'Wrong42cat' })).flash, 'Wrong username or password');
        \\includes((await post('/login', { username: 'nobody', password: 'Launch42cat' })).flash, 'Wrong username or password');
        \\includes((await post('/login', { username: "' OR 1=1 --", password: 'x' })).flash, 'Wrong username or password');
        \\includes((await post('/login', {})).flash, 'Wrong username or password');
        \\page.fill('#username', 'member');
        \\page.fill('#password', 'Launch42cat');
        \\page.click('.panel button');
        \\check(await location() === '/studio', 'the studio after logging in');
    );
}

test "POST /login slows down password guessing" {
    _ = try site.createUser("target");

    try site.browse(
        \\await open('/login');
        \\let last;
        \\for (let attempt = 0; attempt < 11; attempt += 1) {
        \\  last = await post('/login', { username: 'target', password: 'Wrong42cat' + attempt });
        \\}
        \\includes(last.flash, 'Too many attempts');
        \\await post('/forgot', { email: 'target@example.org' });
    );

    try site.browse(try format(
        \\await open('{s}');
        \\page.fill('#password', 'Changed42cat');
        \\page.click('.panel button');
        \\check((await post('/login', {{ username: 'target', password: 'Changed42cat' }})).location === '/studio', 'a reset lifts the lockout');
    , .{try site.latestMailedPath("target@example.org")}));
}

test "POST /logout" {
    _ = try site.createUser("leaver");

    try site.browseAs("leaver",
        \\await open('/account');
        \\page.click('nav button');
        \\includes(await flash(), 'You are logged out');
        \\await open('/account');
        \\includes(await location(), '/login');
    );
}

test "GET /forgot, POST /forgot, GET /reset, POST /reset" {
    _ = try site.createUser("forgetful");

    try site.browse(
        \\await open('/forgot');
        \\includes((await post('/forgot', { email: 'nope' })).flash, 'valid email');
        \\const unknown = await post('/forgot', { email: 'nobody@example.org' });
        \\page.fill('#email', 'forgetful@example.org');
        \\page.click('.panel button');
        \\check(await flash() === unknown.flash, 'the same answer whether or not the account exists');
    );

    try std.testing.expectEqual(0, try site.countMails("nobody@example.org"));

    try site.browse(try format(
        \\await open('{s}');
        \\const token = await read("document.querySelector('.panel [name=token]').value");
        \\includes((await post('/reset', {{ token, password: 'weak' }})).flash, 'Passwords need');
        \\page.fill('#password', 'Changed42cat');
        \\page.click('.panel button');
        \\includes(await flash(), 'Your password is changed');
        \\includes((await post('/reset', {{ token, password: 'Again42cat' }})).flash, 'expired or was already used');
        \\includes((await post('/login', {{ username: 'forgetful', password: 'Launch42cat' }})).flash, 'Wrong username');
        \\check((await post('/login', {{ username: 'forgetful', password: 'Changed42cat' }})).location === '/studio', 'the new password works');
    , .{try site.latestMailedPath("forgetful@example.org")}));
}

test "GET /account, POST /account" {
    _ = try site.createUser("renamed");
    _ = try site.createUser("neighbour");

    try site.browseAs("renamed",
        \\await open('/account');
        \\const save = fields => post('/account', Object.assign({ username: 'renamed', email: 'renamed@example.org', new_password: '', current_password: 'Launch42cat' }, fields));
        \\includes((await save({ current_password: 'Wrong42cat' })).flash, 'current password is wrong');
        \\includes((await save({ username: 'neighbour' })).flash, 'already in use');
        \\includes((await save({ email: 'neighbour@example.org' })).flash, 'already in use');
        \\includes((await save({ new_password: 'weak' })).flash, 'Passwords need');
        \\includes((await save({ username: 'x' })).flash, 'Usernames have');
        \\page.fill('#username', 'renamed2');
        \\page.fill('#email', 'moved@example.org');
        \\page.fill('#current_password', 'Launch42cat');
        \\page.click('.panel button');
        \\includes(await flash(), 'once you open the link');
        \\check(await read("document.getElementById('username').value") === 'renamed2', 'the new username');
        \\check(await read("document.getElementById('email').value") === 'renamed@example.org', 'the old address until it is confirmed');
    );

    try site.browseAs("renamed2", try format(
        \\await open('{s}');
        \\includes(await flash(), 'confirmed');
        \\check(await read("document.getElementById('email').value") === 'moved@example.org', 'the new address');
        \\await open('{s}');
        \\includes(await flash(), 'expired or was already used');
        \\check(await count('form[action="/account"]') === 1, 'a used link leaves a member on the account page');
        \\const changed = await post('/account', {{ username: 'renamed2', email: 'moved@example.org', new_password: 'Changed42cat', current_password: 'Launch42cat' }});
        \\includes(changed.flash, 'Your account is updated');
        \\check((await get('/account')).location === '/account', 'still logged in here');
        \\await open('/account');
        \\includes((await post('/account', {{ username: 'renamed2', email: 'Moved@example.org', new_password: '', current_password: 'Changed42cat' }})).flash, 'once you open the link');
    , .{ try site.latestMailedPath("moved@example.org"), try site.latestMailedPath("moved@example.org") }));

    const user = try User.findByUsername(&site.database, "renamed2") orelse return error.UserNotRenamed;
    try std.testing.expect(!std.mem.eql(u8, user.password_hash, site.password_hash));

    // Two requests can both pass the first check, so the write itself must refuse what is taken.
    try std.testing.expect(!try User.rename(&site.database, user.id, "Neighbour"));
    try std.testing.expect(!try User.confirmEmail(&site.database, user.id, "Neighbour@example.org"));
}

test "pages for members send visitors to the login page" {
    try site.browse(
        \\await open('/');
        \\for (const path of ['/studio', '/account']) {
        \\  const response = await get(path);
        \\  check(response.location === '/login?notice=login_required', path + ' redirects');
        \\  includes(response.flash, 'Please log in first');
        \\}
        \\for (const path of ['/studio', '/account', '/account/notifications', '/photo/1/like', '/photo/1/comments', '/photo/1/delete']) {
        \\  check((await post(path, {})).location === '/login?notice=login_required', 'POST ' + path + ' redirects');
        \\}
    );
}

test "GET /studio, POST /studio, GET /photo/:id/image" {
    _ = try site.createUser("shooter");

    try site.browseAs("shooter",
        \\await open('/studio');
        \\check(await read("document.getElementById('take-photo').disabled") === 'true', 'no capture before a sticker is chosen');
        \\includes((await get('/studio')).html, 'id="take-photo" disabled');
        \\check(await count('.sticker input') === 8, '8 stickers');
        \\page.setChecked('.sticker input[value=crown]');
        \\check(await read("document.getElementById('overlay').hidden") === 'false', 'a live preview of the sticker');
        \\
        \\const photo = await capture({ sticker: 'cat', x: '50', y: '50', scale: '50' }, 1);
        \\includes(photo.flash, 'Your photo is in the gallery');
        \\const jpeg = await firstBytes(photo.photoPath + '/image');
        \\check(jpeg.type === 'image/jpeg' && jpeg.start[0] === 0xff && jpeg.start[1] === 0xd8, 'a JPEG: ' + JSON.stringify(jpeg));
        \\
        \\check(/\/image\?v=\d{10}"/.test((await get('/studio')).html), 'an image address that a new database does not reuse');
        \\
        \\const animation = await capture({ sticker: 'cat', x: '50', y: '50', scale: '50' }, 3);
        \\check(animation.photoCount === 2, 'both photos in the side section');
        \\const gif = await firstBytes(animation.photoPath + '/image');
        \\check(gif.type === 'image/gif' && String.fromCharCode(...gif.start) === 'GIF89a', 'a GIF: ' + JSON.stringify(gif));
        \\
        \\for (const [x, y, scale] of [['0', '0', '100'], ['100', '100', '10'], ['0', '100', '100']]) {
        \\  check((await capture({ sticker: 'frame', x, y, scale }, 1)).status === 200, 'a sticker over the edge');
        \\}
        \\for (const id of ['999999', 'x', '99999999999']) {
        \\  check((await get('/photo/' + id + '/image')).status === 404, '404 for image ' + id);
        \\}
    );
}

test "POST /studio refuses bad captures" {
    _ = try site.createUser("intruder");

    try site.browseAs("intruder",
        \\await open('/studio');
        \\const good = { sticker: 'cat', x: '50', y: '50', scale: '50' };
        \\includes((await capture(Object.assign({}, good, { sticker: '' }), 1)).flash, 'Pick a sticker first');
        \\includes((await capture(Object.assign({}, good, { sticker: '../icon' }), 1)).flash, 'Pick a sticker first');
        \\includes((await capture(good, 0)).flash, 'Take a picture or choose an image first');
        \\includes((await capture(good, 13)).flash, 'Take a picture or choose an image first');
        \\includes((await capture(good, 1, '<?php phpinfo();')).flash, 'PNG or JPEG');
        \\includes((await capture(good, 1, '%PDF-1.7')).flash, 'PNG or JPEG');
        \\for (const wrong of [{ x: '101' }, { y: '-1' }, { scale: '9' }, { scale: '256' }, { x: '' }, { x: '5e1' }]) {
        \\  check((await capture(Object.assign({}, good, wrong), 1)).status === 400, '400 for ' + JSON.stringify(wrong));
        \\}
        \\check((await capture(Object.assign({ csrf_token: 'x' }, good), 1)).status === 403, '403 without a CSRF token');
        \\await open('/studio');
        \\check(await count('#strip li') === 0, 'nothing was saved');
    );
}

test "visitors can read a photo page but not like or comment" {
    const author_id = try site.createUser("public_author");
    const photo_id = try createPhoto(author_id);
    try Photo.addComment(&site.database, author_id, photo_id, "readable by all");

    try site.browse(try format(
        \\await open('/photo/{d}');
        \\includes(await read("document.querySelector('.comment-body').textContent"), 'readable by all');
        \\check(await count('.comments form') === 0, 'no comment form');
        \\check(await count('.comments a[href="/login"]') === 1, 'a link to log in instead');
        \\check(await count('.like[formaction]') === 0, 'no like button');
    , .{photo_id}));
}

test "every page has a one-click logout button for members" {
    const photo_id = try createPhoto(try site.createUser("everywhere"));

    try site.browseAs("everywhere", try format(
        \\for (const path of ['/', '/photo/{d}', '/studio', '/account', '/login', '/register', '/forgot', '/reset', '/nope']) {{
        \\  includes((await get(path)).html, 'formaction="/logout"');
        \\}}
        \\await open('/');
        \\check((await get('/')).html.includes('name="viewport" content="width=device-width'), 'pages scale to phones');
    , .{photo_id}));
}

test "bonus: share links carry the address of the photo" {
    const photo_id = try createPhoto(try site.createUser("shared"));

    try site.browse(try format(
        \\await open('/photo/{d}');
        \\const address = encodeURIComponent(SITE + '/photo/{d}');
        \\const links = JSON.parse(await read("JSON.stringify(Array.from(document.querySelectorAll('.share a'), link => link.getAttribute('href')))"));
        \\check(links.length === 4, '4 networks');
        \\for (const start of ['https://twitter.com/intent/tweet?url=', 'https://www.facebook.com/sharer/sharer.php?u=', 'https://www.pinterest.com/pin/create/button/?url=', 'https://wa.me/?text=']) {{
        \\  check(links.some(link => link.startsWith(start + address)), start + ' in ' + links);
        \\}}
    , .{ photo_id, photo_id }));
}

test "bonus: live preview follows the sticker, the sliders and the mouse" {
    _ = try site.createUser("previewer");

    try site.browseAs("previewer",
        \\await openStudioWithCamera();
        \\const preview = async () => JSON.parse(await read("(() => { const o = document.getElementById('overlay'); return JSON.stringify([o.hidden, o.getAttribute('src'), o.style.left, o.style.top, o.style.width]); })()"));
        \\const isCaptureDisabled = () => read("document.getElementById('take-photo').disabled && document.getElementById('take-gif').disabled");
        \\check((await preview())[0] === true, 'no preview before a sticker is chosen');
        \\check(await isCaptureDisabled() === 'true', 'no capture before a sticker is chosen');
        \\page.click('.sticker input[value=sunglasses]');
        \\check(JSON.stringify(await preview()) === JSON.stringify([false, '/public/stickers/sunglasses.png', '50%', '50%', '35%']), 'the sticker at its own size: ' + await preview());
        \\check(await read("document.getElementById('take-photo').disabled || document.getElementById('take-gif').disabled") === 'false', 'both captures enabled');
        \\await read("(() => { const s = document.getElementById('scale'); s.value = 80; s.dispatchEvent(new Event('input', { bubbles: true })); })()");
        \\check((await preview())[4] === '80%', 'the size slider resizes the sticker');
        \\await read(`(() => {
        \\  document.getElementById('stage').getBoundingClientRect = () => ({ left: 100, top: 100, width: 400, height: 300 });
        \\  document.getElementById('overlay').dispatchEvent(new MouseEvent('mousedown', { clientX: 320, clientY: 235, bubbles: true, cancelable: true }));
        \\  document.dispatchEvent(new MouseEvent('mousemove', { clientX: 220, clientY: 310 }));
        \\  document.dispatchEvent(new MouseEvent('mouseup'));
        \\  document.dispatchEvent(new MouseEvent('mousemove', { clientX: 500, clientY: 100 }));
        \\})()`);
        \\check((await preview()).slice(2, 4).join() === '25%,75%', 'the sticker follows the mouse until released: ' + await preview());
        \\check(await read("document.getElementById('x').value + ',' + document.getElementById('y').value") === '25,75', 'the server gets the same position');
    );
}

test "bonus: photos, GIFs and deletions update the studio without reloading it" {
    _ = try site.createUser("no_reload");

    try site.browseAs("no_reload",
        \\await openStudioWithCamera();
        \\await read("window.isSamePage = true");
        \\const waitForPhotos = async number => {
        \\  page.waitForScript("document.querySelectorAll('#strip li').length === " + number);
        \\  check(await read('window.isSamePage') === 'true', 'no page load');
        \\  page.waitForScript("!document.getElementById('take-photo').disabled");
        \\};
        \\const newest = async () => (await firstBytes(await read("document.querySelector('#strip li a').getAttribute('href')") + '/image')).type;
        \\
        \\page.click('.sticker input[value=cat]');
        \\page.click('#take-photo');
        \\await waitForPhotos(1);
        \\includes(await flash(), 'Your photo is in the gallery');
        \\check(await newest() === 'image/jpeg', 'a photo');
        \\
        \\page.click('#take-gif');
        \\check(await read("document.getElementById('take-gif').textContent") === 'Recording…', 'the recording is visible');
        \\await waitForPhotos(2);
        \\check(await newest() === 'image/gif', 'an animated GIF');
        \\
        \\// The first photo is a JPEG, so this uploads one through the file input.
        \\await read(`(async () => {
        \\  const links = document.querySelectorAll('#strip li a');
        \\  await window.useAsFrame(links[links.length - 1].getAttribute('href') + '/image');
        \\  const upload = document.getElementById('upload');
        \\  Object.defineProperty(upload, 'files', { value: [new File(['x'], 'photo.jpg', { type: 'image/jpeg' })] });
        \\  upload.dispatchEvent(new Event('change', { bubbles: true }));
        \\  document.getElementById('still').dispatchEvent(new Event('load'));
        \\})()`);
        \\check(await read("document.getElementById('webcam').hidden && !document.getElementById('still').hidden") === 'true', 'the chosen image replaces the webcam');
        \\page.click('#take-photo');
        \\await waitForPhotos(3);
        \\
        \\page.click('#strip li button');
        \\await waitForPhotos(2);
        \\includes(await flash(), 'The photo is deleted');
        \\check(await read('JSON.stringify(window.problems)') === '[]', 'no script error');
    );
}

test "POST /photo/:id/like" {
    const photo_id = try createPhoto(try site.createUser("liked_author"));
    _ = try site.createUser("fan");

    try site.browseAs("fan", try format(
        \\await open('/');
        \\const button = '#like-{d} button';
        \\page.click(button);
        \\page.waitForSelector(button + '[aria-pressed=true]');
        \\includes(await read("document.querySelector('" + button + "').textContent"), '1');
        \\check(await location() === '/', 'no page load');
        \\page.click(button);
        \\page.waitForSelector(button + '[aria-pressed=false]');
        \\check((await post('/photo/999999/like')).status === 404, '404 for a missing photo');
    , .{photo_id}));
}

test "GET /photo/:id, POST /photo/:id/comments" {
    const author_id = try site.createUser("commented");
    const photo_id = try createPhoto(author_id);
    _ = try site.createUser("commenter");
    const email = try site.emailOf("commented");

    try site.browseAs("commenter", try format(
        \\await open('/photo/{d}');
        \\page.fill('#body', '<img src=x onerror=alert(1)>');
        \\page.click('.comments form button');
        \\page.waitForSelector('.comments li');
        \\check(await read("document.querySelector('.comment-body').textContent") === '<img src=x onerror=alert(1)>', 'the comment as text');
        \\check(await count('.comments li img') === 0, 'no injected element');
        \\includes(await read("document.querySelector('[id^=comment-count]').textContent"), '(1)');
        \\check(await count('.share a') === 4, 'share links');
        \\includes((await post('/photo/{d}/comments', {{ body: '  ' }})).flash, 'Comments have');
        \\const refused = await post('/photo/{d}/comments', {{ body: 'x'.repeat(501) }});
        \\includes(refused.flash, 'Comments have');
        \\check(refused.html.includes('x'.repeat(501) + '</textarea>'), 'the refused text is kept');
        \\check((await post('/photo/{d}/comments', {{ body: 'é'.repeat(300) + '\r\n'.repeat(99) + 'é'.repeat(101) }})).flash === '', '500 characters are accepted');
        \\check((await post('/photo/999999/comments', {{ body: 'x' }})).status === 404, '404 for a missing photo');
    , .{ photo_id, photo_id, photo_id, photo_id }));

    try std.testing.expectEqual(2, try site.countMails(email));
    try std.testing.expectEqualStrings(try format("/photo/{d}", .{photo_id}), try site.latestMailedPath(email));

    try User.setNotifyComments(&site.database, author_id, false);
    try site.browseAs("commenter", try format(
        \\await open('/photo/{d}');
        \\await post('/photo/{d}/comments', {{ body: 'quiet' }});
    , .{ photo_id, photo_id }));
    try std.testing.expectEqual(2, try site.countMails(email));
}

test "POST /account/notifications" {
    _ = try site.createUser("quiet");

    try site.browseAs("quiet",
        \\await open('/account');
        \\check(await read("document.querySelector('[name=notify_comments]').checked") === 'true', 'notifications on by default');
        \\page.setChecked('[name=notify_comments]', false);
        \\page.click('form[action="/account/notifications"] button');
        \\includes(await flash(), 'preference is saved');
        \\check(await read("document.querySelector('[name=notify_comments]').checked") === 'false', 'notifications off');
        \\check((await post('/account/notifications', { notify_comments: 'on' })).html.includes('value="on" checked'), 'notifications on again');
    );
}

test "POST /photo/:id/delete only deletes your own photo" {
    const owner_id = try site.createUser("owner");
    const photo_id = try createPhoto(owner_id);
    _ = try site.createUser("thief");

    try site.browseAs("thief", try format(
        \\await open('/photo/{d}');
        \\check(await count('.danger') === 0, 'no delete button');
        \\check((await post('/photo/{d}/delete')).status === 404, 'the request is refused too');
        \\check((await get('/photo/{d}')).status === 200, 'the photo is still there');
    , .{ photo_id, photo_id, photo_id }));

    try site.browseAs("owner", try format(
        \\await open('/studio');
        \\check(await count('#strip li') === 1, 'the photo in the side section');
        \\includes((await post('/photo/{d}/delete')).flash, 'The photo is deleted');
        \\check((await get('/photo/{d}')).status === 404, 'the photo is gone');
    , .{ photo_id, photo_id }));
}

test "every POST route refuses a missing or foreign CSRF token" {
    _ = try site.createUser("csrf_victim");

    try site.browseAs("csrf_victim",
        \\await open('/');
        \\for (const path of ['/register', '/login', '/logout', '/forgot', '/reset', '/account', '/account/notifications', '/studio', '/photo/1/like', '/photo/1/comments', '/photo/1/delete']) {
        \\  for (const token of ['', 'x', '0'.repeat(64), '\u0000'.repeat(64)]) {
        \\    const status = (await post(path, { csrf_token: token })).status;
        \\    check(status === 403 || (status === 400 && token.startsWith('\u0000')), path + ' refuses the token, got ' + status);
        \\  }
        \\}
        \\check((await get('/account')).location === '/account', 'still logged in');
    );
}

test "unknown addresses" {
    try site.browse(
        \\await open('/');
        \\for (const path of ['/nope', '/photo', '/photo/', '/photo/abc', '/photo/0', '/photo/-1', '/photo/4294967295', '/photo/4294967296', '/photo/1/nope', '/logout', '/account/notifications']) {
        \\  const response = await get(path);
        \\  check(response.status === 404, '404 for ' + path + ', got ' + response.status);
        \\}
        \\for (const method of ['PUT', 'DELETE', 'PATCH', 'OPTIONS']) {
        \\  const status = (await request(method, '/')).status;
        \\  check(status === 403 || status === 404, method + ' is refused, got ' + status);
        \\}
    );
}

test "multipart headers that crash httpz are refused" {
    try site.browse(
        \\await open('/');
        \\for (const parameters of ['name="a\\', 'a;b=c', 'name="a"x;y']) {
        \\  const status = Number(await page.evaluate(`fetch('/login', {
        \\    method: 'POST',
        \\    headers: { 'content-type': 'multipart/form-data; boundary=x' },
        \\    body: ${JSON.stringify('--x\r\nContent-Disposition: form-data; ' + parameters + '\r\n\r\n1\r\n--x--\r\n')}
        \\  }).then(response => response.status)`));
        \\  check(status === 400, '400 for ' + parameters + ', got ' + status);
        \\}
    );
}

test "a password reset cancels a pending email change" {
    _ = try site.createUser("remediated");
    try site.browseAs("remediated",
        \\await open('/account');
        \\await post('/account', { username: 'remediated', email: 'usurper@example.org', new_password: '', current_password: 'Launch42cat' });
        \\await post('/forgot', { email: 'remediated@example.org' });
    );
    try site.browse(try format(
        \\await open('{s}');
        \\page.fill('#password', 'Changed42cat');
        \\page.click('.panel button');
        \\includes(await flash(), 'Your password is changed');
        \\await open('{s}');
        \\includes(await flash(), 'expired or was already used');
    , .{ try site.latestMailedPath("To: <remediated@"), try site.latestMailedPath("usurper@example.org") }));
}

test "an email change cancels a pending password reset" {
    _ = try site.createUser("mover");
    try site.browseAs("mover",
        \\await open('/account');
        \\await post('/forgot', { email: 'mover@example.org' });
        \\await post('/account', { username: 'mover', email: 'new_home@example.org', new_password: '', current_password: 'Launch42cat' });
    );
    try site.browse(try format(
        \\await open('{s}');
        \\includes(await flash(), 'confirmed');
        \\await open('{s}');
        \\page.fill('#password', 'Stolen42cat');
        \\page.click('.panel button');
        \\includes(await flash(), 'expired or was already used');
    , .{ try site.latestMailedPath("new_home@example.org"), try site.latestMailedPath("To: <mover@") }));
}

test "confirming someone else's address does not claim it is yours" {
    _ = try site.createUser("signed_in");
    try site.browse(
        \\await open('/');
        \\await post('/register', { username: 'newborn', email: 'newborn@example.org', password: 'Launch42cat' });
    );
    try site.browseAs("signed_in", try format(
        \\await open('{s}');
        \\includes(await location(), '/login');
    , .{try site.latestMailedPath("newborn@example.org")}));
}

test "the server survived and logged nothing" {
    defer site.stop();

    try std.testing.expect(site.isServerReachable());
    try std.testing.expectEqualStrings("", try site.readServerLog());
}
