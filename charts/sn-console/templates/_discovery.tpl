{{/* Pulsar routes and API inventory always cover the same namespaces. */}}
{{- define "sn-console.scopes" -}}
{{- $proxy := .Values.workloadProxy -}}
{{- $org := .Values.standalone.org -}}
{{- $namespaces := include "sn-console.privateApiNamespaces" . | fromJsonArray -}}
{{- $inputs := dict -}}
{{- range $input := $proxy.discovery -}}
  {{- if not (has $input.namespace $namespaces) }}{{ fail "Discovery namespace must be in standalone.namespaces" }}{{ end -}}
  {{- if and $input.org (ne $org $input.org) }}{{ fail "Discovery org must match standalone.org" }}{{ end -}}
  {{- if hasKey $inputs $input.namespace }}{{ fail (printf "Duplicate discovery namespace %s" $input.namespace) }}{{ end -}}
  {{- $_ := set $inputs $input.namespace $input -}}
{{- end -}}
{{- $result := list -}}
{{- range $ns := $namespaces | sortAlpha -}}
  {{- $scope := dict "namespace" $ns "org" $org "standalone" true "pulsarClusters" "*" -}}
  {{- $input := default dict (get $inputs $ns) -}}
  {{- $implicit := and (or (empty $inputs) $input) (not (or $input.pulsarClusters $input.kafkaAdmin $input.schemaRegistry)) -}}
  {{- range $kind := list "kafkaAdmin" "schemaRegistry" -}}
    {{- if get $input $kind -}}
      {{- if not $proxy.jwtIssuerHosts }}{{ fail "Kafka Admin and Schema Registry require workloadProxy.jwtIssuerHosts" }}{{ end -}}
      {{- $_ := set $scope $kind (get $input $kind) -}}
    {{- else if and $implicit $proxy.jwtIssuerHosts -}}
      {{- $_ := set $scope $kind "*" -}}
    {{- end -}}
  {{- end -}}
  {{- with $input.pulsarAuthorities }}{{ $_ := set $scope "pulsarAuthorities" . }}{{ end -}}
  {{- $result = append $result $scope -}}
{{- end -}}
{{- toJson $result -}}
{{- end -}}
