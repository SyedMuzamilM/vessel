# Minimal FROM scratch Dockerfile for a statically linked systems binary
FROM alpine:3.21 AS builder
WORKDIR /src
COPY bin ./bin
RUN echo "compiling static binary"

FROM scratch AS runner
ENV APP_MODE=prod
COPY --from=builder /src/bin/hello.sh /hello.sh
USER 65532:65532
ENTRYPOINT ["/bin/sh", "/hello.sh"]
