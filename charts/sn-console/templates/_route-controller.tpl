{{- define "sn-console.routeName" -}}
{{- printf "%s-routes-%s" (.Release.Name | trunc 34 | trimSuffix "-") (printf "%s/%s" .Release.Namespace .Release.Name | sha256sum | trunc 12) -}}
{{- end -}}

{{- define "sn-console.routeController" -}}
{{- $name := include "sn-console.routeName" . }}
{{- $ns := .proxy.gateway.namespace }}
{{- $config := dict
      "host" (include "sn-console.proxyHost" .)
      "gateway" .proxy.gateway.name
      "clusterDomain" .Values.clusterDomain
      "jwtIssuerHosts" .proxy.jwtIssuerHosts
      "pulsarCorsOrigins" .proxy.pulsarCorsOrigins
      "scopes" .scopes | toJson }}
{{- $reads := dict }}
{{- range .scopes }}
  {{- $resources := default dict (get $reads .namespace) }}
  {{- if .pulsarClusters }}{{ $_ := set $resources "pulsarbrokers" true }}{{ end }}
  {{- if .kafkaAdmin }}{{ $_ := set $resources "kafkarestproxies" true }}{{ end }}
  {{- if .schemaRegistry }}{{ $_ := set $resources "snschemaregistries" true }}{{ end }}
  {{- $_ := set $reads .namespace $resources }}
{{- end }}
apiVersion: v1
kind: ConfigMap
metadata:
  name: {{ $name }}
  namespace: {{ $ns | quote }}
data:
  config.json: {{ $config | quote }}
---
apiVersion: v1
kind: ServiceAccount
metadata:
  name: {{ $name }}
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: {{ $name }}
spec:
  replicas: 1
  strategy:
    type: Recreate
  selector:
    matchLabels:
      app.kubernetes.io/name: {{ $name }}
  template:
    metadata:
      labels:
        app.kubernetes.io/name: {{ $name }}
      annotations:
        checksum/config: {{ $config | sha256sum | quote }}
    spec:
      serviceAccountName: {{ $name }}
      securityContext:
        runAsNonRoot: true
        seccompProfile:
          type: RuntimeDefault
      {{- with .Values.imagePullSecrets }}
      imagePullSecrets:
        {{- toYaml . | nindent 8 }}
      {{- end }}
      {{- with .Values.nodeSelector }}
      nodeSelector:
        {{- toYaml . | nindent 8 }}
      {{- end }}
      volumes:
        - name: tmp
          emptyDir:
            sizeLimit: 16Mi
      containers:
        - name: route-controller
          image: {{ .Values.standalone.apiServerImage | quote }}
          args:
            - {{ printf "-route-controller=%s/%s" $ns $name | quote }}
          env:
            - name: ROUTE_ADMISSION_POLICY
              value: {{ .proxy.routeAdmissionPolicy | quote }}
          volumeMounts:
            - name: tmp
              mountPath: /tmp
          ports:
            - name: health
              containerPort: 8080
          readinessProbe:
            httpGet:
              path: /readyz
              port: health
          securityContext:
            allowPrivilegeEscalation: false
            readOnlyRootFilesystem: true
            capabilities:
              drop: ["ALL"]
          resources:
            requests:
              cpu: 50m
              memory: 64Mi
{{- $roles := dict $ns true }}
{{- range $namespace := keys $reads }}{{ $_ := set $roles $namespace true }}{{ end }}
{{- range $namespace := keys $roles | sortAlpha }}
---
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: {{ $name }}
  namespace: {{ $namespace | quote }}
rules:
  {{- with get $reads $namespace }}
  - apiGroups: [""]
    resources: ["services"]
    verbs: ["list", "watch"]
  {{- if .pulsarbrokers }}
  - apiGroups: ["pulsar.streamnative.io"]
    resources: ["pulsarbrokers"]
    verbs: ["list", "watch"]
  {{- end }}
  {{- with omit . "pulsarbrokers" }}
  - apiGroups: ["k8s.streamnative.io"]
    resources: {{ keys . | sortAlpha | toJson }}
    verbs: ["list", "watch"]
  {{- end }}
  {{- end }}
  {{- if eq $namespace $ns }}
  - apiGroups: [""]
    resources: ["configmaps"]
    resourceNames: [{{ $name | quote }}]
    verbs: ["get"]
  - apiGroups: ["networking.istio.io"]
    resources: ["virtualservices"]
    resourceNames: [{{ $name | quote }}]
    verbs: ["get", "update", "delete"]
  - apiGroups: ["networking.istio.io"]
    resources: ["virtualservices"]
    verbs: ["create"]
  {{- end }}
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: {{ $name }}
  namespace: {{ $namespace | quote }}
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: Role
  name: {{ $name }}
subjects:
  - kind: ServiceAccount
    name: {{ $name }}
    namespace: {{ $.Release.Namespace | quote }}
{{- end }}
{{- end -}}
