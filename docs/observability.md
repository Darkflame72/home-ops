# Observability

Telemetry is collected by the [OpenTelemetry Operator](https://opentelemetry.io/docs/kubernetes/operator/)
(installed via `opentelemetry-kube-stack`) and stored in three backends. Grafana queries all of them.

Every collector sends its signals to one gateway collector. Only the gateway talks to storage. That
keeps backend endpoints and retries in one place, and it lets tail sampling see whole traces. The
gateway also derives request, error, and duration metrics from spans before tail sampling, so these
metrics include spans whose traces are not stored in Tempo.

OTelBin views for the collector configurations:

- [Cluster collector](https://www.otelbin.io/s/80117899ca19aaf31786be37a3a081b23c152be9)
- [Daemon collector](https://www.otelbin.io/s/5e3505c800e1cf5cfa24b5f9908e30099470a83d)
- [Control-plane collector](https://www.otelbin.io/s/667f7e3750493461166c06bcbec870627aa1d0c6)
- [Ingress collector](https://www.otelbin.io/s/8a9a38810088459b0b9b5a5d766e8d67910bdab4)
- [Gateway collector](https://www.otelbin.io/s/040947fc3f48fc6832d40f6e6191e71c35f8cddb)

```mermaid
flowchart LR
    K8S["Kubernetes: kube-state-metrics, kubelet/cAdvisor, node-exporter, events"]
    APPS["Apps (OTLP)"]
    LLM["LLM apps (OTLP)"]
    AUDIT["Talos kube-apiserver audit logs"]
    NAS["TrueNAS"]
    PG["CNPG PostgreSQL<br/>12 clusters, otel_monitor role"]
    ETCD["etcd (loopback on control-plane nodes)"]
    REMOTE["Remote senders<br/>otlp.darkflame.dev, bearer token"]

    CC["Cluster collector<br/>StatefulSet, 1 replica"]
    DC["Daemon collector<br/>DaemonSet, every node"]
    CPC["Control-plane collector<br/>DaemonSet, control-plane nodes"]
    IC["Ingress collector<br/>2 replicas"]
    GC["Gateway collector<br/>tail sampling, 1 replica"]

    MIMIR[(Mimir<br/>metrics, 2 ingesters, RF=2, OpenEBS WAL)]
    LOKI[(Loki<br/>logs and events)]
    TEMPO[(Tempo<br/>traces)]
    GRAF["Grafana"]
    DISCORD["Discord"]

    K8S -->|metrics, events| CC
    K8S -->|node + pod metrics| DC
    NAS -->|scrape| CC
    PG -->|postgresql receiver: metrics and ranked query summaries| CC
    APPS -->|OTLP| DC
    LLM -->|OTLP| DC
    AUDIT -->|filelog| DC
    ETCD -->|scrape| CPC
    REMOTE -->|OTLP/HTTP| IC

    CC -->|all signals| GC
    DC -->|all signals| GC
    CPC -->|metrics| GC
    IC -->|all signals| GC

    GC -->|metrics, including pre-sampling span RED metrics| MIMIR
    GC --> LOKI
    GC --> TEMPO

    MIMIR -->|alert rules, Alertmanager| DISCORD
    MIMIR --> GRAF
    LOKI --> GRAF
    TEMPO --> GRAF
```

## Collectors

| Collector     | Shape                       | Job                                                                 |
|---------------|-----------------------------|---------------------------------------------------------------------|
| Cluster       | StatefulSet, 1 replica      | Cluster-wide metrics and events, NAS scraping, CNPG PostgreSQL      |
| Daemon        | DaemonSet, every node       | Node and pod metrics, container logs, audit logs, OTLP intake       |
| Control-plane | DaemonSet, control nodes    | etcd metrics from loopback (host network)                           |
| Ingress       | StatefulSet, 2 replicas     | OTLP/HTTP from outside the cluster, behind a bearer token           |
| Gateway       | StatefulSet, 1 replica      | Pre-sampling span metrics, tail sampling, and the only path to storage |

Only the gateway holds the storage endpoints. Every other collector exports to
`opentelemetry-kube-stack-gateway-collector` on port 4317.

The custom Collector image is pinned at `0.167.0`. Renovate updates its components and image pins
together; the build workflow publishes the image after merge. The `filter` processor handles audit
and AI-span rules.

Exporters use file-backed queues with retries and batching. The cluster, gateway and ingress collectors
store queues on OpenEBS LocalPV PVCs. The daemon and control-plane collectors use `emptyDir`, so their
queues and audit log checkpoints survive container restarts but not pod replacement. Watch
`otelcol_exporter_queue_size` and `otelcol_exporter_queue_capacity` during backend outages. Mimir
promotes `k8s.volume.name` so volume metrics remain distinct.

Collectors run non-root with read-only root filesystems and store queue data on mounted volumes.

## PostgreSQL (CNPG)

Nothing here is per cluster. Three pieces make every CNPG cluster monitored automatically:

- **Login:** a Kyverno MutatingPolicy (`apps/policy/kyverno/policies/cnpg-monitoring-defaults.yaml`) adds the
  `otel_monitor` role, with `pg_monitor` membership, to every new CNPG Cluster on creation. Existing clusters
  declare the same role in Git.
- **Password:** `pg-monitor-secret` is synced by ESO from Infisical (`/cloudnative-pg/otel-monitor-password`) into
  every namespace (`apps/database/cloudnative-pg/pg-monitor-cluster-external-secret.yaml`).
- **Discovery:** the cluster collector's `receiver_creator` with the `k8s_observer` extension creates one `postgresql`
  receiver for the primary pod of each cluster. It reads through the `-rw` service, which carries the cluster name.

- **Metrics** (`postgresql.*`, `metrics/postgres` pipeline): every CNPG cluster, every 30s. The `cnpg_cluster`
  label holds the cluster name, taken from the `server.address` resource attribute.
- **Ranked query summaries** (`db.server.top_query`, `logs/postgres` pipeline): each receiver reads
  `pg_stat_statements` every 5 minutes and emits up to 50 of the most executed normalized statements per
  cluster. The event includes per-interval deltas such as execution time, calls, rows and block activity.
  In Grafana Explore, filter logs by `event_name = db.server.top_query`, then sort the table by
  `postgresql.total_exec_time` descending to find the queries consuming the most database time in that
  interval. `cnpg_cluster` identifies the source cluster. Query text is sent to Loki under its existing
  30-day retention; treat it as operationally sensitive even though `pg_stat_statements` normalizes
  most literal values. The `otel_monitor` role has `pg_monitor`;
  CNPG enables `pg_stat_statements` on every cluster, including new clusters through the Kyverno
  defaults policy. The event stream can also contain the monitoring role's own statements.
- **Query plans are disabled.** `max_explain_each_interval: 0` prevents the receiver from running
  `EXPLAIN` against application tables. Query statistics do not require application-table `SELECT`
  grants. The receiver's top-query event is separate from its optional `db.server.query_sample` event;
  query samples remain disabled because live SQL can contain sensitive values.
- **Traces**: the receiver does not emit traces. Query traces come from the applications' own OTLP
  instrumentation. Postgres has no tracing of its own.
- **Query samples** (`db.server.query_sample`) are not collected. They carry literal parameter values from
  `pg_stat_activity`, which can contain personal data.

## Storage Backends

- **Mimir** stores metrics and evaluates alert rules, which are sent to Discord.
- **Loki** stores logs, Kubernetes events, and Talos audit logs.
- **Tempo** stores traces. Only traces that matter are kept (see Sampling).

## Dashboards and Alerts

- **Grafana** is the front end for all backends. Dashboards are managed by `grafana-operator`, so they
  are defined as `GrafanaDashboard` resources in Git.
- **Dashboard folders** are nested under `Platform`: Kubernetes, Networking, Storage (including TrueNAS),
  Databases, Security, Apps, and Observability. Loki, Mimir, and Tempo sit under Observability. Folder UIDs
  remain stable so existing dashboards keep their destinations as the hierarchy changes.
- **Self-hosted Apps APM** (`Observability`) summarizes span-derived request rate, errors, and latency by
  service, with operation traffic/error rankings and a service dependency graph. It links the workflow to
  Tempo trace search and Loki logs. Its pod resource section shows CPU and memory against requests,
  readiness, and container restarts, filtered independently by Kubernetes namespace and pod. Argo CD
  sync starts and terminal success/failure events are emitted as timestamped OTLP log events and shown as
  Loki deployment annotations with the application and revision. The gateway tail-samples traces,
  retaining errors, slow requests, and a 10% baseline; these span metrics are useful for triage but are
  not full traffic or unbiased SLO measurements.
- **OpenTelemetry Collector** is based on [Grafana.com dashboard 15983, revision 31](https://grafana.com/grafana/dashboards/15983-opentelemetry-collector/) and vendored in `apps/observability/opentelemetry-kube-stack/grafanadashboard.yaml` with Mimir, `otelcol-contrib`, all receivers, and a 30-second minimum step selected by default. It covers receiver, processor and exporter signal counts, runtime and RPC metrics, signal-flow views, and component-specific panels. Its variables account for OTel metric suffix and label variations; panels for components or signals not enabled in a particular collector will have no series.
- Each app that exposes metrics ships a `PodMonitor`, `ServiceMonitor` or dashboard next to its values.
- **Collector self-telemetry** is scraped from port 8888 on every collector. The internal endpoint must bind
  to `0.0.0.0` so the daemon's pod-annotation scraper can reach the chart-managed collectors. The
  host-networked control-plane collector keeps its endpoint on loopback and scrapes it locally. The
  collectors emit detailed internal metrics so the full dashboard's component and RPC panels have their
  source series. Live Mimir has active `otelcol_*` series; uptime, accepted and refused spans, exporter
  queues, process memory, and RPC histogram queries all return data. The `OtelExporterSendFailing`
  and `OtelReceiverRefusing` alerts use the Collector's default counter names (without `_total`) and fire when
  a collector drops data. `MimirDiscardingSamples` covers samples that Mimir rejects with a partial success
  (often out-of-order or duplicate timestamps), using `cortex_discarded_samples_total`. Queue pressure is
  visible in `otelcol_exporter_queue_size` and `otelcol_exporter_queue_capacity`.
- **Observability targets** are watched by `ObservabilityTargetDown`, which fires when a Mimir, Loki,
  Tempo, or Kiali scrape target stays down for 5 minutes.
- **Watchdog** is an always-firing heartbeat. An external monitor should alert when it stops arriving.
  That external watcher is not yet configured, so the heartbeat currently has no consumer.
- **Gatus** probes services from the outside and reports health on the status page. It alerts to Discord.
- **Kromgo** publishes the cluster health badges shown in the repository README.
- **Blackbox exporter** does HTTP and TCP probes that are not covered by the apps.
- **Kiali** shows the service mesh topology.

## Sampling

Applications head-sample traces. The Envoy gateways send 100% of their traces to the daemon collector,
which forwards them to the gateway collector. The gateway then keeps errors, requests slower than 500 ms,
and a 10% random baseline of the rest, and drops the others.

## Alert Routing

Mimir Alertmanager routes alerts to Discord. Mimir's fallback configuration also sends to Discord, so
alerts still arrive if the main Alertmanager configuration fails to load.

## Querying

- Metrics: PromQL in Grafana Explore against Mimir.
- Logs: LogQL in Grafana Explore against Loki. Filter by namespace and app first.
- Traces: search in Tempo by service or trace ID.

## Troubleshooting Pointers

- No metrics for a new app: check that its `PodMonitor` or `ServiceMonitor` has a matching label.
- Missing traces: confirm the app exports OTLP to the daemon collector on port 4317.
- Telemetry gaps across all signals: check the gateway collector first. It is a single replica and every
  signal passes through it. Look at `OtelExporterSendFailing` and `OtelReceiverRefusing`, and at the
  gateway's memory against its 2 GiB limit.
