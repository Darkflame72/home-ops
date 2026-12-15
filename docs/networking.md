# Networking

## Overview

```mermaid
flowchart LR
    NET["Internet"] --> CF["Cloudflare edge"]
    CF -->|QUIC tunnel| CFD["cloudflared<br/>2 replicas"]
    CFD --> EXT["envoy-external<br/>Gateway"]
    LAN["LAN clients"] --> INT["envoy-internal<br/>Gateway"]
    LAN -->|DNS| PIHOLE["Pi-hole"]
    EXT --> SVC["Services via HTTPRoute"]
    INT --> SVC
```

## Pod Networking: Cilium

- Cilium is the CNI, using native routing with the pod CIDR `10.42.0.0/16`.
- It replaces kube-proxy, so Service routing is handled by eBPF.
- Cilium handles L2 announcements and load-balancer IP allocation. Its Gateway API controller is
  disabled; Envoy Gateway and Istio own the GatewayClasses used by this cluster.
- Hubble and Relay expose cluster-wide flow visibility. Hubble metrics are scraped by Prometheus.

## Gateway API: Envoy Gateway

Envoy Gateway implements the Kubernetes Gateway API. Its `GatewayClass` is `envoy`, and it runs two
replicas. Two shared gateways are defined in the `network` namespace:

| Gateway          | Reachable from       | How traffic gets in                       |
|------------------|----------------------|-------------------------------------------|
| `envoy-external` | Internet             | Cloudflare Tunnel to `external.darkflame.dev` |
| `envoy-internal` | LAN only             | Direct to the gateway's LAN address        |

The Envoy proxy pods are enrolled in the Istio ambient mesh with a pod-level label
(`istio.io/dataplane-mode: ambient`, set through `EnvoyProxy` `pod.labels`). Traffic from Envoy to
meshed backends is HBONE mTLS via ztunnel, and waypoints enforce authorization. The `network`
namespace is not labeled, so cloudflared, external-dns and the other `network` pods stay unmeshed.
`argocd-server` is also enrolled, with a pod-level label in `server.podLabels`. Its routes have a
BackendTrafficPolicy that retries upstream resets, because Envoy otherwise reuses connections that
ztunnel closes. Backends in unmeshed namespaces (for example `kopiur-system`, `games`) still receive
plaintext from Envoy.

To publish an app, create an `HTTPRoute` that references one of these gateways and a hostname under
`darkflame.dev`. Attach it to the `https` listener.

Envoy's telemetry is sent to the daemon OpenTelemetry collector, with tracing sampled at 100% at the
edge (the gateway collector then tail-samples; see [Observability](observability.md)).

## Public Access: Cloudflare Tunnel

- `cloudflared` runs as a Deployment with two replicas, spread across nodes by pod anti-affinity.
- It uses QUIC with post-quantum key exchange enabled. Two replicas keep the tunnel up if one node's
  UDP path degrades.
- Tunnel credentials come from an ExternalSecret (see [Secrets](secrets.md)).
- No inbound ports are opened on the router.

## DNS

Two external-dns instances keep records up to date:

- **cloudflare-dns**: Public records in Cloudflare. Targets the Cloudflare Tunnel hostname for
  `external.darkflame.dev`.
- **pihole-dns**: Internal records in Pi-hole, so LAN clients resolve services to `envoy-internal`.

Records are created from `HTTPRoute` and `Gateway` annotations. Manual `DNSEndpoint` objects are used
only for fixed records such as the tunnel CNAME.

## Certificates

- cert-manager issues certificates with Let's Encrypt, through the `letsencrypt-production`
  `ClusterIssuer`.
- A wildcard certificate covers `darkflame.dev` and `*.darkflame.dev`. It is stored in the
  `darkflame-dev-production-tls` secret and used by the gateways.

## Cluster DNS

CoreDNS serves in-cluster names. Its upstream forwarders are configured in `apps/kube-system/coredns/`.

## Network Policy

Cilium enforces selected workload egress policies in `agents`, `observability` and `security`, plus
several application-specific policies. Those policies currently allow cluster-internal traffic broadly;
external destinations are narrowed to workload selectors. Ingress is still selective rather than
default-deny cluster-wide. The cluster-wide ambient host-probe policy preserves kubelet probes when
default-deny policies apply. A policy gap previously blocked backup traffic, so check backup and
application paths after every network-policy change.

Istio ambient supplies workload identity and HBONE mTLS for enrolled workloads. Waypoints enforce L7
authorization where configured. A dedicated egress waypoint handles Discord traffic from Gatus and
Mimir Alertmanager; Cilium allows the external connection from that waypoint and blocks those workloads'
direct Discord egress. Other external paths remain controlled by their workload Cilium policies or are
not yet restricted. Do not treat `ServiceEntry` alone as an egress allowlist.

## Off-cluster Network

- **OPNsense** firewalls and routes the `10.0.60.0/24` network.
- **Pi-hole** serves network-wide DNS for LAN clients.
