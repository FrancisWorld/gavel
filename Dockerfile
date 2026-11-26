# syntax=docker/dockerfile:1

ARG ELIXIR_IMAGE=hexpm/elixir:1.20.5-erlang-29.1.3-alpine-3.23.8
ARG RUNTIME_IMAGE=alpine:3.23.8

# ---- build: deps, assets, release ---------------------------------------------------
FROM ${ELIXIR_IMAGE} AS build

RUN apk add --no-cache build-base git

WORKDIR /app
ENV MIX_ENV=prod

RUN mix local.hex --force && mix local.rebar --force

# Dependencies first so they stay cached until mix.exs/mix.lock change.
COPY mix.exs mix.lock ./
RUN mix deps.get --only prod
RUN mkdir config
COPY config/config.exs config/prod.exs config/
RUN mix deps.compile

COPY priv priv
COPY assets assets
COPY lib lib

RUN mix assets.setup
RUN mix compile
RUN mix assets.deploy

COPY config/runtime.exs config/
RUN mix release

# ---- runtime: just the release, as an unprivileged user ----------------------------
FROM ${RUNTIME_IMAGE} AS runtime

RUN apk add --no-cache libstdc++ libgcc ncurses-libs openssl ca-certificates \
    && addgroup -S gavel && adduser -S -G gavel -h /app gavel

WORKDIR /app
COPY --from=build --chown=gavel:gavel /app/_build/prod/rel/gavel ./
COPY --chown=gavel:gavel docker-entrypoint.sh /usr/local/bin/docker-entrypoint.sh

USER gavel
ENV PHX_SERVER=true PORT=4000 LANG=C.UTF-8
EXPOSE 4000

HEALTHCHECK --interval=10s --timeout=3s --start-period=20s --retries=5 \
  CMD wget -q -O /dev/null http://127.0.0.1:4000/health || exit 1

ENTRYPOINT ["docker-entrypoint.sh"]
CMD ["bin/gavel", "start"]
