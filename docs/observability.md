# Observability

The cluster collects metrics, logs, and traces with the OpenTelemetry Operator and stores them in
Mimir, Loki, and Tempo. Grafana provides a single place to explore all three. Mimir evaluates alert
rules and sends notifications to Discord; Gatus checks service health from outside the cluster and
also alerts to Discord.

Collectors receive telemetry from Kubernetes, applications, infrastructure, and approved remote
senders. They forward it through a gateway collector. Keeping storage access at the gateway lets it
apply consistent export handling and make trace sampling decisions with the complete trace. It also
derives request, error, and duration metrics from spans before sampling, so those metrics include
requests whose traces are not kept.

## Collector topology

OTelBin views of the collector configurations:

- [Cluster collector](https://www.otelbin.io/s/80117899ca19aaf31786be37a3a081b23c152be9)
- [Daemon collector](https://www.otelbin.io/s/5e3505c800e1cf5cfa24b5f9908e30099470a83d)
- [Control-plane collector](https://www.otelbin.io/s/667f7e3750493461166c06bcbec870627aa1d0c6)
- [Ingress collector](https://www.otelbin.io/s/8a9a38810088459b0b9b5a5d766e8d67910bdab4)
- [Gateway collector](https://www.otelbin.io/s/040947fc3f48fc6832d40f6e6191e71c35f8cddb)

```mermaid
flowchart LR
    K8S["Kubernetes metrics and events"]
    APPS["Apps and LLM apps (OTLP)"]
    AUDIT["Talos Kubernetes audit logs"]
    NAS["TrueNAS"]
    PG["CNPG PostgreSQL"]
    ETCD["etcd"]
    REMOTE["Approved remote senders"]

    CC["Cluster collector"]
    DC["Daemon collector"]
    CPC["Control-plane collector"]
    IC["Ingress collector"]
    GC["Gateway collector<br/>span metrics and tail sampling"]

    MIMIR[("Mimir<br/>metrics and alerts")]
    LOKI[("Loki<br/>logs and events")]
    TEMPO[("Tempo<br/>traces")]
    GRAF["Grafana"]
    DISCORD["Discord"]

    K8S -->|cluster metrics and events| CC
    K8S -->|node and pod metrics| DC
    NAS --> CC
    PG -->|metrics and query activity| CC
    APPS --> DC
    AUDIT --> DC
    ETCD --> CPC
    REMOTE --> IC

    CC --> GC
    DC --> GC
    CPC -->|metrics| GC
    IC --> GC
    GC -->|metrics| MIMIR
    GC --> LOKI
    GC --> TEMPO
    MIMIR -->|alerts| DISCORD
    MIMIR --> GRAF
    LOKI --> GRAF
    TEMPO --> GRAF
```

The cluster collector handles cluster-wide sources, the daemon collector runs on each node for
node/pod telemetry and application intake, and the control-plane collector gathers etcd metrics.
The ingress collector accepts OTLP from approved external senders. All forward data to the gateway;
the gateway is a shared dependency for telemetry delivery.

## Using the data

- **Metrics:** use PromQL in Grafana Explore with Mimir.
- **Logs:** use LogQL with Loki. Start with namespace and application filters. Loki also contains
  Kubernetes events and Talos audit logs.
- **Traces:** search Tempo by service or trace ID. Application dashboards link to related traces and
  logs where available.
- **Dashboards:** Grafana groups views by platform area, including Kubernetes, networking, storage,
  databases, security, apps, and observability. App-specific dashboards show service health and
  telemetry where available.
- **External health:** use the Gatus status page for endpoint checks. Blackbox probes cover HTTP and
  TCP endpoints that do not expose application metrics.
- **Service mesh:** Kiali shows service topology.

## What is collected

The cluster collects Kubernetes and node health, application telemetry, container logs, Kubernetes
events, Talos audit logs, infrastructure metrics, and telemetry from supported applications. This
includes PostgreSQL metrics and ranked query activity summaries for CloudNativePG clusters. Query
samples containing live SQL parameter values and automatic query plans are not collected. Query text
in activity summaries can still be operationally sensitive.

Each application that exposes metrics needs a scrape monitor selected by the collector. Applications
that provide traces must export OTLP to the cluster collector. Check the app's deployment or its
dashboard when a specific data source is missing.

## Sampling and interpretation

Applications head-sample traces. Envoy gateway traces are also collected. The gateway retains errors,
requests slower than 500 ms, and a 10% baseline sample of other traces. Trace search therefore does
not include every request. Span-derived request metrics are calculated before sampling and help with
triage, but are not unbiased SLO measurements.

## Alerts and operator checks

Mimir alerts are routed to Discord. Gatus reports external check failures to Discord as well. The
Watchdog rule is an always-firing heartbeat; it only detects alerting failure if an external monitor
is configured to notice when the heartbeat stops.

- **An app has no metrics:** check whether its scrape monitor matches the app's Service or Pod and
  whether the app exposes metrics.
- **An app has no traces:** check its OTLP exporter and collector destination.
- **Several signals have gaps:** check collector and backend health. Start with the gateway because
  all collected signals pass through it; then check whether the affected backend is healthy.
- **A collector is falling behind:** inspect collector health and exporter queue pressure in Grafana.
- **A database query is slow:** inspect the ranked PostgreSQL query activity in Loki/Grafana, and use
  the cluster label to identify the source database. Treat query text as operationally sensitive.
