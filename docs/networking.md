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
  Its egress is limited to the Kubernetes API and the configured Pi-hole API at `192.168.1.2:443`;
  the provider address is a literal IP, so it has no observed DNS dependency.

Records are created from `HTTPRoute` and `Gateway` annotations. Manual `DNSEndpoint` objects are used
only for fixed records such as the tunnel CNAME.

## Certificates

- cert-manager issues certificates with Let's Encrypt, through the `letsencrypt-production`
  `ClusterIssuer`.
- A wildcard certificate covers `darkflame.dev` and `*.darkflame.dev`. It is stored in the
  `darkflame-dev-production-tls` secret and used by the gateways. Its private key is ECDSA P-384 and
  is rotated on renewal.
- The shared Envoy `ClientTrafficPolicy` requires TLS 1.2 or newer for both gateways.

## Cluster DNS

CoreDNS serves in-cluster names. Its upstream forwarders are configured in `apps/kube-system/coredns/`.

## Network Policy

Cilium enforces L3/L4 policy for every pod. Istio ambient provides workload identity and mTLS where enabled; waypoints provide service-level authorization. Use Hubble and application health checks before and after policy changes. Keep required DNS, API, database, telemetry, backup, probe, and external paths explicit. Cert-manager controller egress is scoped to its API, ACME, Cloudflare, and DNS-over-HTTPS dependencies; its webhook is limited to DNS and the API. ExternalDNS is scoped to the Kubernetes API and `api.cloudflare.com:443` for the configured `darkflame.dev` zone. Cloudflare Tunnel egress is limited to DNS, the external Envoy origin, and QUIC/UDP 7844 to Cloudflare edges. BentoPDF and the echo server have no runtime egress dependencies; their egress is limited to cluster DNS while Cilium permits stateful replies to public gateway traffic and host probes. Forgejo accepts user-configured repository and integration URLs, so its external destinations are not finite; direct egress is limited to TCP 80/443 and its Istio waypoint path. The central OpenTelemetry collector discovers scrape targets from pod annotations, ServiceMonitors, CNPG labels, and Kubernetes/control-plane receivers; Hubble currently observes targets across namespaces and node addresses on varied ports, so its cluster-wide scrape reach stays open until those dynamic targets and ports can be preserved explicitly.

## Off-cluster Network

- **OPNsense** firewalls and routes the `10.0.60.0/24` network.
- **Pi-hole** serves network-wide DNS for LAN clients.
