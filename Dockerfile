# syntax=docker/dockerfile:1

# Docker Hub's library images, from a mirror if Hub rate-limits the builder
# (e.g. --build-arg BUILD_IMAGE=mirror.gcr.io/library/debian:trixie-slim).
ARG BUILD_IMAGE=debian:trixie-slim

# The authority server (tool/supabase_authority.dart) as a native executable
# on a distroless image: no shell, no package manager, runs as nonroot.
# Deployment: deploy/authority/README.md.
#
#   docker build -t tichu-authority .                                  # this machine
#   docker buildx build --platform linux/arm64 -t tichu-authority .   # the VM

# Runs on the build machine's platform and cross-compiles for the target:
# `dart compile exe` targets arm64 from x64 without emulation.
FROM --platform=$BUILDPLATFORM ${BUILD_IMAGE} AS build

# The project's Flutter (CLAUDE.md, .github/actions/setup-flutter): the
# package depends on the Flutter SDK, so pubspec.lock resolves only with it.
ARG FLUTTER_VERSION=3.50.3

RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl git unzip xz-utils \
 && rm -rf /var/lib/apt/lists/*
RUN git clone --depth 1 --branch "$FLUTTER_VERSION" \
      https://github.com/flutter/flutter.git /opt/flutter
ENV PATH=/opt/flutter/bin:$PATH \
    FLUTTER_SUPPRESS_ANALYTICS=true
# Downloads the Dart SDK once, in its own layer.
RUN flutter --disable-analytics && flutter --version

WORKDIR /src
COPY pubspec.yaml pubspec.lock ./
RUN flutter pub get --enforce-lockfile
COPY lib lib
COPY tool/supabase_authority.dart tool/

ARG TARGETARCH
# /out first: `dart compile exe` does not create the output's directory.
RUN case "$TARGETARCH" in \
      amd64) arch=x64 ;; \
      arm64) arch=arm64 ;; \
      *) echo "unsupported architecture: $TARGETARCH" >&2; exit 1 ;; \
    esac \
 && mkdir -p /out/data/game_records \
 && dart compile exe --target-os linux --target-arch "$arch" \
      tool/supabase_authority.dart -o /out/authority

# glibc and CA certificates (TLS to Supabase and Postgres), nothing else.
FROM gcr.io/distroless/base-debian13:nonroot

COPY --from=build /out/authority /usr/local/bin/tichu-authority
# The bots' nets, read from the working directory.
COPY assets/bots/tichu_q_ppo2.safetensors \
     assets/bots/tichu_schupf_net.safetensors \
     assets/bots/tichu_call_v12.safetensors \
     assets/bots/tichu_grand_v12.safetensors \
     /opt/tichu/assets/bots/
WORKDIR /opt/tichu
# Game records go here when SUPABASE_DB_URL is unset (else to Postgres).
COPY --from=build --chown=nonroot:nonroot /out/data /data

ENV TICHU_SUPABASE_AUTHORITY_HOST=0.0.0.0 \
    TICHU_SUPABASE_AUTHORITY_PORT=8081 \
    TICHU_GAME_RECORDS_DIR=/data/game_records
EXPOSE 8081
VOLUME ["/data"]
ENTRYPOINT ["/usr/local/bin/tichu-authority"]
