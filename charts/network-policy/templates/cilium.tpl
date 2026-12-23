{{- define "network-policy.expandedFQDNs" -}}
{{- $names := list -}}
{{- range .hosts -}}
{{- $host := . -}}
{{- $names = append $names $host -}}
{{- if and (not (hasPrefix "*." $host)) (not (hasSuffix "." $host)) -}}
{{- $names = append $names (printf "%s.%s.svc.cluster.local" $host $.namespace) -}}
{{- $names = append $names (printf "%s.svc.cluster.local" $host) -}}
{{- $names = append $names (printf "%s.cluster.local" $host) -}}
{{- end -}}
{{- end -}}
{{- toYaml (uniq $names) -}}
{{- end -}}
{{- if .Values.cilium.enabled }}
apiVersion: cilium.io/v2
kind: CiliumNetworkPolicy
metadata:
  name: {{ default (printf "%s-default-deny" (include "network-policy.name" .)) .Values.resourceNames.cilium }}
  namespace: {{ .Release.Namespace }}
spec:
  endpointSelector:
    matchLabels:
{{ include "network-policy.labels" . | indent 6 }}
  enableDefaultDeny:
    ingress: {{ .Values.cilium.defaultDeny.ingress }}
    egress: {{ .Values.cilium.defaultDeny.egress }}
  egress:
  {{- if .Values.cilium.dns.enabled }}
    - toEndpoints:
        - matchLabels:
            k8s:io.kubernetes.pod.namespace: {{ .Values.cilium.dns.namespace }}
            {{- range $key, $value := .Values.cilium.dns.selector }}
            k8s:{{ $key }}: {{ $value | quote }}
            {{- end }}
      toPorts:
        - ports:
            - port: "53"
              protocol: ANY
          rules:
            dns:
              {{- range .Values.cilium.dns.patterns }}
              - matchPattern: {{ . | quote }}
              {{- end }}
              {{- $dnsHosts := include "network-policy.expandedFQDNs" (dict "namespace" $.Release.Namespace "hosts" .Values.cilium.dns.hosts) | fromYamlArray }}
              {{- range $dnsHosts }}
              - matchName: {{ . | quote }}
              {{- end }}
              {{- range $.Values.cilium.egress }}
              {{- $expandedHosts := include "network-policy.expandedFQDNs" (dict "namespace" $.Release.Namespace "hosts" .hosts) | fromYamlArray }}
              {{- range $expandedHosts }}
              - matchName: {{ . | quote }}
              {{- end }}
              {{- range .patterns }}
              - matchPattern: {{ . | quote }}
              {{- end }}
              {{- end }}
  {{- end }}
  {{- range .Values.cilium.egress }}
    - toFQDNs:
        {{- $expandedHosts := include "network-policy.expandedFQDNs" (dict "namespace" $.Release.Namespace "hosts" .hosts) | fromYamlArray }}
        {{- range $expandedHosts }}
        - matchName: {{ . | quote }}
        {{- end }}
        {{- range .patterns }}
        - matchPattern: {{ . | quote }}
        {{- end }}
      {{- if .port }}
      toPorts:
        - ports:
            - port: {{ .port | quote }}
              protocol: {{ default "TCP" .protocol }}
      {{- end }}
  {{- end }}
  {{- range .Values.cilium.egressCIDRs }}
    - toCIDR:
        {{- range .cidrs }}
        - {{ . | quote }}
        {{- end }}
      {{- if .ports }}
      toPorts:
        - ports:
            {{- range .ports }}
            - port: {{ .port | quote }}
              {{- if .endPort }}
              endPort: {{ .endPort }}
              {{- end }}
              protocol: {{ default "TCP" .protocol }}
            {{- end }}
      {{- end }}
      {{- if .icmps }}
      icmps:
        - fields:
            {{- range .icmps }}
            - type: {{ .type }}
              family: {{ .family }}
            {{- end }}
      {{- end }}
  {{- end }}
  {{- range .Values.cilium.egressEndpoints }}
    - toEndpoints:
        - matchLabels:
            k8s:io.kubernetes.pod.namespace: {{ .namespace }}
            {{- if .selector }}
            {{- range $key, $value := .selector }}
            k8s:{{ $key }}: {{ $value | quote }}
            {{- end }}
            {{- else }}
            k8s:{{ .selectorKey }}: {{ .selectorValue | quote }}
            {{- end }}
      toPorts:
        - ports:
            - port: {{ .port | quote }}
              protocol: {{ default "TCP" .protocol }}
  {{- end }}
  {{- range .Values.cilium.egressEntities }}
    - toEntities:
        - {{ .entity }}
      toPorts:
        - ports:
            {{- range .ports }}
            - port: {{ .port | quote }}
              {{- if .endPort }}
              endPort: {{ .endPort }}
              {{- end }}
              protocol: {{ default "TCP" .protocol }}
            {{- end }}
  {{- end }}
  ingress:
    {{- if and (not .Values.cilium.ingress) (not .Values.cilium.ingressCIDRs) }}
    []
    {{- end }}
    {{- range .Values.cilium.ingress }}
    - fromEndpoints:
        - matchLabels:
            k8s:io.kubernetes.pod.namespace: {{ .namespace }}
            {{- if .selector }}
            {{- range $key, $value := .selector }}
            k8s:{{ $key }}: {{ $value | quote }}
            {{- end }}
            {{- else }}
            k8s:{{ .selectorKey }}: {{ .selectorValue | quote }}
            {{- end }}
      toPorts:
        - ports:
            - port: "15008"
              protocol: TCP
    {{- end }}
    {{- range .Values.cilium.ingressCIDRs }}
    - fromCIDR:
        {{- range .cidrs }}
        - {{ . | quote }}
        {{- end }}
      toPorts:
        - ports:
            - port: {{ .port | quote }}
              protocol: {{ default "TCP" .protocol }}
    {{- end }}
{{- end }}
{{- range .Values.cilium.additionalPolicies }}
{{- $includeDNS := true }}
{{- if hasKey . "dnsEnabled" }}
{{- $includeDNS = .dnsEnabled }}
{{- end }}
{{- $hasEgress := or $includeDNS .egressEndpoints .egressServices .egressEntities .egressCIDRs }}
---
apiVersion: cilium.io/v2
kind: CiliumNetworkPolicy
metadata:
  name: {{ .name }}
  namespace: {{ $.Release.Namespace }}
