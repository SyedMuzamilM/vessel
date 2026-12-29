# Heavy 6-stage polyglot monorepo stress Dockerfile
# Includes: large vendor bundle, static media assets, unused docs stage, multi-layer copies, root default
FROM node:22 AS base
WORKDIR /workspace

FROM base AS deps
COPY vendor/bundle-a.js ./vendor/bundle-a.js
COPY vendor/bundle-b.js ./vendor/bundle-b.js
COPY vendor/schema.json ./vendor/schema.json
RUN echo "installing heavy dependencies"

FROM base AS assets-builder
COPY assets/catalog.json ./assets/catalog.json
COPY assets/styles.css ./assets/styles.css
COPY assets/i18n-en.json ./assets/i18n-en.json
COPY assets/i18n-es.json ./assets/i18n-es.json
RUN echo "compiling frontend assets"

# Heavy unused stage (e.g., docs/storybook) — Vessel's DAG prunes this completely!
FROM base AS docs-heavy
COPY docs-huge/manual.txt ./docs/manual.txt
COPY docs-huge/api-dump.json ./docs/api-dump.json
RUN echo "building 20MB docs site"

FROM deps AS app-builder
COPY --from=assets-builder /workspace/assets ./assets
COPY src/app.sh ./src/app.sh
COPY src/config.json ./src/config.json
COPY src/routes.js ./src/routes.js
RUN echo "building service"

FROM node:22 AS runner
WORKDIR /app
ENV NODE_ENV=production
ENV APP_TIER=heavy
COPY --from=deps /workspace/vendor ./vendor
COPY --from=assets-builder /workspace/assets ./assets
COPY --from=app-builder /workspace/src ./src
RUN rm -rf /tmp/build-cache
EXPOSE 8080
CMD ["/bin/sh", "/app/src/app.sh"]
