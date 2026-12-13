{{- define "sn-console.proxyName" -}}
{{- default (printf "%s-%s" .Release.Namespace .Release.Name) .Values.workloadProxy.namePrefix -}}
{{- end -}}

{{- define "sn-console.proxyHost" -}}
{{- (urlParse .Values.workloadApiBaseUrl).host -}}
{{- end -}}

{{- define "sn-console.proxyGateway" -}}
{{- $gw := .Values.workloadProxy.gateway -}}
{{- printf "%s/%s" (required "Set workloadProxy.gateway.namespace" $gw.namespace) (required "Set workloadProxy.gateway.name" $gw.name) -}}
{{- end -}}

{{/* Prevent an empty workload selector from matching unrelated gateways. */}}
{{- define "sn-console.gatewaySelector" -}}
{{- if empty .Values.gatewaySelector }}{{ fail "Set gatewaySelector to the ingress workload labels" }}{{ end -}}
{{- toYaml .Values.gatewaySelector -}}
{{- end -}}

{{- define "sn-console.privateApiName" -}}
{{- $name := printf "%s-private-cloud-api-server" .Release.Name -}}
{{- if gt (len $name) 63 -}}
{{- printf "%s-%s" ($name | trunc 54 | trimSuffix "-") (sha256sum $name | trunc 8) -}}
{{- else -}}
{{- $name -}}
{{- end -}}
{{- end -}}

{{- define "sn-console.privateApiNamespaces" -}}
{{- default (list .Release.Namespace) .Values.standalone.namespaces | toJson -}}
{{- end -}}

{{- define "sn-console.auth0Audience" -}}
{{- printf "urn:sn:cloud:%s" (required "Set standalone.org" .Values.standalone.org) -}}
{{- end -}}

{{- define "sn-console.cloudApiBaseUrl" -}}
{{- printf "http://%s:8080" (include "sn-console.privateApiName" .) -}}
{{- end -}}
