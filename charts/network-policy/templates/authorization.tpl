{{- if .Values.authorization.workloadAllow }}
---
apiVersion: security.istio.io/v1
kind: AuthorizationPolicy
metadata:
  name: {{ default (printf "%s-allowed-callers" (include "network-policy.name" .)) .Values.authorization.allowResourceName }}
  namespace: {{ .Release.Namespace }}
spec:
  selector:
    matchLabels:
{{ toYaml .Values.selector | indent 6 }}
  rules:
    {{- range .Values.authorization.workloadAllow }}
    - from:
        - source:
            principals:
              - {{ .principal | quote }}
      to:
        - operation:
            ports:
              - {{ .port | quote }}
    {{- end }}
{{- end }}
{{- range .Values.authorization.workloadDeny }}
---
apiVersion: security.istio.io/v1
kind: AuthorizationPolicy
metadata:
  name: {{ .resourceName }}
  namespace: {{ $.Release.Namespace }}
spec:
  selector:
    matchLabels:
{{ toYaml $.Values.selector | indent 6 }}
  action: DENY
  rules:
    - from:
        - source:
            notPrincipals:
              {{- range .principals }}
              - {{ . | quote }}
              {{- end }}
      to:
        - operation:
            ports:
              {{- range .ports }}
              - {{ . | quote }}
              {{- end }}
{{- end }}
{{- range .Values.authorization.serviceAllow }}
---
apiVersion: security.istio.io/v1
kind: AuthorizationPolicy
metadata:
  name: {{ .resourceName }}
  namespace: {{ $.Release.Namespace }}
spec:
  targetRefs:
    - group: ""
      kind: Service
      name: {{ .service }}
  action: ALLOW
  rules:
    {{- if .rules }}
    {{- range .rules }}
    - from:
        - source:
            principals:
              {{- range .principals }}
              - {{ . | quote }}
              {{- end }}
      to:
        - operation:
            ports:
              {{- range .ports }}
              - {{ . | quote }}
              {{- end }}
    {{- end }}
    {{- else }}
    - from:
        - source:
            principals:
              {{- range .principals }}
              - {{ . | quote }}
              {{- end }}
      to:
        - operation:
            ports:
              {{- range .ports }}
              - {{ . | quote }}
              {{- end }}
    {{- end }}
{{- end }}
{{- range .Values.authorization.serviceDeny }}
---
apiVersion: security.istio.io/v1
kind: AuthorizationPolicy
metadata:
  name: {{ default (printf "%s-deny-unapproved-callers" .service) .resourceName }}
  namespace: {{ $.Release.Namespace }}
spec:
  targetRefs:
    - group: ""
      kind: Service
      name: {{ .service }}
  action: DENY
  rules:
    - from:
        - source:
            notPrincipals:
              {{- range .principals }}
              - {{ . | quote }}
              {{- end }}
      to:
        - operation:
            ports:
              {{- range .ports }}
              - {{ . | quote }}
              {{- end }}
{{- end }}
