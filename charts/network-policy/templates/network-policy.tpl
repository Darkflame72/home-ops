{{- range .Values.networkPolicies }}
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: {{ .name }}
  namespace: {{ $.Release.Namespace }}
spec:
  podSelector:
    matchLabels:
{{ toYaml .selector | indent 6 }}
  policyTypes:
    {{- if .policyTypes }}
    {{- range .policyTypes }}
    - {{ . }}
    {{- end }}
    {{- else }}
    - Ingress
    {{- end }}
  ingress:
    - ports:
        {{- range .ingressPorts }}
        - port: {{ .port }}
          protocol: {{ default "TCP" .protocol }}
        {{- end }}
{{- end }}
