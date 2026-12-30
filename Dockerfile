FROM alpine:3.25 AS build

RUN apk add --no-cache curl gd-dev musl-dev pkgconf xz

ARG ZIG_VERSION=0.17.1
RUN curl -fsSL "https://ziglang.org/download/$ZIG_VERSION/zig-$(uname -m)-linux-$ZIG_VERSION.tar.xz" | tar -xJ -C /opt \
    && ln -s /opt/zig-*/zig /usr/local/bin/zig

WORKDIR /src
COPY build.zig build.zig.zon ./
# Downloads and compiles the libraries in their own layer, so a change in src does not repeat it.
RUN mkdir src \
    && echo 'pub fn main() void { _ = @import("tokamak"); _ = @import("fridge"); }' > src/main.zig \
    && zig build -Doptimize=safe -Dcpu=baseline
COPY src src
RUN zig build -Doptimize=safe -Dcpu=baseline

FROM alpine:3.25

RUN apk add --no-cache libgd \
    && adduser -D -H camagru \
    && install -d -o camagru /data

WORKDIR /app
COPY --from=build /src/zig-out/bin/camagru .
COPY public public
COPY demo demo

USER camagru
CMD ["./camagru"]
