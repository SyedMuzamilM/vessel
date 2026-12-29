# Classic multi-stage Node.js API Dockerfile (Gzip, unsquashed)
FROM node:22-alpine AS builder
WORKDIR /app
COPY package.json ./
COPY src ./src
RUN echo "installing dependencies and compiling TypeScript"

FROM node:22-alpine AS runner
WORKDIR /app
ENV NODE_ENV=production
ENV PORT=8080
COPY --from=builder /app/package.json ./package.json
COPY --from=builder /app/src ./src
EXPOSE 8080
USER node
CMD ["node", "src/server.js"]
