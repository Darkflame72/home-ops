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

- Cilium is the L3/L4 boundary for all pods. Default-deny applies selectively as dependencies are mapped; some cluster-internal paths remain broad.
- Public inbound traffic enters through the Cloudflare Tunnel. The router exposes no inbound ports.
- See [Networking](networking.md) for the general network model.

## Admission Policy: Kyverno

[Kyverno](https://kyverno.io) (v1.20) runs in **audit mode**. Its validating and image-verification policies
record violations but do not reject resources, so nothing is blocked at admission today. Results are
shown in [Policy Reporter](https://github.com/kyverno/policy-reporter). The admission controller runs two
replicas behind a PodDisruptionBudget, because its `Fail` webhook on Pods blocks pod creation when it is down.

Most image-signature policies are **disabled**. They were turned off on Kyverno v1.18.2, which reported false
fails for images they don't match. One image-signature policy is enabled as a canary to test
whether v1.20 fixes that. Check its policy reports before enabling the others.

The policies use Kyverno's CEL-based types (`policies.kyverno.io`) and are defined in
`apps/policy/kyverno/policies/`. The live cluster has:

| Type                    | Count | What it does                                                             | Mode  |
|-------------------------|-------|--------------------------------------------------------------------------|-------|
| `ValidatingPolicy`      | 5     | Pinned image tags, no privileged containers, run as non-root, resource requests and limits, registry allowlist | Audit |
| `ImageValidatingPolicy` | 22    | Cosign signature checks, one per workload; 21 disabled, 1 canary (see above) | Audit |
| `MutatingPolicy`       | 3     | Istio ambient namespace labels, OpenTelemetry collector exclusion, waypoint resources | n/a |
| `GeneratingPolicy`      | 23    | Default Istio authorization policies per namespace, dashboards   | n/a   |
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

## Identity and SSO

Authentik and Pocket ID are maintained in parallel during the OIDC migration. Keep the existing provider available until every client has been verified or has an explicit exception. The Pocket ID operator is community-maintained and should remain version-pinned and reviewed on upgrade.

Keep the Pocket ID database, uploads, and stable encryption key recoverable together. Require passkeys for migrated users and preserve an explicit fallback for users who cannot enroll one.

For each OIDC migration, use a distinct client, store confidential secrets outside Git, and verify login, account linking, role/group mapping, logout, token renewal, and rollback before retiring the previous provider.

## Service Mesh: Istio Ambient

Istio ambient provides workload identity and HBONE mTLS to enrolled workloads. Waypoints add service-level authorization where traffic is explicitly routed through them. Mesh-wide mTLS remains permissive by default; enable strict mode only after mapping callers, unmeshed paths, and protocol exceptions.

Cilium remains the L3/L4 boundary, including for meshed workloads. Use Hubble to review flows before and after policy changes. Keep telemetry receiver paths bounded while preserving required ingestion and scrape traffic.

## Runtime Detection: Falco

[Falco](https://falco.org) watches syscalls with the modern eBPF driver. The driver is used because
Talos has no kernel headers, so no kernel module can be built.

- Kubernetes audit events are collected separately (`falco-k8saudit`) and go through Fluent Bit.
- The webhook uses a namespace-local ECDSA P-384 CA and server certificate. Fluent Bit verifies the
  server with the CA certificate; cert-manager rotates both private keys on renewal.
- Alerts are forwarded through Falcosidekick.
- Runtime exceptions are kept narrow and reviewed when detection rules change.

## Upgrade Integrity

Talos and Kubernetes upgrades are rolled out one node at a time by tuppr. A node that fails its health
check stops the rollout.

## Secrets

Application secrets come from Infisical and never sit in Git. See [Secrets](secrets.md).

## Monitoring Security

- Service checks report endpoint availability.
- Audit and runtime events are searchable in the log platform (see [Observability](observability.md)).
