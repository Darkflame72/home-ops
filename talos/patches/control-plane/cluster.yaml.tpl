apiVersion: v1alpha1
kind: KubeAPIServerConfig
extraArgs:
  # https://kubernetes.io/docs/tasks/extend-kubernetes/configure-aggregation-layer/
  enable-aggregator-routing: true
  feature-gates: ImageVolume=true,MutatingAdmissionPolicy=true
  runtime-config: admissionregistration.k8s.io/v1beta1=true
certExtraSANs:
  - 127.0.0.1
  - 10.0.60.10
---
# PodSecurity with a privileged enforce floor. The privileged floor is needed because the
# cluster runs privileged pods (Ceph, Falco). warn and audit report restricted violations
# without blocking. Talos merges lists with its default, which already exempts kube-system,
# so do not repeat it here: a duplicate exemption stops the apiserver from starting.
apiVersion: v1alpha1
kind: KubeAdmissionControlConfig
name: PodSecurity
configuration:
  apiVersion: pod-security.admission.config.k8s.io/v1alpha1
  kind: PodSecurityConfiguration
  defaults:
    enforce: privileged
    enforce-version: latest
    audit: restricted
    audit-version: latest
    warn: restricted
    warn-version: latest
---
apiVersion: v1alpha1
kind: KubeControllerManagerConfig
extraArgs:
  bind-address: 0.0.0.0
---
apiVersion: v1alpha1
kind: KubeSchedulerConfig
extraArgs:
  bind-address: 0.0.0.0
---
apiVersion: v1alpha1
kind: KubeProxyConfig
enabled: false
---
apiVersion: v1alpha1
kind: KubeCoreDNSConfig
enabled: false
---
apiVersion: v1alpha1
kind: KubeNodeConfig
taints:
  node-role.kubernetes.io/control-plane:
    $patch: delete
---
{{ if semverCompare ">= 1.15.0-0" (.Node.RuntimeData.TalosVersion | default .TalosVersion) -}}
apiVersion: v1alpha1
kind: EtcdMemberConfig
extraArgs:
  # Localhost only. The control-plane OTel collector scrapes it from the node.
  listen-metrics-urls: http://127.0.0.1:2381
advertisedSubnets:
  - 10.0.60.0/24
{{- else -}}
cluster:
  etcd:
    extraArgs:
      # Localhost only. The control-plane OTel collector scrapes it from the node.
      listen-metrics-urls: http://127.0.0.1:2381
    advertisedSubnets:
      - 10.0.60.0/24
{{- end }}
