{{- define "network-policy.name" -}}
{{- default .Release.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- define "network-policy.labels" -}}
{{- range $key, $value := .Values.selector }}
k8s:{{ $key }}: {{ $value | quote }}
{{- end }}
{{- end -}}
