# Camagru

A photo booth for the web, written in Zig on [Tokamak](https://github.com/cztomsik/tokamak). Take a webcam shot, put a sticker on it, and share it in a public gallery.

## Run it

```sh
docker compose up --build
```

- Site: http://localhost:8080
- Emails sent by the site: http://localhost:8025

An empty gallery starts with 12 made-up members and their photos. Set `DEMO_MEMBERS=off` in `.env` to start empty. Nobody can log in as them.

It works without any configuration. Emails are only caught at the address above until you add an SMTP account. To deliver real emails or change the address, copy `.env.example` to `.env` and edit it. Git ignores `.env`.

Browsers only open the webcam on `localhost` or over HTTPS.

## Bonus features

- Likes, comments, captures and deletions in the studio update the page without reloading it.
- The sticker shows live on the webcam preview, and can be dragged and resized.
- The gallery loads older photos as you scroll.
- Each photo has share links for X, Facebook, Pinterest and WhatsApp.
- The studio records animated GIFs.

## Where things are

| Path | Role |
| --- | --- |
| `src/main.zig` | Routes, security headers, startup |
| `src/Visit.zig` | Session, CSRF check, form fields and error pages for each request |
| `src/controllers/` | One file per area: auth, account, gallery, studio |
| `src/models/` | SQL queries |
| `src/views/` | HTML templates; `src/view.zig` escapes everything put in them |
| `src/image.zig`, `src/gif.zig` | Server-side compositing |
| `src/demo.zig`, `demo/` | Made-up members for an empty gallery |
| `public/` | CSS, JavaScript, stickers |

## PHP equivalents

The subject only allows what the PHP standard library also offers.

| Used here | In PHP |
| --- | --- |
| Tokamak | Built-in web server, `setcookie`, `$_POST`, `$_FILES` |
| SQLite through fridge, with bound parameters | `PDO`, `SQLite3` |
| libgd | The GD extension, which is built on the same library |
| `std.crypto.pwhash.argon2` | `password_hash`, `password_verify` |
| `std.Io.randomSecure`, SHA-256 | `random_bytes`, `hash` |
| `src/Mailer.zig` | `mail` |

## Work on it

You need Zig 0.17.1, pkg-config and libgd (`brew install gd pkgconf`).

```sh
zig build test
zig build run
```

Outside Docker, signing up needs an SMTP server on `127.0.0.1:1025`, or it fails with "We could not send an email". This starts one, which shows its emails at http://localhost:8025:

```sh
docker run --rm -p 127.0.0.1:1025:1025 -p 127.0.0.1:8025:8025 axllent/mailpit:v1.35
```

`SMTP_HOST` and `SMTP_PORT` point to another server.

`zig build test-endpoints` starts the real server on a temporary database and tests every route with the [Lightpanda](https://lightpanda.io) browser. Add `-Dlightpanda=/path/to/lightpanda` if it is not in your `PATH`.

`build.zig` patches crashes in httpz, Tokamak's HTTP server, while building. The build stops if a patch no longer applies.

A public site should run behind a reverse proxy that limits connections per visitor: slow visitors can still delay others for some seconds.
