# Kubernetes Cluster Setup Guide

This guide builds the cluster from bare Talos nodes to a fully GitOps-managed cluster. Three tools do
the work, in this order:

1. **topf** builds the Talos machines and the Kubernetes control plane.
2. **helmfile** installs, once and by hand, the few components ArgoCD depends on or cannot install
   itself: networking, DNS, secrets, and ArgoCD.
3. **ArgoCD** takes over everything else and reconciles it from Git for the rest of the cluster's life.

The handover happens when ArgoCD's root objects are applied. From then on, Git is the only input.

## Prerequisites

- [topf](https://github.com/postfinance/topf) installed
- [kubectl](https://kubernetes.io/docs/tasks/tools/) installed
- [helmfile](https://github.com/helmfile/helmfile) installed
- Access to the hardware nodes (8 nodes total: 3 control plane, 5 workers)
- Infisical account with Universal Auth credentials configured

## Cluster Architecture

- **Control Plane Nodes**: 3 nodes (k8s-1, k8s-3, k8s-5)
- **Worker Nodes**: 5 nodes (k8s-2, k8s-6, k8s-7, k8s-8, k8s-9)
- **VIP Address**: 10.0.60.10
- **Network**: 10.0.60.0/24

## How It Fits Together

### Flow

```mermaid
flowchart TD
    subgraph P1["1 · Talos (by hand, topf)"]
        T1["topf apply --auto-bootstrap<br/>machine configs and control plane"]
    end
    subgraph P2["2 · Seed secret (by hand, kubectl)"]
        S1["universal-auth-credentials<br/>in the external-secrets namespace"]
    end
    subgraph P3["3 · Helmfile (by hand, one-shot)"]
        H1["CRDs: envoy-gateway and ServiceMonitor"]
        H2["Cilium, CoreDNS, Spegel<br/>External Secrets Operator"]
        H3["ClusterSecretStore infisical"]
        H4["ArgoCD Helm release (bootstrap/argo.yaml)"]
    end
    subgraph P4["4 · Root objects (by hand, last manual apply)"]
        R1["kubectl apply -n argocd -k argocd/settings<br/>projects, apps, repositories, private-apps, AppProject home-ops"]
    end
    subgraph P5["5 · ArgoCD owns the cluster (GitOps, ongoing)"]
        A1["apps root reads argocd/apps recursively"] --> A2["One Application per app, in sync-wave order"]
        A2 --> A3["Each Application renders its chart<br/>plus apps/&lt;namespace&gt;/&lt;app&gt; values"]
    end

    T1 --> S1 --> H1 --> H2 --> H3 --> H4 --> R1 --> A1
    H2 -. "handover: adopted by Cilium, CoreDNS, Spegel and external-secrets Applications (waves -4 and -3)" .-> A2
    H4 -. "handover: adopted by the argo Application (wave 3)" .-> A2
```

### Who owns what

| Component | Installed by | Owned after handover by | Sync wave | Notes |
|-----------|--------------|-------------------------|-----------|-------|
| Talos machine configs and control plane | `topf` | `topf`, by hand | n/a | ArgoCD never manages this. Changes go through `topf apply`. |
| Universal Auth secret | `kubectl` | Nobody. It is the only secret created by hand. | n/a | Provides the credentials ESO needs to reach Infisical |
| Cilium | helmfile | `cilium` Application | -4 | Same release name and chart version (1.20.5) |
| CoreDNS | helmfile | `coredns` Application | -4 | Same release name and chart version (1.50.8) |
| Spegel | helmfile | `spegel` Application | 0 | Same release name and chart version (0.8.2) |
| External Secrets Operator | helmfile | `external-secrets` Application | -3 | Same release name and chart version (2.15.0) |
| `infisical` ClusterSecretStore | `kubectl` | `external-secrets` Application | -3 | The manifest lives in `apps/external-secrets/external-secrets/config/`, so Git keeps it current |
| Envoy Gateway and ServiceMonitor CRDs | `kubectl` from `helmfile template` | The Application that ships each chart | 0 and later | The chart adopts its CRDs on first sync |
| ArgoCD | helmfile (`bootstrap/argo.yaml`) | `argo` Application, which manages itself | 3 | Same release name (`argocd`) and chart version (10.20.4) |
| AppProject `home-ops` and roots `projects`, `apps`, `repositories`, `private-apps` | `kubectl apply -k argocd/settings` | ArgoCD. The `projects` Application reads `argocd/settings`, which includes itself. | 1 and 2 | `apps` reads `argocd/apps` recursively |
| Every other app | n/a | ArgoCD, through the `apps` root | -4 to 5 | Each app is one file in `argocd/apps/<namespace>/` |

Sync waves are set with `argocd.argoproj.io/sync-wave` on each Application. ArgoCD applies the
lowest wave first and waits for it to become `Healthy` before starting the next, so one stuck early
wave holds back everything after it. To check the current order:

```bash
kubectl get applications -n argocd \
  -o custom-columns=NAME:.metadata.name,WAVE:.metadata.annotations.argocd\\.argoproj\\.io/sync-wave
```

## Installation Steps

Phases 1 and 2 run on the machines. Steps 2 onward run from the repository root unless a step says
otherwise.

### 1. Setup Talos and Nodes

Ensure Talos is installed on your local machine by following the [official installation instructions](https://www.talos.dev/latest/introduction/getting-started/).

All Talos commands are run from the `talos/` directory.

#### 1. Review the Talos Configuration

Render the machine configs from `topf.yaml` and the `patches/` tree for inspection (writes to
`output/`, gitignored — contains plaintext secrets, never commit it):

```bash
topf render
```

#### 2. Apply Talos Configuration and Bootstrap

Check what would change against the live cluster first, then apply for real. `--auto-bootstrap`
bootstraps the Kubernetes control plane automatically once nodes are ready:

```bash
topf apply --dry-run
topf apply --auto-bootstrap
```

Wait for the cluster to initialize. Nodes stay `NotReady` until Cilium runs, because there is no CNI
yet. You can check the status with:

```bash
kubectl get nodes
```

### 2. Bootstrap Cluster

#### 1. Configure External Secrets (only manual secret)

Create the `external-secrets` namespace (helm will also create it, but this ensures the manual secret can be applied first):

```bash
kubectl create namespace external-secrets --dry-run=client -o yaml | kubectl apply -f -
```

Create the Infisical Universal Auth credentials secret **in the `external-secrets` namespace**. This is the only manual secret required; all other secrets are provisioned by External Secrets from Infisical.

```yaml
apiVersion: v1
kind: Secret
metadata:
  name: universal-auth-credentials
  namespace: external-secrets
type: Opaque
stringData:
  clientId: <your-client-id>
  clientSecret: <your-client-secret>
```

Apply the credentials:

```bash
kubectl apply -f infisical-credentials.yaml
```

#### 2. Install Custom Resource Definitions (CRDs)

Extract and install the CRDs that the early components need, before any chart that would ship them
(Envoy Gateway and the monitoring CRDs):

```bash
helmfile -f bootstrap/crds.yaml template -q \
  | yq ea 'select(.kind == "CustomResourceDefinition" and (.spec.group != "monitoring.coreos.com" or .spec.names.kind == "ServiceMonitor"))' \
  | kubectl apply --server-side --field-manager bootstrap --force-conflicts -f -
```

The `yq` filter keeps every CRD from `envoy-gateway`, but only `ServiceMonitor` from
`prometheus-operator-crds` (its CRDs are all group `monitoring.coreos.com`) - that's the only kind
anything needs this early (see the comments in `bootstrap/crds.yaml`). This step used to filter via
each release's own `postRenderer: bash`, but Helm v4 turned `--post-renderer` into a plugin-only
mechanism (a bare command name like `bash` is no longer resolved from `PATH`), so the filtering now
happens here instead, once, across the combined output of every release.

#### 3. Bootstrap Core Applications

Install core cluster components (Cilium, CoreDNS, Spegel, External Secrets):

```bash
helmfile -f bootstrap/helmfile.yaml sync
```

Wait for all core components to be ready:

```bash
kubectl get pods -A
```

#### 4. Setup external secrets

```bash
kubectl apply -f apps/external-secrets/external-secrets/config/infisical.yaml
```

ArgoCD later reconciles this same manifest from Git through the `external-secrets` Application.

#### 5. Install ArgoCD and hand over

Install the ArgoCD Helm release, then apply the root objects. This second apply is the handover:
ArgoCD creates the AppProject and the `apps` root, which reads `argocd/apps` and takes over every
component.

```bash
helmfile -f bootstrap/argo.yaml sync
kubectl apply -n argocd -k argocd/settings
```

Handover sequence:

```mermaid
sequenceDiagram
    autonumber
    actor Op as Operator
    participant Helm as helmfile
    participant K as Cluster API
    participant Argo as ArgoCD
    participant Git as home-ops repo

    Op->>Helm: helmfile -f bootstrap/helmfile.yaml sync
    Helm->>K: Helm releases: Cilium, CoreDNS, Spegel, External Secrets
    Op->>Helm: helmfile -f bootstrap/argo.yaml sync
    Helm->>K: Helm release argocd
    Op->>K: kubectl apply -n argocd -k argocd/settings
    Note over Op,K: Handover. Git is the only input from here.
    Argo->>Git: read argocd/settings
    Argo->>K: create projects, apps, repositories, private-apps and AppProject home-ops
    Argo->>Git: read argocd/apps recursively
    Argo->>K: create one Application per app
    Argo->>K: wave -4: adopt Cilium and CoreDNS
    Argo->>K: wave 3: Application argo adopts the argocd release
    Op->>K: once each Application is Synced, delete the bootstrap Helm records (objects untouched)
```

Adoption works because each Application uses the same release name, namespace and chart version as
the helmfile release it replaces. On first sync ArgoCD finds the existing objects and takes them over,
so nothing is recreated and workloads do not restart. ArgoCD renders charts with `helm template` and
does not use Helm's release state, so the Helm records left behind by bootstrap are not part of the
handover.

Wait for the Applications to sync:

```bash
kubectl get applications -n argocd
```

#### 6. Remove the bootstrap Helm records

Helm still records the bootstrap releases at their bootstrap-era versions, while the live objects run
the versions pinned in `argocd/apps`. Once each release's Application is `Synced`, delete its Helm
record so nothing from bootstrap is left behind:

```bash
# Removes Helm's record of the release only. The Kubernetes objects are not touched.
kubectl -n kube-system delete secret -l owner=helm,name=cilium
kubectl -n kube-system delete secret -l owner=helm,name=coredns
kubectl -n kube-system delete secret -l owner=helm,name=spegel
kubectl -n external-secrets delete secret -l owner=helm,name=external-secrets
kubectl -n argocd delete secret -l owner=helm,name=argocd
```

Do not use `helm uninstall` for this. It deletes the objects the release created.

## After the Handover

- **Helmfile is bootstrap-only.** `bootstrap/helmfile.yaml` and `bootstrap/argo.yaml` are for building a
  cluster from nothing. Do not run `helmfile sync` against a running cluster. Helmfile and ArgoCD
  would both try to manage the same objects.
- **Keep the two version pins equal.** Renovate tracks `bootstrap/*.yaml` and `argocd/apps/**`. When
  both pin the same chart, bumping only one makes a rebuild install a different version from the one
  ArgoCD runs.
- **Re-bootstrapping is a rebuild, not a repair.** If ArgoCD is lost, reapply step 5. The repository
  still describes everything else.

### Checking the handover

```bash
# Root objects exist and the apps tree is syncing
kubectl get applications -n argocd
kubectl get appprojects -n argocd

# Anything not Synced and Healthy
kubectl get applications -n argocd -o json \
  | jq -r '.items[] | select(.status.sync.status != "Synced" or .status.health.status != "Healthy") | .metadata.name'

# Secret store used by External Secrets
kubectl get clustersecretstore infisical
```

When an Application is stuck, its conditions show the first failure. The ArgoCD UI at
[cd.darkflame.dev](https://cd.darkflame.dev) shows the same status and the diff.

## Post-Installation

### Managing Applications

All applications are managed through ArgoCD. To deploy a new application:

1. Add Helm values to `apps/<namespace>/<app-name>/`
2. Create an ArgoCD Application manifest in `argocd/apps/<namespace>/<app-name>.yaml`
3. Commit and push changes
4. ArgoCD will automatically sync the new application

### Updating Talos Configuration

To update Talos configuration:

1. Modify `talos/topf.yaml` or patch files in `talos/patches/`
2. Review the change: `topf apply --dry-run` (run from `talos/`)
3. Apply it: `topf apply`
