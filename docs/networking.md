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

Cilium is the network reachability boundary. Its L3/L4 policy applies whether or not a pod is in the
ambient mesh, and it is the control that blocks a workload's direct socket to an external destination.
Current namespace-wide default-deny egress baselines cover `agents`, `observability` and `security`;
other namespaces are not implicitly default-deny. Workload-scoped default-deny policies currently
cover OpenCloud, Minecraft, mc-router, the echo server, Bar Assistant, Harbor's portal, exporter, core, jobservice, registry and Trivy, the SMTP relay, Silo's Meilisearch and Redis, Immich Redis, and Argo Rollouts as well. Silo's Meilisearch has no outbound dependency: analytics are disabled, its index is local, and requests arrive from Silo. Silo and Immich each use a single Redis instance with no replication peer or external upstream; client replies remain stateful. OpenCloud allows DNS and only its observed Pocket ID,
app-catalog and update endpoints; Argo Rollouts allows DNS and Kubernetes API access, with ingress
limited to host probes, controller metrics scrapes, and the internal dashboard gateway. The `agents`
baseline now permits only the observed MCP, xDS, tracing, Istiod and Kubernetes API paths. The
`security` baseline allows same-namespace service traffic and explicit cross-namespace
dependencies; `observability` retains its broad cluster-internal allowance while scrape targets are
mapped. Ingress remains selective rather than default-deny cluster-wide. The cluster-wide ambient
host-probe policy preserves kubelet probes when default-deny policies apply.

The comms waypoint applies a Service-targeted DENY policy to Phanpy, retaining only the external
Envoy gateway identity on its public HTTP port.

Skills PostgreSQL uses a workload-scoped egress default-deny for its unmeshed CNPG pods, allowing
cluster DNS, the Kubernetes API, and same-cluster PostgreSQL replication on TCP 5432. Ambient
capture remains disabled for CNPG because it breaks its TLS replication path; host probes and
inbound application connections are unaffected by this egress-only rule.

Silo PostgreSQL has the same unmeshed CNPG replication paths, plus TCP 8000 between CNPG peers for
instance-manager failsafe checks. It also permits configured Barman WAL archives and scheduled
backups to Garage at `10.0.60.15:30188`. Host probes and inbound database, monitoring, and replication
connections remain unchanged.

The observability baseline now limits DNS to cluster-local names; public lookups are allowed only
by the Gatus, Grafana, Kiali and Grafana Operator workload policies that need them. Recent Hubble
flows show the central OpenTelemetry collector scraping endpoints across many namespaces and ports,
so the observability cluster-internal allow remains until those scrape targets are mapped into
service-specific rules. Do not narrow that rule based only on namespace boundaries.

Istio ambient supplies workload identity and HBONE mTLS for enrolled workloads. A waypoint provides
service-level routing and authorization for traffic that Istio knows about; it is not a universal
outbound proxy. For an external service, a `ServiceEntry` makes the destination known to Istio, an
`AuthorizationPolicy` can restrict which mesh principals may use it, and Cilium must still constrain
which endpoints can open the external connection. A `ServiceEntry` alone is not an egress allowlist.

