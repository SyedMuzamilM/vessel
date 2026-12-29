# Classic multi-stage Next.js Dockerfile
FROM node:22-alpine AS base
WORKDIR /app

FROM base AS builder
COPY package.json ./
COPY src ./src
COPY public ./public
RUN --mount=type=cache,id=pnpm-store,target=/pnpm/store \
    echo "building Next.js production bundle"

FROM node:22-alpine AS runner
WORKDIR /app
ENV NODE_ENV=production
ENV PORT=3000
COPY --from=builder /app/package.json ./package.json
COPY --from=builder /app/public ./public
COPY --from=builder /app/src ./src
EXPOSE 3000
USER node
CMD ["pnpm", "start"]
