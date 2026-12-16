# Security

Security is layered: the node OS, the network, admission policy, identity, runtime detection, and
secret handling.

Each layer is a separate control, so a failure in one does not expose everything else.

```mermaid
flowchart TB
    NET["Network<br/>Cilium policies, only the Cloudflare Tunnel ingresses"] --> ADM["Admission<br/>Kyverno policies (audit mode), cosign checks mostly disabled"]
    ADM --> MESH["Mesh<br/>Istio ambient waypoint in security"]
    MESH --> ID["Identity<br/>Authentik SSO with MFA for admins"]
    ID --> RUN["Runtime<br/>Falco eBPF detection"]
    RUN --> SEC["Secrets<br/>Infisical via External Secrets, SOPS in Git"]
```

## Node OS

- Talos Linux has no SSH, no shell and no package manager. Nodes are managed only through the Talos
  API, with `talosctl` and the configs described in [Hardware](hardware.md).
- Upgrades are automated and wait for node health (see [Cluster Overview](cluster.md#upgrades)).

## Network Isolation

- Cilium provides the L3/L4 enforcement boundary, including for unmeshed workloads. Egress default-deny
  is active in selected namespaces and application policies; most namespaces do not yet have a general
  default-deny policy, and existing rules still permit broad cluster-internal traffic. OpenCloud now
  has a workload-scoped default-deny policy for DNS and its observed Pocket ID and update service paths.
  Argo Rollouts has default-deny ingress and egress with observed DNS, Kubernetes API, probe, and
  metrics paths; its dashboard is disabled. Argo CD server egress permits only the Pocket ID issuer
  and pinned rollout extension release hosts in addition to cluster dependencies. Grafana is excluded from the observability namespace's broad cluster
  egress allowance and permits only observed DNS, telemetry backends, its collector, and the Envoy
  external gateway; Pocket ID retains its scoped FQDN rule. Redbot and Minecraft have workload-scoped
  egress default-deny policies; Discord uses the ambient egress waypoint, and Minecraft has a narrow
  Mojang session-service exception for online-mode authentication. `mc-router` can reach only DNS,
  the Minecraft backend, and the default waypoint used for its read-only Kubernetes Service watch.
  Minecraft ingress is also default-denied, its backend requires strict ambient mTLS, and its public
  map route is authorized to the external Envoy gateway identity. The echo server, BentoPDF and
  Excalidraw require strict ambient mTLS and workload-specific caller identities. Their Cilium
  ingress and egress default-deny policies allow only the external routes, the echo scrape, and
  shared host probes. Skills MCP and the DMARC viewer now have workload-scoped default-deny
  boundaries and strict ambient mTLS; Skills MCP admits only the internal gateway identity, and
  the DMARC viewer permits only the off-cluster IMAP TLS endpoint. Miniflux is default-denied
  except for its internal waypoint, DNS, and web-only Internet egress required for user-configured
  feeds; its HTTP endpoint requires the internal gateway or metrics collector identity. Vaultwarden
  is excluded from the security namespace's broad cluster egress allowance, with only DNS and its
  waypoint permitted directly; strict mTLS and an explicit caller deny leave the external gateway
  as the only inbound application identity. Nextcloud's web application has strict mTLS and a
  workload-specific caller restriction while its scheduled CLI jobs retain their existing paths.
- Public traffic only enters through the Cloudflare Tunnel to `envoy-external`. The router exposes no
  inbound ports.
- See [Networking](networking.md) for the full path.

## Admission Policy: Kyverno

[Kyverno](https://kyverno.io) (v1.20) runs in **audit mode**. Its validating and image-verification policies
record violations but do not reject resources, so nothing is blocked at admission today. Results are
shown in [Policy Reporter](https://github.com/kyverno/policy-reporter). The admission controller runs two
replicas behind a PodDisruptionBudget, because its `Fail` webhook on Pods blocks pod creation when it is down.

Most image-signature policies are **disabled**. They were turned off on Kyverno v1.18.2, which reported false
fails for images they don't match. One is re-enabled as a canary (`verify-image-signatures-argocd`) to test
whether v1.20 fixes that. Check its policy reports before enabling the others.

The policies use Kyverno's CEL-based types (`policies.kyverno.io`) and are defined in
`apps/policy/kyverno/policies/`. The live cluster has:

| Type                    | Count | What it does                                                             | Mode  |
|-------------------------|-------|--------------------------------------------------------------------------|-------|
| `ValidatingPolicy`      | 5     | Pinned image tags, no privileged containers, run as non-root, resource requests and limits, registry allowlist | Audit |
| `ImageValidatingPolicy` | 22    | Cosign signature checks, one per workload; 21 disabled, 1 canary (see above) | Audit |
| `MutatingPolicy`       | 3     | Istio ambient namespace labels, OpenTelemetry collector exclusion, waypoint resources | n/a |
| `GeneratingPolicy`      | 23    | Default Istio authorization policies per namespace, Grafana dashboards   | n/a   |
| `PolicyException`       | 24    | Exemptions for infrastructure workloads, all in the `policy` namespace   | n/a   |

Policy Reporter filters out Pods, ReplicaSets and Jobs, so a violation is reported once, against the
resource that owns it.

### Moving a policy to enforce

Switching a policy to enforcement changes what the cluster rejects, so do it in this order:

1. Check Policy Reporter for every current violation of that policy.
2. Fix the workloads, or add a `PolicyException` for the ones that must stay as they are.
3. Change `validationActions` from `Audit` to `Deny` in the policy file, then commit.

Test on one namespace first. A past policy change blocked all pod creation during a rollout and slowed
recovery, so don't enforce a policy cluster-wide in one step.

## Identity and SSO: Authentik to Pocket ID

Authentik remains the active identity provider while Pocket ID is introduced alongside it. Pocket ID
is deployed through Argo CD and the community [Pocket ID Operator](https://github.com/aclerici38/pocket-id-operator),
which manages the Pocket ID instance and can reconcile users, groups and OIDC clients from Kubernetes
resources. The operator is community-maintained and must be version-pinned and reviewed when upgraded.

- Pocket ID is served at `id.darkflame.dev`; Authentik remains at `auth.darkflame.dev` during the
  migration. No application changes provider until that app's login, account linking and authorization
  have been checked.
- Pocket ID v3.1.0 and operator chart 1.1.0 are pinned in Git. Pocket ID uses the existing CNPG and
  Barman backup path; its database, uploads and stable encryption key must be recoverable together.
- Pocket ID treats new email addresses as verified (`EMAILS_VERIFIED=true`); SMTP remains available
  for other messages, but sign-in does not depend on email verification.
- The encryption key is sourced from Infisical at `/pocket-id/encryption-key`. Provision that value
  before the first Argo CD sync and preserve it across restores.
- The initial Pocket ID operator configuration intentionally contains no managed users, groups or
  OIDC clients. Create and verify the bootstrap administrator and passkey in the Pocket ID UI first.
  Add declarative user and group resources only after confirming account identity and membership.
- Passkeys are required for migrated users. Authentik's privileged-group MFA policy allows TOTP,
  WebAuthn or static factors, so users who cannot enroll a Pocket ID passkey must remain on Authentik
  until an explicit per-service exception or replacement is chosen.

### Migration inventory

Use these states when tracking the migration: **unassessed**, **configured**, **verified** and
**exception**. Keep Authentik configured until every consumer is verified or has an explicit exception
decision.

| Wave | Consumers | Checks before cutover |
|---|---|---|
| First cutover (login and read verified) | skills-mcp | Write scope, account linking, rejection of admin scope, and Admins-only access policy |
| Pilot | Miniflux, Grafana, Kiali | Login, account linking, group/role behavior, logout and token renewal |
| Standard OIDC | GoToSocial, Immich, Mailcow, Nextcloud, Renovate, Silo, Argo CD | App-specific callback, user linking, access and admin role behavior |
| Manual compatibility review | Forgejo, Harbor, OpenCloud, Bar Assistant, Jellyfin | Forgejo/Harbor group roles; OpenCloud custom claims and client flows; Bar Assistant's Authentik-specific configuration; Jellyfin access behavior |

For each app, create a distinct Pocket ID client or configure its supported CIMD flow, update the
issuer, discovery URL, callback, scopes and role/group mapping, and place any confidential client
secret in Infisical/External Secrets. Do not reuse Authentik client secrets. Test a rollback to the
Authentik configuration before marking the app verified. Services that cannot move are decided
individually and may remain on Authentik.

The skills-mcp cutover uses a public PKCE client, a resource-specific API audience at
`https://skills.darkflame.dev/mcp`, and read/write permissions. Codex CIMD is enabled for its stable
metadata document only; CIMD clients are not granted `skills:admin`. Codex sign-in and skill reads
are verified; verify write behavior and the former Authentik Admins-only restriction against Pocket
ID's group policy. The Authentik application, provider and custom scope mappings are retired.

Miniflux is verified with Pocket ID and the existing user linked successfully. Its Pocket ID client
remains restricted to the `Miniflux Admins` group, whose membership is managed in Pocket ID. Its
Authentik application and provider are retired.
Grafana is verified with Pocket ID; the existing account was linked by email on first login. Signup
remains disabled and access is restricted to the dedicated Grafana admins group. Email lookup is now
disabled, and the Authentik Grafana provider, application and policy binding are removed. Authentik
remains active for Forgejo and Nextcloud.
Kiali is verified with Pocket ID and access restricted to the `Kiali Admins` group. Its Authentik
provider, application and access binding have been removed. Kiali uses the Pocket ID username for
display and does not maintain a separate application account.
GoToSocial is verified with Pocket ID and login restricted to the `GoToSocial Admins` group. The
existing account linked successfully, email-based linking is disabled, and its Authentik provider,
application and access binding have been removed. Registration remains closed.
Immich's Pocket ID client is restricted to its `family` and `friends` access groups. Immich v3.4.2
does not support the newer OAuth environment overrides, so configure its issuer, client ID, client
secret, scopes and disabled auto-registration in Administration → Settings → OAuth Authentication.
Then link Pocket ID to the existing Immich account from its authenticated session before signing out.
Forgejo is being added as a second login source while Authentik remains available. Its Pocket ID
`forgejo` claim maps Pocket ID groups `user`, `admin` and `restricted` to Forgejo's existing role
claim. Users should link Pocket ID from an existing Forgejo session; automatic account creation stays
disabled until all existing Forgejo users have linked. Forgejo and Nextcloud have other users, so keep
their Authentik configuration available until each person's account is linked.

Silo is moved to Pocket ID. Its Authentik application, provider and app-specific group are retired.

Renovate uses Pocket ID with the existing administrator in `renovate-admins`; login is verified. Its
Authentik application and provider are retired.

Mailcow is verified with Pocket ID Generic-OIDC and access is restricted to `mailcow-admins`. The
existing mailbox uses Generic-OIDC, and automatic mailbox creation remains disabled. The Mailcow
Authentik application and provider are retired; the Authentik service stays enabled for Forgejo and
Nextcloud. Mailcow retains the SQL password when the authentication source changes, so it remains
available for rollback.

Argo CD uses Pocket ID. The `argocd-admins` group maps to `role:admin`, and PKCE is enabled. Its
Authentik application, provider and custom group scope mapping are retired.

Bar Assistant and OpenCloud use Pocket ID; their Authentik applications and providers are retired.
Old client values remain in Infisical for rollback, but are no longer synced into workloads.

Keep the Authentik service, database, backups and shared recovery flows until the remaining consumers
are migrated. Forgejo and Nextcloud have other users and keep both providers until every person links
their Pocket ID identity. Immich uses password-based login and its unused Authentik application and
provider are retired. Harbor is verified with Pocket ID and its Authentik application and provider are
retired. Infisical still retains old client secrets for rollback; the unused secrets are no longer
synchronized into the Authentik or app workloads.

The replacement registry at `cr.darkflame.dev` uses CNCF Distribution's bearer-token authentication
flow. The `distribution-auth` ExternalSecret supplies the signing certificate and bcrypt hashes for
two robot accounts: `ci-push` can push and pull, and `kube-pull` can only pull. The auth service denies
access by default. Workloads use a namespace-local `distribution-kube-pull` image pull secret. CI
uses the `ci-push` credential from Infisical in its own secret store. See [Secrets](secrets.md) for
the required Infisical entries.

## Service Mesh: Istio Ambient

Istio runs in ambient mode, with the control plane in `istio-system` (istiod, ztunnel and istio-cni).
Meshed namespaces are `media`, `security`, `comms`, `default`, `agents`, `observability`, `renovate`
and `istio-egress`. Their labels come from the Kyverno `istio-ambient-namespace-labels` allow-list.
`network` is not labeled. The Envoy gateway pods are enrolled per pod, as are
`argocd-server` and the Argo CD MCP service. Namespaces with a namespace-wide waypoint add L7 policy on
top of mTLS. Mesh-wide telemetry is set in istiod. Ambient mTLS remains permissive by default; no
mesh-wide strict-mTLS policy is applied because known unmeshed callers and protocol exceptions still need
flow review. Strict mTLS is enabled on the exposed Authentik and Pocket ID servers and the previously
selected Argo CD, Grafana MCP and Renovate operator workloads. The Discord egress ServiceEntry has
waypoint authorization limited to the Gatus, Mimir Alertmanager, Redbot and Minecraft workload identities.

The observability namespace retains an `allow-unmeshed-network-ingress` exception for ports 8080,
9090 and 3100. Hubble identifies the host-probe source as `169.254.7.127`; the policy now permits
those ports only from that address. Tempo uses a separate workload-scoped rule for its kubelet probe
on port 3200. The namespace `default-allow` policy permits same-namespace callers
and only the `envoy-external` and `envoy-internal` service accounts from `network`.

The OpenTelemetry daemon and gateway collectors use ambient for outbound traffic, but bypass inbound
capture so their direct OTLP receivers continue to accept meshed and unmeshed senders. Dedicated
Cilium policies restrict those bypassed receiver ports to cluster traffic; self-telemetry scraping is
limited to the observability namespace. Istio also has a workload-scoped rule for meshed telemetry
senders from the ambient application namespaces, limited to OTLP ports 4317 and 4318. Cilium allows
HBONE on port 15008 from the expected ambient senders. Host-networked control-plane collectors reach
the gateway on OTLP/gRPC port 4317 through the observed `kube-apiserver` entity. This preserves Istio
workload identity for collector scrapes to Mimir while Cilium guards the plaintext receiver paths.
Hubble is enabled to support the remaining policy review; check ztunnel rejections and Hubble flows
before tightening the remaining namespace rules or enabling strict mTLS.

## Runtime Detection: Falco

[Falco](https://falco.org) watches syscalls with the modern eBPF driver. The driver is used because
Talos has no kernel headers, so no kernel module can be built.

- Kubernetes audit events are collected separately (`falco-k8saudit`) and go through Fluent Bit.
- The webhook uses a namespace-local ECDSA P-384 CA and server certificate. Fluent Bit verifies the
  server with the CA certificate; cert-manager rotates both private keys on renewal.
- Alerts are forwarded through Falcosidekick.
- Known-noisy behavior from CI runners and CNPG backups is silenced in the rules. Each silence should be
  narrow.

## Upgrade Integrity

Talos and Kubernetes upgrades are rolled out one node at a time by tuppr. A node that fails its health
check stops the rollout.

## Secrets

Application secrets come from Infisical and never sit in Git. See [Secrets](secrets.md).

## Monitoring Security

- Gatus checks endpoints from outside the cluster and alerts to Discord.
- Audit and Falco events are searchable in Loki (see [Observability](observability.md)).