spec:
  endpointSelector:
    matchLabels:
{{ toYaml .selector | indent 6 }}
    {{- if .selectorExpressions }}
    matchExpressions:
      {{- range .selectorExpressions }}
      - key: k8s:{{ .key }}
        operator: {{ .operator }}
        {{- if .values }}
        values:
          {{- range .values }}
          - {{ . | quote }}
          {{- end }}
        {{- end }}
      {{- end }}
    {{- end }}
  enableDefaultDeny:
    ingress: {{ .defaultDeny.ingress }}
    egress: {{ .defaultDeny.egress }}
  egress:
    {{- if $hasEgress }}
    {{- if $includeDNS }}
    - toEndpoints:
        - matchLabels:
            k8s:io.kubernetes.pod.namespace: {{ $.Values.cilium.dns.namespace }}
            {{- range $key, $value := $.Values.cilium.dns.selector }}
            k8s:{{ $key }}: {{ $value | quote }}
            {{- end }}
      toPorts:
        - ports:
            - port: "53"
              protocol: ANY
          {{ if not .dnsUnrestricted }}
          rules:
            dns:
              {{- $dnsPatterns := $.Values.cilium.dns.patterns }}
              {{- if eq .dnsProfile "names" }}
              {{- $dnsPatterns = list }}
              {{- end }}
              {{- range $dnsPatterns }}
              - matchPattern: {{ . | quote }}
              {{- end }}
              {{- $dnsNames := include "network-policy.expandedFQDNs" (dict "namespace" $.Release.Namespace "hosts" (.dnsNames | default list)) | fromYamlArray }}
              {{- range .egressFQDNs }}
              {{- $expandedHosts := include "network-policy.expandedFQDNs" (dict "namespace" $.Release.Namespace "hosts" .hosts) | fromYamlArray }}
              {{- $dnsNames = concat $dnsNames $expandedHosts }}
              {{- end }}
              {{- range (uniq $dnsNames) }}
              - matchName: {{ . | quote }}
              {{- end }}
          {{ end }}
    {{- end }}
    {{- range .egressEndpoints }}
    - toEndpoints:
        - matchLabels:
            {{- if .namespace }}
            k8s:io.kubernetes.pod.namespace: {{ .namespace }}
            {{- end }}
            {{- range $key, $value := .selector }}
            k8s:{{ $key }}: {{ $value | quote }}
            {{- end }}
          {{- if .selectorExpressions }}
          matchExpressions:
            {{- range .selectorExpressions }}
            - key: k8s:{{ .key }}
              operator: {{ .operator }}
              {{- if .values }}
              values:
                {{- range .values }}
                - {{ . | quote }}
                {{- end }}
              {{- end }}
            {{- end }}
          {{- end }}
      {{- if .port }}
      toPorts:
        - ports:
            - port: {{ .port | quote }}
              protocol: {{ default "TCP" .protocol }}
      {{- end }}
    {{- end }}
    {{- range .egressServices }}
    {{- $serviceGroup := . }}
    - toServices:
        {{- range .services }}
        - k8sService:
            namespace: {{ $serviceGroup.namespace }}
            serviceName: {{ . | quote }}
        {{- end }}
      toPorts:
        - ports:
            - port: {{ .port | quote }}
              protocol: {{ default "TCP" .protocol }}
    {{- end }}
    {{- range .egressFQDNs }}
    - toFQDNs:
        {{- $expandedHosts := include "network-policy.expandedFQDNs" (dict "namespace" $.Release.Namespace "hosts" .hosts) | fromYamlArray }}
        {{- range $expandedHosts }}
        - matchName: {{ . | quote }}
        {{- end }}
      toPorts:
        - ports:
            - port: {{ .port | quote }}
              protocol: {{ default "TCP" .protocol }}
    {{- end }}
    {{- range .egressEntities }}
    - toEntities:
        - {{ .entity }}
      {{- if .ports }}
      toPorts:
        - ports:
            {{- range .ports }}
            - port: {{ .port | quote }}
              {{- if .endPort }}
              endPort: {{ .endPort }}
              {{- end }}
              protocol: {{ default "TCP" .protocol }}
            {{- end }}
      {{- end }}
    {{- end }}
    {{- range .egressCIDRs }}
    - toCIDR:
        {{- range .cidrs }}
        - {{ . | quote }}
        {{- end }}
      {{- if .ports }}
      toPorts:
        - ports:
            {{- range .ports }}
            - port: {{ .port | quote }}
              protocol: {{ default "TCP" .protocol }}
            {{- end }}
      {{- end }}
    {{- end }}
    {{- else }}
    []
    {{- end }}
  {{- if .egressDenyEntities }}
  egressDeny:
    - toEntities:
        {{- range .egressDenyEntities }}
        - {{ . }}
        {{- end }}
  {{- end }}
  ingress:
    {{- if and (not .ingressEndpoints) (not .ingressEntities) (not .ingressCIDRs) }}
    []
    {{- end }}
    {{- range .ingressEntities }}
    - fromEntities:
        - {{ .entity }}
      toPorts:
        - ports:
            {{- range .ports }}
            - port: {{ .port | quote }}
              protocol: {{ default "TCP" .protocol }}
            {{- end }}
    {{- end }}
    {{- range .ingressEndpoints }}
    - fromEndpoints:
        {{- if .sources }}
        {{- range .sources }}
        - matchLabels:
            k8s:io.kubernetes.pod.namespace: {{ .namespace }}
            {{- range $key, $value := .selector }}
            k8s:{{ $key }}: {{ $value | quote }}
            {{- end }}
        {{- end }}
        {{- else }}
        - matchLabels:
            k8s:io.kubernetes.pod.namespace: {{ .namespace }}
            {{- range $key, $value := .selector }}
            k8s:{{ $key }}: {{ $value | quote }}
            {{- end }}
        {{- end }}
      toPorts:
        - ports:
            - port: {{ .port | quote }}
              protocol: {{ default "TCP" .protocol }}
    {{- end }}
    {{- range .ingressCIDRs }}
    - fromCIDR:
        {{- range .cidrs }}
        - {{ . | quote }}
        {{- end }}
      toPorts:
        - ports:
            {{- range .ports }}
            - port: {{ .port | quote }}
              protocol: {{ default "TCP" .protocol }}
            {{- end }}
    {{- end }}
{{- end }}
