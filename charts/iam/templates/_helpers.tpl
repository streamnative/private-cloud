{{/*
The objects are the ones sn-operator rendered from an IAM resource before it stopped deploying the service: same
names, labels, ports, probes, security context and config file. The release stands for that resource: objects are
named after it, in the release namespace.
*/}}

{{- define "iam.name" -}}
{{- default .Release.Name .Values.nameOverride -}}
{{- end -}}

{{- define "iam.componentName" -}}iam-service{{- end -}}

{{- define "iam.tag" -}}
{{- default .Chart.AppVersion .Values.image.tag -}}
{{- end -}}

{{/* repository@digest, or repository:tag. */}}
{{- define "iam.image" -}}
{{- $image := .Values.image -}}
{{- if $image.digest -}}
{{- printf "%s@%s" $image.repository $image.digest -}}
{{- else -}}
{{- printf "%s:%s" $image.repository (include "iam.tag" .) -}}
{{- end -}}
{{- end -}}

{{/* The tag when it is a valid label value, else "". */}}
{{- define "iam.imageVersion" -}}
{{- $tag := include "iam.tag" . -}}
{{- if and (le (len $tag) 63) (regexMatch `^[A-Za-z0-9]([-A-Za-z0-9_.]*[A-Za-z0-9])?$` $tag) -}}
{{- $tag -}}
{{- end -}}
{{- end -}}

{{/* The labels that select the pods. */}}
{{- define "iam.selectorLabels" -}}
app.kubernetes.io/instance: {{ include "iam.name" . }}
app.kubernetes.io/name: {{ include "iam.componentName" . }}
{{- end -}}

{{/* The labels on every object. */}}
{{- define "iam.labels" -}}
{{ include "iam.selectorLabels" . }}
{{- with include "iam.imageVersion" . }}
app.kubernetes.io/version: {{ . | quote }}
{{- end }}
{{- end -}}

{{/* The name of the cluster-scoped objects and of the Roles in other namespaces: <namespace>-<name>. */}}
{{- define "iam.clusterObjectName" -}}
{{- printf "%s-%s" .Release.Namespace (include "iam.name" .) -}}
{{- end -}}

{{- define "iam.metadata" -}}
name: {{ .name }}
namespace: {{ .root.Release.Namespace }}
labels:
  {{- include "iam.labels" .root | nindent 2 }}
{{- end -}}

{{- /* Read rules, one per API group in rbac.apiGroups, on .resources. */ -}}
{{- define "iam.rbacRules" -}}
{{- $resources := .resources -}}
{{- range $i, $group := .root.Values.rbac.apiGroups }}
{{- if $i }}
{{ end -}}
- apiGroups:
  - {{ $group }}
  resources:
  {{- toYaml $resources | nindent 2 }}
  verbs:
  - get
  - list
  - watch
{{- end }}
{{- end -}}

{{- /* The Secret rule: get on the revocationSecrets, by name. The service reads a token list's Secret with get only.
Empty when none are listed. */ -}}
{{- define "iam.secretRule" -}}
{{- $names := .Values.revocationSecrets | default list | uniq | sortAlpha -}}
{{- if $names }}
- apiGroups:
  - ""
  resources:
  - secrets
  resourceNames:
  {{- toYaml $names | nindent 2 }}
  verbs:
  - get
{{- end }}
{{- end -}}

{{- /* The Secrets the service watches, as YAML {names: [...]}: those of the KubernetesSecret token lists (revocation,
permanent-tokens) of the providers in config.authentication.providers, which it watches in every namespace so that a
change applies at once, and only those that revocationSecrets also lists. Token lists of OIDCProvider resources are
read with get only and never watched. */ -}}
{{- define "iam.watchedSecrets" -}}
{{- $granted := .Values.revocationSecrets | default list -}}
{{- $doc := include "iam.configDoc" . | fromYaml -}}
{{- $authn := get $doc "authentication" -}}
{{- $names := list -}}
{{- if kindIs "map" $authn -}}
{{- $providers := get $authn "providers" -}}
{{- if kindIs "slice" $providers -}}
{{- range $p := $providers -}}
{{- if kindIs "map" $p -}}
{{- range $key := list "revocation" "permanent-tokens" -}}
{{- $l := get $p $key -}}
{{- if and (kindIs "map" $l) (eq (get $l "type" | toString) "KubernetesSecret") (has (get $l "name") $granted) -}}
{{- $names = append $names (get $l "name") -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- dict "names" ($names | uniq | sortAlpha) | toYaml -}}
{{- end -}}

