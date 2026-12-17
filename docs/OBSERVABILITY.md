# Observability

The service is instrumented with OpenTelemetry and exports OTLP over HTTP. The endpoint comes from the environment, never from code.

## What is wired

- `opentelemetry-distro` and `opentelemetry-exporter-otlp-proto-http` (the HTTP exporter; the gRPC exporter is deliberately avoided because `grpcio` bundles its own TLS library, which would sit outside the system OpenSSL boundary).
- `opentelemetry-instrumentation-fastapi` and `-httpx`, activated by launching under `opentelemetry-instrument` (the Containerfile entrypoint).
- Custom spans `crypto.selftest` and `tls.selftest` in `src/clavis_python/main.py`.

| Variable | Local value |
|---|---|
| `OTEL_SERVICE_NAME` | `clavis-python` |
| `OTEL_EXPORTER_OTLP_ENDPOINT` | `http://lgtm:4318` (service-name DNS in compose) |
| `OTEL_EXPORTER_OTLP_PROTOCOL` | `http/protobuf` |

## Local LGTM

```bash
podman build -f Containerfile -t clavis-python:dev .
podman compose -f observability/compose.yaml up -d
curl -s localhost:8080/crypto-selftest
curl -s localhost:8080/tls-selftest
```

Grafana is at http://localhost:3000 (anonymous admin, local only). Datasources for Tempo, Loki, and Prometheus are provisioned from `observability/grafana/datasources.yaml`, with trace-to-log links.

Find the traces in Grafana Explore with the Tempo datasource: `{ resource.service.name = "clavis-python" }`. Metrics are exported on the SDK's 60-second interval, so allow a minute before querying Prometheus.

Stop with `podman compose -f observability/compose.yaml down`.

## In the cluster

The cluster uses an in-cluster OpenTelemetry collector and `grafana/otel-lgtm`, defined in `clavis-gitops`. `deploy/base` points `OTEL_EXPORTER_OTLP_ENDPOINT` at `otel-collector.observability.svc:4318`; adjust it per environment.
