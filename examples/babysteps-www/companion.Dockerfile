# Standard multi-stage Dockerfile for babysteps/www (companion Next.js app)
FROM node:22-alpine AS base
ENV PNPM_HOME="/pnpm"
ENV PATH="$PNPM_HOME:$PATH"
WORKDIR /home
RUN corepack enable

FROM base AS builder
COPY package.json pnpm-lock.yaml pnpm-workspace.yaml tsconfig.base.json tsconfig.json ./
COPY apps/companion/package.json ./apps/companion/
COPY apps/companion/src ./apps/companion/src
COPY apps/companion/public ./apps/companion/public
COPY packages/types ./packages/types
COPY packages/utils ./packages/utils
COPY packages/constants ./packages/constants
COPY packages/helpers ./packages/helpers
COPY packages/lib ./packages/lib
COPY packages/logger ./packages/logger
RUN --mount=type=cache,id=pnpm-store,target=/pnpm/store \
    pnpm install --frozen-lockfile --filter companion... && \
    pnpm --filter companion build

FROM node:22-alpine AS runner
WORKDIR /home/apps/companion
ENV NODE_ENV=production
ENV PORT=3000
COPY --from=builder /home/package.json /home/package.json
COPY --from=builder /home/apps/companion/package.json ./package.json
COPY --from=builder /home/apps/companion/src ./src
COPY --from=builder /home/apps/companion/public ./public
COPY --from=builder /home/packages/types /home/packages/types
COPY --from=builder /home/packages/utils /home/packages/utils
COPY --from=builder /home/packages/constants /home/packages/constants
COPY --from=builder /home/packages/helpers /home/packages/helpers
COPY --from=builder /home/packages/lib /home/packages/lib
COPY --from=builder /home/packages/logger /home/packages/logger
EXPOSE 3000
USER node
CMD ["pnpm", "start"]