{{- /* The watch rule: list and watch, by name, on the Secrets that iam.watchedSecrets names. Only with the
cluster-wide ClusterRole: the service watches them in every namespace (fieldSelector=metadata.name=<name>), which a
Role can't grant. Empty when nothing is watched. */ -}}
{{- define "iam.secretWatchRule" -}}
{{- $names := (include "iam.watchedSecrets" . | fromYaml).names -}}
{{- if $names }}
- apiGroups:
  - ""
  resources:
  - secrets
  resourceNames:
  {{- toYaml $names | nindent 2 }}
  verbs:
  - list
  - watch
{{- end }}
{{- end -}}

{{- /* The pods' place on the mesh, as YAML {onMesh, mode}: on it when istio.enabled and istio.mtls.mode is not none;
PERMISSIVE without mtls or with permissive, else STRICT. */ -}}
{{- define "iam.mesh" -}}
{{- $istio := .Values.istio -}}
{{- $mode := "PERMISSIVE" -}}
{{- $onMesh := $istio.enabled -}}
{{- /* A map, even an empty one ({} means strict): Helm treats an empty map as false. */ -}}
{{- if kindIs "map" $istio.mtls -}}
{{- $m := $istio.mtls.mode | default "strict" -}}
{{- if eq $m "none" -}}{{- $onMesh = false -}}
{{- else if ne $m "permissive" -}}{{- $mode = "STRICT" -}}
{{- end -}}
{{- end -}}
{{- toYaml (dict "onMesh" $onMesh "mode" $mode) -}}
{{- end -}}

{{- /* An Istio object's apiVersion: .override, else <.group>/v1 unless the cluster serves only v1beta1. */ -}}
{{- define "iam.istioApiVersion" -}}
{{- $apis := .root.Capabilities.APIVersions -}}
{{- if .override -}}
{{- .override -}}
{{- else if and (not ($apis.Has (printf "%s/v1/%s" .group .kind))) ($apis.Has (printf "%s/v1beta1/%s" .group .kind)) -}}
{{- printf "%s/v1beta1" .group -}}
{{- else -}}
{{- printf "%s/v1" .group -}}
{{- end -}}
{{- end -}}

{{- define "iam.istioMetadata" -}}
name: {{ include "iam.name" . }}
namespace: {{ .Release.Namespace }}
labels:
  {{- include "iam.labels" . | nindent 2 }}
  cloud.streamnative.io/app: {{ include "iam.componentName" . }}
  cloud.streamnative.io/cluster: {{ include "iam.name" . }}
  cloud.streamnative.io/component: {{ include "iam.componentName" . }}
{{- end -}}

{{/*
The config as iam.toml sees it: .Values.config, as YAML. Refuses a [server] table, and a datastore that isn't a table.
*/}}
{{- define "iam.configDoc" -}}
{{- $doc := .Values.config -}}
{{- if kindIs "invalid" $doc -}}{{- $doc = dict -}}{{- end -}}
{{- if not (kindIs "map" $doc) -}}{{- fail "config must be an object of tables" -}}{{- end -}}
{{- $doc = deepCopy $doc -}}
{{- if hasKey $doc "server" -}}{{- fail "config: the server table belongs to the chart" -}}{{- end -}}
{{- /* Only a missing key takes a default: a false, 0 or "" must fail, not read as empty. */ -}}
{{- if and (hasKey $doc "datastore") (not (kindIs "map" (get $doc "datastore"))) -}}{{- fail "config datastore must be a table" -}}{{- end -}}
{{- toYaml $doc -}}
{{- end -}}

{{/* The namespaces datastore.namespaces lists, sorted and without duplicates, as a YAML list; [] means all. */}}
{{- define "iam.servedNamespaces" -}}
{{- $doc := include "iam.configDoc" . | fromYaml -}}
{{- $ds := get $doc "datastore" | default dict -}}
{{- $list := list -}}
{{- if hasKey $ds "namespaces" -}}{{- $list = get $ds "namespaces" -}}{{- end -}}
{{- if not (kindIs "slice" $list) -}}{{- fail "config datastore.namespaces must be a list of namespace names" -}}{{- end -}}
{{- range $list -}}
{{- if not (kindIs "string" .) -}}{{- fail "config datastore.namespaces must be a list of namespace names" -}}{{- end -}}
{{- if or (gt (len .) 63) (not (regexMatch `^[a-z0-9]([-a-z0-9]*[a-z0-9])?$` .)) -}}
{{- fail (printf "config datastore.namespaces: %q is not a namespace name" .) -}}
{{- end -}}
{{- end -}}
{{- toYaml (dict "ns" ($list | uniq | sortAlpha)) -}}
{{- end -}}

{{/*
iam.toml, written as sn-operator wrote it (go-toml v2): key/values, then tables, each sorted by key; strings as
'literal' unless they need "escapes"; whole numbers as integers. A list whose elements are all tables is an array of
tables, [[path]] per element, sorted among the tables by its key. The [server] table is the chart's.
*/}}
{{- define "iam.toml" -}}
{{- $doc := include "iam.configDoc" . | fromYaml -}}
{{- $_ := set $doc "server" (dict "grpc" "0.0.0.0:9090" "http" "0.0.0.0:8080" "metrics" "0.0.0.0:9464") -}}
{{- include "iam.tomlTable" (dict "path" list "table" $doc) -}}
{{- end -}}