| Egress path | Istio responsibility | Cilium responsibility |
|---|---|---|
| Discord notifications and bot connections from Gatus, Mimir, Redbot, and Minecraft | `ServiceEntry` routes Discord API and Gateway traffic through the egress waypoint; `AuthorizationPolicy` limits callers to those four service accounts and port 443. Minecraft uses strict ambient mTLS; ztunnel authorization admits `mc-router` to the game backend on TCP 25565 and `envoy-external` to the map service on 8080. The games namespace has no waypoint, so these are L4 identity checks. | Namespace policies block direct egress for Gatus and Mimir. Redbot and Minecraft workload policies permit Discord only through ambient waypoints, so direct Internet sockets are dropped. Minecraft also has a direct HTTPS exception for `sessionserver.mojang.com` to support online-mode player authentication. Its Cilium ingress default-deny permits only ambient connections from `mc-router` and `envoy-external`. `mc-router` egress allows DNS, the Minecraft backend, and the default waypoint used for its Kubernetes Service watch. The egress waypoint allows only DNS and Discord HTTPS. |
| Agentgateway to Grafana MCP | An `AuthorizationPolicy` on Grafana MCP allows only the `agentgateway-proxy` service account on port 8000. | The agents baseline allows the observed Grafana HBONE path on 15008 and the Argo CD MCP service on 3001; no general cluster entity is permitted. |
| Grafana | Public dashboard using Pocket ID OIDC, with Loki, Mimir, Tempo, Grafana MCP, and operator integrations. | Ingress is default-denied to the external gateway, Grafana operator, daemon collector, and Grafana MCP over HBONE. Strict ambient mTLS and a workload-scoped caller deny policy require those service identities. Existing egress remains default-denied with explicit Loki/Mimir/Tempo, telemetry, gateway, and Pocket ID egress-waypoint paths. |
| Kiali | Internal service mesh dashboard using Pocket ID OIDC. | Its workload policy allows cluster DNS and routes Pocket ID through the egress waypoint; the waypoint authorizes the Kiali service account to the exact issuer host. |
| Agentgateway to Argo CD MCP | Argo CD MCP is enrolled in ambient; an `AuthorizationPolicy` allows only the `agentgateway-proxy` service account on port 3001. | The agents baseline allows this MCP service path. The MCP's own Cilium egress policy allows DNS and only the Argo CD server endpoint. |
| Gatus external checks | No egress waypoint; internal `darkflame.dev` checks use a `ServiceEntry` to reach `envoy-internal`. | Gatus's workload policy allows the monitored HTTPS names and explicit ICMP targets. |
| Agentgateway LLM providers | The controller's xDS Service is excluded from waypoint routing because the raw gRPC+TLS stream fails through L7 protocol handling. Provider calls do not use the shared external egress waypoint. | The `agents` namespace default-deny allows provider HTTPS only from the agentgateway proxy, with DNS limited to internal services and configured provider names. Proxy ingress is default-denied to the internal Envoy gateway, Grafana MCP, telemetry collectors, and the `10.0.60.0/24` service network for its direct LoadBalancer. |
| Security workloads | Ambient workload identity and the namespace's generated `AuthorizationPolicy` constrain in-mesh callers. | The namespace baseline keeps egress default-denied, allows security-local service traffic, and limits cross-namespace paths to the Kubernetes API, CNPG backup plugin/NAS, daemon telemetry, Istiod, and the default waypoint. Authentik and Pocket ID have workload-specific egress boundaries; Pocket ID retains its exact CIMD FQDN permissions. Vaultwarden has a DNS/waypoint-only egress boundary and a Service-targeted waypoint deny policy for its public gateway. |
| OpenCloud | OpenCloud uses Pocket ID for OIDC. | A workload-scoped default-deny allows DNS and the observed Pocket ID, app-catalog and update redirect hosts; arbitrary external egress is blocked. |
| Argo Rollouts | The controller uses the Kubernetes API and exposes metrics for inbound scraping. The dashboard is disabled. The Argo CD UI extension runs in argocd-server. | Namespace-scoped egress default-deny allows cluster DNS and the Kubernetes API. Ingress default-deny allows host probes to 8080 and the observability collector to controller metrics on 8090. |
| Argo CD server | Uses Pocket ID for OIDC and downloads the pinned rollout UI extension from its GitHub release. | Its workload egress default-deny allows DNS, Redis, the Istio waypoint, Pocket ID, and only `github.com` plus `release-assets.githubusercontent.com` on HTTPS. |
| Echo server | Serves HTTP and scrape metrics; its Service is bound to the default waypoint and strict ambient mTLS is enabled. | A Service-targeted DENY policy at the waypoint retains `envoy-external` and the OTel collector on port 80 while blocking other callers allowed by the namespace default. Cilium egress is default-denied; ingress permits the gateway and collector over HBONE plus the host-probe exception. |
| BentoPDF | Serves a browser-based PDF interface; its Service is bound to the default waypoint and strict ambient mTLS is enabled. | A Service-targeted DENY policy at the waypoint blocks callers other than `envoy-external` on port 8080, overriding the namespace-wide caller grant. Cilium egress is default-denied; ingress permits the gateway over HBONE and keeps the kubelet TCP host-probe exception. |
| Excalidraw | Serves a browser application; strict ambient mTLS and `AuthorizationPolicy` admit only `envoy-external`. | Egress is default-denied. Ingress default-deny permits only `envoy-external` and the shared kubelet host-probe exception. |
| Skills MCP | Serves the internal skills API and uses Pocket ID plus CNPG through ambient waypoints. | Workload egress is default-denied; DNS, the namespace and egress waypoints, and the OTel daemon collector waypoint are the only allowed paths. Strict ambient mTLS remains enabled; a Service-targeted DENY at the waypoint admits only the internal Envoy gateway on Service port 80, overriding the namespace-wide caller grant. The daemon collector accepts OTLP/HTTP on 4318 for its native exporter. |
| DMARC report viewer | Polls the off-cluster Mailcow IMAP service over TLS and serves an internal UI through the default waypoint. | Workload egress is default-denied; DNS and `mail.darkflame.dev:993` are allowed. Strict ambient mTLS remains enabled; a Service-targeted DENY at the waypoint admits only the internal Envoy gateway on port 8080, overriding the namespace-wide caller grant. |
| Gatus | Public status dashboard, internal service checks, PostgreSQL history, and Discord alerts. | Ingress is default-denied to the external and internal Envoy gateways; strict ambient mTLS and a workload-scoped caller deny policy require those gateway identities. Existing egress is default-denied with explicit probe, DNS, API, database, and waypoint paths. |
| Miniflux | Polls user-configured RSS/Atom feeds, uses Pocket ID and CNPG, and exposes scrape metrics. | Workload egress is default-denied; internal service traffic goes through the ambient waypoint, Pocket ID uses the egress waypoint, and direct Internet egress is limited to HTTP/HTTPS for arbitrary feed hosts. Strict ambient mTLS and a Service-targeted waypoint deny policy admit only the internal Envoy gateway and central metrics collector. |
| Immich Server | Photo and video library API, with public access through the external gateway and metrics on dedicated Service ports. | Egress is default-denied except cluster DNS, the media waypoint for mesh-attached PostgreSQL and machine-learning Services, and direct TCP 6379 to the non-meshed Immich Redis. No direct Internet egress was observed or declared. A Service-targeted waypoint DENY admits the external Envoy gateway on 2283 and the central telemetry collector on metrics ports 8081 and 8082. Host probes reach the pod directly and remain outside waypoint authorization. |
| Silo | Internal browser application backed by its own Meilisearch, Redis, and PostgreSQL services, with Pocket ID OIDC, the Silo maintained plugin catalog, and external TV/movie metadata providers. | Egress is default-denied except cluster DNS, the media waypoint for in-cluster backends, and the Istio egress waypoint. The egress waypoint permits the Silo service account to `id.darkflame.dev:443` for OIDC, `raw.githubusercontent.com:443` for the official plugin catalog, and `api.themoviedb.org:443` plus `api4.thetvdb.com:443` for observed metadata lookups. Arbitrary direct Internet egress stays blocked. The `silo-app` Service waypoint admits the observed internal Envoy gateway only, overriding the broader media namespace caller grant. |
| Miniflux PostgreSQL | Three-instance CNPG database with Barman WAL backups to Garage. | Egress is default-denied to cluster DNS, Kubernetes API, same-cluster PostgreSQL peers on 5432, and Garage at `10.0.60.15:30188`. Ingress remains open for Miniflux, replication, metrics, and CNPG probes while those callers are mapped. |
| Bar Assistant | Serves a browser UI and API, uses same-pod Meilisearch, Dragonfly Redis, and Pocket ID OIDC. | API and frontend egress are default-denied separately. Both allow cluster DNS and the ambient waypoint; the API additionally reaches Pocket ID through the egress waypoint. Cilium ingress and waypoint AuthorizationPolicy allow only `envoy-internal`; STRICT ambient mTLS is enabled for API and frontend pods. |
| Bar Assistant Redis | Single-node Dragonfly cache with no configured cluster peer or external upstream. | Egress is default-denied except cluster-local DNS. Redis connections arrive through the default waypoint and replies are stateful. |
| Harbor portal | Serves static browser assets through the public Harbor route. | Portal egress is default-denied except cluster-local DNS; Hubble shows no portal-initiated flows. Ingress behavior is unchanged while Harbor's other component dependencies are mapped. |
| Harbor exporter | Collects health and metrics from Harbor components; Prometheus scrapes its metrics endpoint. | Egress is default-denied to cluster DNS and the default waypoint used for component queries. Ingress remains unchanged for the port 8001 ServiceMonitor scrape. |
| Harbor core | Uses PostgreSQL, Redis, Pocket ID OIDC, and the OTel daemon collector. | Egress is default-denied to cluster DNS, the default waypoint for PostgreSQL/Redis, the egress waypoint for Pocket ID, the daemon collector over HBONE, and `id.darkflame.dev:443` for OIDC. Ingress behavior is unchanged. |
| Harbor jobservice | Runs queued worker jobs using Redis and Harbor internal APIs. | Egress is default-denied to cluster DNS, the default waypoint, the unmeshed Harbor Dragonfly endpoint, and the OTel daemon collector over HBONE. Direct Internet TCP 80/443 remains for user-configured registry replication targets and notification webhooks, whose destinations cannot be finitely enumerated. Ingress behavior is unchanged. |
| Harbor registry | Serves image layers, stores them on its local PVC, uses Redis metadata, and exports traces. | Egress is default-denied to cluster DNS, the default waypoint, unmeshed Harbor Dragonfly on TCP 6379, and the OTel daemon collector over HBONE. The configured filesystem storage needs no direct external object-store path. Ingress behavior is unchanged. |
| Harbor Trivy | Downloads OS and language vulnerability databases from `mirror.gcr.io` and `ghcr.io`, stores scan state in Redis, and uses the Harbor API. | Trivy uses a dedicated service account and egress waypoint. Istio authorizes that principal only to the exact database registry ServiceEntry; Cilium denies direct Internet egress from Trivy and allows the dedicated waypoint DNS, Kubernetes/Istio control, collector, and only those registry FQDNs on TCP 443. The default waypoint remains for internal Harbor traffic. |
| SMTP relay | Accepts SMTP on its internal LoadBalancer and relays queued mail to `mail.darkflame.dev:465`. | Egress is default-denied to cluster DNS and the exact Mailcow FQDN on TCP 465. Port 25 ingress remains open while the shared waypoint callers and possible LAN clients are mapped. |
| Vaultwarden | Public password manager with CNPG storage and SMTP relay notifications. | Excluded from the security namespace's broad cluster egress allowance; workload egress is default-denied except DNS and the security waypoint. Ingress is default-denied to the external Envoy gateway. Strict ambient mTLS and a workload-scoped deny policy admit only the external gateway identity. |
| Atuin | Stores shell history on its local PVC and serves its sync API internally. | Egress is default-denied except cluster DNS; ingress is default-denied to the internal Envoy gateway. Strict ambient mTLS and a Service-targeted waypoint deny policy admit only the internal gateway identity. |
| Forgejo | Code hosting is public through Anubis and also has an internal route; CI runners connect directly. | Forgejo ingress is default-denied to the internal gateway, ambient waypoint, metrics collector, and the CI runner on port 3000. Egress is default-denied except DNS, the default and egress waypoints, its unmeshed PostgreSQL primary and Dragonfly Redis endpoints, and direct Internet TCP 80/443 for arbitrary mirrored repositories and user-managed web integrations. Pocket ID and Authentik OIDC use exact egress-waypoint ServiceEntries with explicit caller identities. Other destinations cannot be finitely enumerated. The Anubis edge shield has DNS/waypoint-only egress, ingress only from `envoy-external`, and strict ambient mTLS with a Service-targeted deny policy at its waypoint. The runner remains an explicit unmeshed CI exception. |
| Forgejo Redis | Single-node Dragonfly cache with no configured cluster peer or external upstream. | Egress is default-denied except cluster-local DNS; replies to Forgejo's direct TCP 6379 client connections are stateful. |
| Forgejo PostgreSQL | Three-instance CNPG cluster with streaming replication and Barman WAL backups to Garage. | Egress is default-denied to cluster DNS, Kubernetes API, same-cluster PostgreSQL peers on 5432, and Garage at `10.0.60.15:30188`. Ingress remains open for Forgejo, replication, metrics, and CNPG probes while those callers are mapped. |
| Nextcloud | Public web access, Authentik OIDC, CNPG, Redis, and scheduled CLI jobs. | The web application pod requires strict ambient mTLS and admits only `envoy-external` plus the central metrics collector. Cilium ingress and egress are default-denied; egress permits cluster DNS, the namespace waypoint, and the egress waypoint for Authentik OIDC. Istio allows only the default service account used by Harbor core, Forgejo, and Nextcloud to the exact Authentik TLS host. Scheduled CLI jobs are not selected by the app policy. |
| Nextcloud PostgreSQL | Three-instance CNPG database with Barman WAL backups to Garage. | Egress is default-denied to cluster DNS, Kubernetes API, same-cluster PostgreSQL peers on 5432, and Garage at `10.0.60.15:30188`. Ingress remains open for Nextcloud, replication, metrics, and CNPG probes while those callers are mapped. |
| GoToSocial PostgreSQL | Three-instance CNPG database with Barman WAL backups to Garage. | Egress is default-denied to cluster DNS, Kubernetes API, same-cluster PostgreSQL peers on 5432, and Garage at `10.0.60.15:30188`. Ingress remains open for GoToSocial, replication, metrics, and CNPG probes while those callers are mapped. |
| Nextcloud cron | Runs queued background jobs with the same database, Redis, and OIDC configuration as the web application. | Egress is separately default-denied to cluster DNS and the default and egress waypoints. The cron pod uses the same shared service configuration, while the existing app policy remains scoped to the web pod. |
| Nextcloud Redis | Single-node Dragonfly cache, opted out of ambient capture for its operator-managed health and control paths. | Egress is default-denied except cluster-local DNS; client connections arrive through the default waypoint and their replies remain stateful. No cluster peer or external upstream is configured. |
| The Lounge | Internal IRC client; its active server is `ircs.kiwicon.org`. | Egress is default-denied except cluster DNS and TCP 6697 to that IRC host. Ingress is default-denied to the internal Envoy gateway; strict ambient mTLS and a Service-targeted waypoint deny rule require the gateway identity. |
| External Secrets | The controller syncs secrets from Infisical and uses the Kubernetes API; the certificate controller uses the API. The webhook accepts admission requests and validates its mounted certificate. | Controller egress is default-denied to DNS, `eu.infisical.com:443`, and the Kubernetes API; certificate-controller egress is limited to the API. Webhook egress is default-denied because no outbound dependency was observed; inbound admission and health-probe traffic remain unaffected. |
| Renovate Operator | Internal UI with Pocket ID OIDC, a public webhook endpoint, and Prometheus metrics. | Cilium ingress is default-denied to the internal/external gateways, Renovate's ambient waypoint, and the OTel collector's direct pod-IP ServiceMonitor scrape over HBONE; the host-probe exception remains. Egress is default-denied to exact Forgejo and Pocket ID DNS names, the Kubernetes API entity, the default and egress waypoints, the internal Envoy gateway on 10443, and TCP 443 to only the configured Forgejo and Pocket ID FQDNs. Its waypoint-bound Service allows the gateway identities on ports 8081 and 8082, and the OTel collector identity on port 8080. Renovate update jobs remain separate and need configured repository/registry egress. |
| Ghost | Public blog and ActivityPub endpoints sharing the app pod. | The `ghost-app` and `ghost-activitypub` Services have separate waypoint-targeted caller deny policies allowing only external Envoy on ports 2368 and 8080 respectively. Direct host health probes remain permitted by Cilium; strict ambient mTLS and the Cilium ingress boundary remain in force. Egress is default-denied except cluster DNS, the comms waypoint, and direct Internet TCP 80/443 for federation. |
| Ghost MySQL | Single in-cluster database used by Ghost; backups use volume snapshots. | Egress is default-denied except cluster-local DNS. Ghost database connections arrive on TCP 3306; ingress remains unchanged. |
| Phanpy | Serves a browser-based ActivityPub client; API calls originate in users' browsers. Its waypoint-bound Service has an `AuthorizationPolicy` allowing only `envoy-external` on HTTP port 80. | Pod egress is default-denied except cluster-local DNS; ingress is default-denied to `envoy-external` over ambient HBONE for the public route. |
| GoToSocial | Public federated social service using Pocket ID and OTel metrics. | The `gotosocial` Service waypoint allows only external Envoy on HTTP/federation port 8080. Metrics on port 9464 are scraped directly from the pod and remain protected by a workload-targeted caller deny plus the Cilium collector ingress exception. Strict ambient mTLS applies to both. Egress is default-denied except cluster DNS, the comms and egress waypoints, the OTel daemon collector, and direct Internet TCP 80/443 for federation. |
| Other workload egress | Ambient identity and waypoints apply only where configured. | Workload Cilium policies provide restrictions where present. The Distribution registry and token service now have workload-scoped egress default-deny; they use local storage and mounted signing keys. Unrestricted namespaces can still have direct external egress. |

When adding a restriction, first scope it to the workload. Keep DNS, Kubernetes API and required
cluster-service paths explicit in a default-deny baseline; grant external destinations to the exact
workload or egress waypoint that needs them. Use Hubble drop and flow data to discover dependencies
before tightening a policy. A previous policy gap blocked backup traffic, so include backup and
application paths in the rollout plan. Avoid a cluster-wide default-deny rollout until dependencies
have been inventoried namespace by namespace.

## Off-cluster Network

- **OPNsense** firewalls and routes the `10.0.60.0/24` network.
- **Pi-hole** serves network-wide DNS for LAN clients.
