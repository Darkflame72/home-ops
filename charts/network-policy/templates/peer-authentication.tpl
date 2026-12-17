{{- if .Values.peerAuthentication.enabled }}
apiVersion: security.istio.io/v1
kind: PeerAuthentication
metadata:
  name: {{ default (printf "%s-strict-mtls" (include "network-policy.name" .)) .Values.resourceNames.peerAuthentication }}
  namespace: {{ .Values.namespace }}
spec:
  selector:
    matchLabels:
{{ include "network-policy.istioSelector" . | indent 6 }}
  mtls:
    mode: STRICT
{{- end }}