{{- define "iam.tomlTable" -}}
{{- $path := .path -}}
{{- $table := .table -}}
{{- if $path -}}
{{- $header := include "iam.tomlPath" $path -}}
{{- if .element -}}[[{{ $header }}]]{{- else -}}[{{ $header }}]{{- end }}
{{ end -}}
{{- $kvs := list -}}
{{- /* Sub-tables, and each element of an array of tables, in key order: (key, table, element) */ -}}
{{- $tables := list -}}
{{- range $k := keys $table | sortAlpha -}}
{{- $v := get $table $k -}}
{{- if kindIs "invalid" $v -}}
{{- fail (printf "config %s: TOML has no null; leave the key out instead" (append $path $k | join ".")) -}}
{{- else if kindIs "map" $v -}}
{{- $tables = append $tables (dict "key" $k "table" $v "element" false) -}}
{{- else if and (kindIs "slice" $v) $v (kindIs "map" (first $v)) -}}
{{- range $i, $e := $v -}}
{{- if not (kindIs "map" $e) -}}
{{- fail (printf "config %s[%d]: a list of tables must hold only tables" (append $path $k | join ".") $i) -}}
{{- end -}}
{{- $tables = append $tables (dict "key" $k "table" $e "element" true) -}}
{{- end -}}
{{- else -}}
{{- $kvs = append $kvs $k -}}
{{- end -}}
{{- end -}}
{{- range $k := $kvs -}}
{{ include "iam.tomlKey" $k }} = {{ include "iam.tomlValue" (dict "v" (get $table $k) "path" (append $path $k | join ".")) }}
{{ end -}}
{{- range $i, $t := $tables -}}
{{- if or $i $kvs }}
{{ end -}}
{{- include "iam.tomlTable" (dict "path" (append $path $t.key) "table" $t.table "element" $t.element) -}}
{{- end -}}
{{- end -}}

{{- define "iam.tomlPath" -}}
{{- range $i, $k := . }}{{ if $i }}.{{ end }}{{ include "iam.tomlKey" $k }}{{ end -}}
{{- end -}}

{{- define "iam.tomlKey" -}}
{{- if regexMatch `^[A-Za-z0-9_-]+$` . -}}{{ . }}
{{- else if regexMatch `['\x00-\x08\x0a-\x1f\x7f]` . -}}{{ include "iam.tomlQuoted" . }}
{{- else -}}'{{ . }}'
{{- end -}}
{{- end -}}

{{- define "iam.tomlQuoted" -}}
"{{ . | replace `\` `\\` | replace `"` `\"` | replace "\b" `\b` | replace "\f" `\f` | replace "\n" `\n` | replace "\r" `\r` | replace "\t" `\t` }}"
{{- end -}}

{{- define "iam.tomlValue" -}}
{{- $v := .v -}}
{{- if kindIs "string" $v -}}
{{- if regexMatch `['\x00-\x08\x0a-\x1f\x7f]` $v -}}{{ include "iam.tomlQuoted" $v }}{{- else -}}'{{ $v }}'{{- end -}}
{{- else if kindIs "bool" $v -}}{{ $v }}
{{- else if or (kindIs "float64" $v) (kindIs "float32" $v) -}}
{{- if eq (float64 (int64 $v)) (float64 $v) -}}{{ int64 $v }}{{- else -}}{{ $v }}{{- end -}}
{{- else if or (kindIs "int" $v) (kindIs "int64" $v) (kindIs "int32" $v) (kindIs "uint64" $v) -}}{{ $v }}
{{- else if kindIs "slice" $v -}}
{{- $path := .path -}}
[{{ range $i, $e := $v }}{{ if $i }}, {{ end }}{{ if kindIs "map" $e }}{{ fail (printf "config %s[%d]: a list of values must hold no tables" $path $i) }}{{ end }}{{ include "iam.tomlValue" (dict "v" $e "path" (printf "%s[%d]" $path $i)) }}{{ end }}]
{{- else -}}
{{- fail (printf "config %s: %v is not a TOML value" .path $v) -}}
{{- end -}}
{{- end -}}

{{/* The iam-client ConfigMap's namespace and target. */}}
{{- define "iam.clientNamespace" -}}
{{- default .Release.Namespace .Values.iamClient.namespace -}}
{{- end -}}

{{- define "iam.clientTarget" -}}
{{- default (printf "%s.%s.svc.cluster.local:9090" (include "iam.name" .) .Release.Namespace) .Values.iamClient.target -}}
{{- end -}}
