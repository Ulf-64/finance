# syntax=docker/dockerfile:1.7

# ---------------------------------------------------------------------------
# Image versions
# ---------------------------------------------------------------------------
# Versions match `.tool-versions`. Bump them together to keep build and
# runtime ABI-compatible (both stages share the same Debian release).
ARG ELIXIR_VERSION=1.20.5
ARG OTP_VERSION=28.4.3
ARG DEBIAN_VERSION=trixie-20261218-slim

ARG BUILDER_IMAGE="hexpm/elixir:${ELIXIR_VERSION}-erlang-${OTP_VERSION}-debian-${DEBIAN_VERSION}"
ARG RUNNER_IMAGE="debian:${DEBIAN_VERSION}"

# ---------------------------------------------------------------------------
# Assets stage — runs on the build machine's native platform. Tailwind's source
# scanner silently misses most classes under amd64 emulation on Apple Silicon,
# and CSS/JS output is platform-independent anyway.
# ---------------------------------------------------------------------------
FROM --platform=$BUILDPLATFORM ${BUILDER_IMAGE} AS assets

RUN apt-get update -y \
  && apt-get install -y --no-install-recommends build-essential git ca-certificates \
  && apt-get clean \
  && rm -rf /var/lib/apt/lists/*

WORKDIR /app

ENV MIX_ENV=prod \
    LANG=C.UTF-8

RUN mix local.hex --force && mix local.rebar --force

COPY mix.exs mix.lock ./
COPY apps/finance/mix.exs apps/finance/mix.exs
COPY apps/finance_web/mix.exs apps/finance_web/mix.exs
COPY apps/fints/mix.exs apps/fints/mix.exs
COPY config config

RUN mix deps.get --only $MIX_ENV
RUN mix deps.compile

# Tailwind scans finance_web's lib/ for classes, so the whole apps tree is needed.
COPY apps apps

# Bundle and digest assets in the web app.
RUN mix do --app finance_web assets.deploy

# ---------------------------------------------------------------------------
# Build stage — compiles the release for the target platform.
# ---------------------------------------------------------------------------
FROM ${BUILDER_IMAGE} AS builder

# Set --build-arg SQLCIPHER=1 to compile exqlite against SQLCipher. Runtime
# encryption stays off until DATABASE_KEY_FILE is set (see docs/database.md).
ARG SQLCIPHER=0

# build-essential + git for native deps (jido_live_dashboard from GitHub,
# heroicons sparse checkout). pkg-config is needed when SQLCipher is enabled.
RUN apt-get update -y \
  && apt-get install -y --no-install-recommends build-essential git ca-certificates pkg-config \
  && if [ "$SQLCIPHER" = "1" ]; then \
       apt-get install -y --no-install-recommends libsqlcipher-dev; \
     fi \
  && apt-get clean \
  && rm -rf /var/lib/apt/lists/*

WORKDIR /app

# +JMsingle: the BEAM JIT crashes under amd64 emulation on Apple Silicon
# (`docker build --platform linux/amd64` on the Mac) without it.
ENV MIX_ENV=prod \
    LANG=C.UTF-8 \
    ERL_FLAGS="+JMsingle true"

RUN mix local.hex --force && mix local.rebar --force

# Cache deps: copy only mix files first so `mix deps.get` is reused as long
# as the dependency graph doesn't change.
COPY mix.exs mix.lock ./
COPY apps/finance/mix.exs apps/finance/mix.exs
COPY apps/finance_web/mix.exs apps/finance_web/mix.exs
COPY apps/fints/mix.exs apps/fints/mix.exs
COPY config config

RUN mix deps.get --only $MIX_ENV

RUN if [ "$SQLCIPHER" = "1" ]; then \
      EXQLITE_USE_SYSTEM=1 \
      EXQLITE_SYSTEM_CFLAGS="-I/usr/include/sqlcipher" \
      EXQLITE_SYSTEM_LDFLAGS="-lsqlcipher" \
      mix deps.compile; \
    else \
      mix deps.compile; \
    fi

COPY apps apps

RUN mix compile

# Digested assets from the native assets stage.
COPY --from=assets /app/apps/finance_web/priv/static apps/finance_web/priv/static

# Assemble the self-contained release (ERTS bundled, see :releases in the root
# mix.exs). `finance_web` is built with include_erts: false and would need an
# Erlang runtime in the runner image, so the container uses `finance_app`.
RUN mix release finance_app

# ---------------------------------------------------------------------------
# Runtime stage — minimal image that only contains what the release needs.
# ---------------------------------------------------------------------------
FROM ${RUNNER_IMAGE} AS runner

# Set --build-arg SQLCIPHER=1 to match a builder that linked exqlite against
# SQLCipher.
ARG SQLCIPHER=0

# libstdc++6 + libncurses for the Erlang VM and native NIFs;
# openssl for TLS; locales so the BEAM gets a proper UTF-8 environment;
# tini as PID 1 to forward signals so `docker stop` is graceful.
RUN apt-get update -y \
  && apt-get install -y --no-install-recommends \
       libstdc++6 libncurses6 openssl locales ca-certificates tini \
  && if [ "$SQLCIPHER" = "1" ]; then \
       apt-get install -y --no-install-recommends libsqlcipher1; \
     fi \
  && sed -i '/en_US.UTF-8/s/^# //g' /etc/locale.gen && locale-gen \
  && apt-get clean \
  && rm -rf /var/lib/apt/lists/*

ENV LANG=en_US.UTF-8 \
    LANGUAGE=en_US:en \
    LC_ALL=en_US.UTF-8 \
    PORT=4000 \
    DATABASE_PATH=/app/data/finance.db \
    STATEMENTS_DIR=/app/data/statements

WORKDIR /app

# Non-root user. The release is self-contained, so it doesn't need anything
# outside /app at runtime. /app/data holds the SQLite database and must be a
# mounted volume, otherwise every deploy starts from an empty database.
RUN groupadd --system --gid 1000 app \
  && useradd --system --uid 1000 --gid app --home /app --shell /usr/sbin/nologin app \
  && mkdir -p /app/data \
  && chown -R app:app /app

USER app

COPY --from=builder --chown=app:app /app/_build/prod/rel/finance_app ./

EXPOSE 4000

# Required at runtime (see config/runtime.exs):
#   SECRET_KEY_BASE=<generate via `mix phx.gen.secret`>
#   PHX_HOST=<hostname the app is browsed under> (LiveView checks the origin)
# Mount a volume on /app/data — the SQLite DB (DATABASE_PATH), the statement
# PDFs (STATEMENTS_DIR) and the logs live there. The nightly backup mirrors
# STATEMENTS_DIR into <backup dir>/statements on the same volume.
# Optional:
#   POOL_SIZE, PORT, COMDIRECT_*, TELEGRAM_*, ENABLE_BANKING_*, STRIKE_*, WISE_*
#   PSD2_ENABLED=true                         offers PSD2 via Enable Banking
#   FINTS_PRODUCT_ID                          registered FinTS product id
#   DATABASE_KEY_FILE=<path on the volume>     enables SQLCipher encryption
#   DATABASE_BACKUP_PATH=<path on the volume>  defaults to <db dir>/backups
#   DATABASE_BACKUP_KEEP=<count>               defaults to 7
#   ADMIN_EMAILS=a@example.com,b@example.com   gate for /einstellungen/datenbank
#   SESSION_LOCK_TIMEOUT_MINUTES=<minutes>     default inactivity lock, 15
#   LOG_FILE=<path on the volume>              defaults to <db dir>/logs/finance.log
#   GITLAB_TOKEN + GITLAB_PROJECT_ID           enable ErrorHealer (GitLab diagnosis issues)
#   DEMO_MODE=true                             demo with sample data, no outside access;
#                                              SECRET_KEY_BASE becomes optional
# Full list with defaults: README, section "Environment variables".
#
# Migrations run on every start, before the server boots, on a temporary copy.

ENTRYPOINT ["/usr/bin/tini", "--"]
CMD ["sh", "-c", "bin/finance_app eval 'Finance.Release.migrate()' && exec bin/finance_app start"]
