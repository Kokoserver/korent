FROM alpine:3.21 AS builder
WORKDIR /app
RUN apk add --no-cache curl tar xz ca-certificates
RUN curl -L https://ziglang.org/download/0.17.0/zig-x86_64-linux-0.17.0.tar.xz | tar -xJ -C /usr/local
ENV PATH="/usr/local/zig-x86_64-linux-0.17.0:${PATH}"

COPY build.zig build.zig.zon ./
COPY src/ src/
COPY examples/ examples/
COPY tests/ tests/
RUN zig build -Doptimize=ReleaseSafe -Dtarget=x86_64-linux-musl

FROM scratch
COPY --from=builder /etc/ssl/certs/ca-certificates.crt /etc/ssl/certs/
COPY --from=builder /app/zig-out/bin/minimal /korent
ENV BIND_ALL=true
EXPOSE 8080
ENTRYPOINT ["/korent"]
CMD ["serve"]
