# syntax=docker/dockerfile:1
FROM golang:1.27-bookworm@sha256:d4287285014a0f2664e06158c254c19ac707abbdc2120e66cf6a5b6b6d29ed8f AS builder
WORKDIR /src
COPY builder-config.yaml .
RUN go run go.opentelemetry.io/collector/cmd/builder@v0.167.0 --config=builder-config.yaml

FROM gcr.io/distroless/base-debian12:nonroot
COPY --from=builder /src/_build/otelcol-contrib /otelcol-contrib
USER 10001:10001
ENTRYPOINT ["/otelcol-contrib"]
