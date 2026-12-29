# syntax=docker/dockerfile:1

FROM ruby:3.3-slim AS builder

WORKDIR /app

RUN apt-get update && apt-get install -y --no-install-recommends \
      build-essential \
      curl \
      ca-certificates \
    && rm -rf /var/lib/apt/lists/*

ENV SUPERCRONIC_URL="https://github.com/aptible/supercronic/releases/download/v0.2.33/supercronic-linux-amd64" \
    SUPERCRONIC_SHA1SUM="71b0d58cc53f6bd72cf2f293e09e294b79c666d8" \
    SUPERCRONIC="supercronic-linux-amd64"

RUN curl -fsSLO "$SUPERCRONIC_URL" \
    && echo "${SUPERCRONIC_SHA1SUM}  ${SUPERCRONIC}" | sha1sum -c - \
    && chmod +x "$SUPERCRONIC" \
    && mv "$SUPERCRONIC" /usr/local/bin/supercronic

COPY Gemfile Gemfile.lock ./

RUN gem install bundler --no-document \
    && bundle config set --local without 'development test' \
    && bundle config set --local path '/usr/local/bundle' \
    && bundle install --jobs 4 --retry 3 \
    && rm -rf /usr/local/bundle/cache/*.gem

FROM ruby:3.3-slim AS runtime

WORKDIR /app

RUN apt-get update && apt-get install -y --no-install-recommends \
      ca-certificates \
      tzdata \
    && rm -rf /var/lib/apt/lists/*

COPY --from=builder /usr/local/bin/supercronic /usr/local/bin/supercronic
COPY --from=builder /usr/local/bundle /usr/local/bundle

COPY Gemfile Gemfile.lock ./
COPY bin ./bin
COPY lib ./lib
COPY docker/entrypoint.sh /usr/local/bin/entrypoint.sh

RUN chmod +x /app/bin/canvas-report /usr/local/bin/entrypoint.sh \
    && useradd --create-home --uid 1000 app \
    && mkdir -p /config /data \
    && chown -R app:app /app /config /data

ENV BUNDLE_PATH="/usr/local/bundle" \
    BUNDLE_WITHOUT="development:test" \
    CONFIG_PATH="/config/config.yml" \
    GMAIL_TOKEN_PATH="/data/gmail_token.json" \
    CRON="0 16 * * 1-5" \
    TZ="America/Chicago"

USER app

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
CMD ["cron"]
