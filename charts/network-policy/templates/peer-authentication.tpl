{{- if .Values.peerAuthentication.enabled }}
apiVersion: security.istio.io/v1
kind: PeerAuthentication
metadata:
  name: {{ default (printf "%s-strict-mtls" (include "network-policy.name" .)) .Values.resourceNames.peerAuthentication }}
  namespace: {{ .Release.Namespace }}
spec:
  selector:
    matchLabels:
{{ toYaml (.Values.peerAuthentication.selector | default .Values.selector) | indent 6 }}
  mtls:
    mode: STRICT
{{- end }}
{{- range .Values.peerAuthentication.additional }}
---
apiVersion: security.istio.io/v1
kind: PeerAuthentication
metadata:
  name: {{ .name }}
  namespace: {{ $.Release.Namespace }}
spec:
  selector:
    matchLabels:
{{ toYaml .selector | indent 6 }}
  mtls:
    mode: STRICT
  {{- if .portLevelMtls }}
  portLevelMtls:
    {{- range $port, $config := .portLevelMtls }}
    {{ $port }}:
      mode: {{ $config.mode }}
    {{- end }}
  {{- end }}
{{- end }}
