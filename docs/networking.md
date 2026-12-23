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
namespace is not labeled, so infrastructure workloads that run there stay unmeshed. Backends in
unmeshed namespaces still receive plaintext from Envoy.

To publish a service, create an `HTTPRoute` that references one of these gateways and a hostname under
`darkflame.dev`. Attach it to the `https` listener.

Server-side OIDC clients keep their public issuer hostname. Istio `ServiceEntry` objects route
`id.darkflame.dev` through the egress waypoint directly to the in-cluster `envoy-external` TLS
service, avoiding the Cloudflare edge while preserving the public route and hostname. Pi-hole
publishes Gateway API routes directly to the matching LAN gateway address: external routes use
`envoy-external`, while internal-only routes use `envoy-internal`. The `home-operations.com/pihole`
label selects the intended route when a hostname is attached to both gateways. LAN clients therefore
bypass Cloudflare without losing DNS for internal-only services. `auth.darkflame.dev` uses the
internal gateway route for its authorized in-cluster clients.

Envoy's telemetry is sent to the daemon OpenTelemetry collector, with tracing sampled at 100% at the
edge (the gateway collector then tail-samples; see [Observability](observability.md)).

## Public Access: Cloudflare Tunnel

- The tunnel client runs as a Deployment with two replicas, spread across nodes by pod anti-affinity.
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

Cilium enforces L3/L4 policy for every pod. Istio ambient provides workload identity and mTLS where enabled; waypoints provide service-level authorization. Use Hubble and service health checks before and after policy changes. Keep required DNS, API, database, telemetry, backup, probe, and external paths explicit. Certificate controllers are scoped to their API and issuance providers; the DNS controller is limited to the cluster API and configured provider API. Tunnel egress is limited to DNS, the external gateway origin, and QUIC/UDP 7844 to Cloudflare edges. Static web services without runtime dependencies allow cluster DNS and stateful replies to gateway traffic and host probes. Source-control services accept user-configured repository and integration URLs, so external destinations are not finite; direct egress is limited to TCP 80/443 and an Istio waypoint path. The central telemetry collector discovers scrape targets from pod annotations, ServiceMonitors, database labels, and Kubernetes/control-plane receivers; Hubble observes targets across namespaces and node addresses on varied ports, so its cluster-wide scrape reach stays open until those dynamic targets and ports can be preserved explicitly.

Repeated workload policies use the `charts/network-policy` Helm chart. Each adopting app commits only its
`network.yaml` Helm values and references the chart from its Argo CD Application; Argo CD renders the
native Cilium and Istio resources at sync time. The release namespace supplies the resource namespace.
Exact Cilium hostname entries automatically include the Kubernetes search-domain variants for the
release namespace, `svc.cluster.local`, and `cluster.local`; app values only need the canonical host.
CI lints the chart and renders every committed values file. Keep policies with workload-specific shapes
in app manifests until the shared chart can represent them without changing their allowed traffic.

## Off-cluster Network

- **OPNsense** firewalls and routes the `10.0.60.0/24` network.
- **Pi-hole** serves network-wide DNS for LAN clients.
