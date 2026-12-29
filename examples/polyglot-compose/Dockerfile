# Multi-stage Dockerfile with an unused docs stage (demonstrates DAG dead-stage pruning)
FROM alpine:3.21 AS base
WORKDIR /workspace

FROM base AS docs
COPY docs ./docs
RUN echo "building static documentation site"

FROM base AS app-build
COPY src ./src
RUN echo "preparing runtime scripts"

FROM alpine:3.21 AS runner
WORKDIR /app
ENV PORT=8080
COPY --from=app-build /workspace/src ./src
EXPOSE 8080
USER 65532:65532
CMD ["/bin/sh", "/app/src/app.sh"]
