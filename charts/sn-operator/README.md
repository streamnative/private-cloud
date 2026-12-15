# StreamNative Private Cloud

StreamNative Private Cloud is an enterprise product which brings specific controllers for Kubernetes by providing specific Custom Resource Definitions (CRDs) that extend the basic Kubernetes orchestration capabilities to support the setup and management of StreamNative components.
    
### Capabilities

With StreamNative Private Cloud, you can simplify operations and maintenance, including:
- Provisioning and managing multiple Pulsar clusters
- Scaling Pulsar clusters through rolling upgrades
- Managing the Pulsar cluster configurations through declarative APIs
- Simplify the cluster operation with Auto-Scaling
- Cost efficiency with the Lakehouse tiered storage

### Apply for trial

Before installing StreamNative Private Cloud, you need to import a valid license. You can contact StreamNative to apply for a [free trial](https://streamnative.io/deployment/start-free-trial). 

### Quick Start

Follow our [Quick Start](https://docs.streamnative.io/private/private-cloud-quickstart) guide to quickly provision and manage Pulsar clusters with the StreamNative Private Cloud.

### Set default Function Mesh runner images

This setting requires an operator that supports runner image defaults.
Versions through v0.22.8 ignore these settings.

The chart pins five runner images by version and digest. The default
images target Linux on AMD64. To use a mirror or another architecture,
set the corresponding image references in your values file. For example, replace
the placeholders with the version and digest you verified for your mirror.

```yaml
defaultFunctionRunnerImages:
  genericBase: registry.example.com/base:<version>@sha256:<digest>
  genericPython: registry.example.com/python:<version>@sha256:<digest>
  genericNode: registry.example.com/node:<version>@sha256:<digest>
  snJava: registry.example.com/sn-java:<version>@sha256:<digest>
  agentTrigger: registry.example.com/agent-trigger:<version>@sha256:<digest>
```

These settings apply to Function Mesh workers with `spec.config.function.mesh`
configured on a `PulsarBroker` or `PulsarFunctionsWorker`. Each nonempty
`spec.config.function.functionRunnerImages` entry overrides the corresponding
chart value. Set an individual chart value to `""` or the entire
`defaultFunctionRunnerImages` map to `null` to use the operator's built-in
defaults, which can include floating tags. Standard Java, Go and Python image
selection stays the same.

Changing the defaults updates the operator Deployment. A change to the resulting
worker configuration can also roll standalone workers or brokers that host
workers. Plan the upgrade accordingly. Existing Function, Source and Sink
resources retain their image references. Check the selected image when updating
or recreating a workload.

### Broker administration with a ServiceAccount token

Enable projected tokens for brokers that already trust the operator's Kubernetes
issuer, audience, and ServiceAccount subject.

```yaml
brokerAdminAuth:
  enabled: true
  audiences:
    - urn:sn:cloud:example-org
  expirationSeconds: 3600
```

Replace the example audience with the one configured on your brokers. The
operator identity is `system:serviceaccount:<namespace>:<service-account>`.
Use `serviceAccount.name` to retain an identity that is already authorized on
the brokers. The chart mounts a rotating token per audience and a ConfigMap
that maps audiences to token paths. Keep the operator's Kubernetes API
credentials available alongside the broker tokens.

If you previously supplied the broker token volumes and mounts manually,
remove those entries from `volumes` and `volumeMounts` before enabling this
setting. If the cluster already has operator CRDs, review and update their
schemas separately because Helm skips existing CRDs in `crds/`.

### Access to a shared Istio gateway

By default, the operator watches only its installation namespace. The chart
creates a separate Role and RoleBinding in `istio-system` so the operator can
manage HTTP 307 redirects at the shared gateway. The gateway namespace must
already exist. If you do not use a shared Istio gateway, set
`istio.rbac.create: false` before installing or upgrading.

For a release installed with `-n sn-example`, the following values make the
default behavior explicit.

```yaml
watchNamespaces: "sn-example"
istio:
  namespace: istio-system
  rbac:
    create: true
    manageMetricsPolicies: false
```

`watchNamespaces: null` uses the Helm release namespace or the chart's
`namespace` override. To watch several workload namespaces, supply a
comma-separated string. An explicit `watchNamespaces: ""` enables cluster-wide
access with a manager ClusterRole and ClusterRoleBinding.

`istio.rbac.create` defaults to `true` and sets `ISTIO_NAMESPACE` on the
manager. Remove any duplicate entry from `env`. Set `istio.namespace` if your
gateway runs in a different namespace.
If you use an existing account, set `serviceAccount.name` explicitly.

| Resource | Access | Purpose |
| --- | --- | --- |
| Deployments | get, list, watch | Discover the gateway ServiceAccount |
| EnvoyFilters | get, list, watch, create, update, delete | Manage gateway redirects to individual brokers |
| AuthorizationPolicies and RequestAuthentications | get, list, watch | Check FullMetrics policies, including during cleanup |

Enable `istio.rbac.manageMetricsPolicies` only if the operator must create,
update or delete FullMetrics policies. Keep it enabled until cleanup finishes.
Write permissions apply to **all objects of the granted types in that namespace**.
Review the impact on other gateway users. This Role grants no access to Secrets,
Pods or ConfigMaps.

The chart skips the extra binding in cluster-wide mode and when the gateway
namespace is already watched or hosts the operator. The broader manager role
already applies in those cases.

Starting with v0.22.7, the operator reads gateway Deployments, EnvoyFilters,
AuthorizationPolicies and RequestAuthentications directly from the Kubernetes
API when the gateway namespace is outside the watch scope. The operator
cache stays scoped to the watched namespaces and the installation namespace.

**Upgrading an existing release.** Review saved values before upgrading.
To adopt the example, replace an empty string or a list that includes the
gateway with the workload namespace and set `istio.rbac.create: true` in
the same upgrade. To retain cluster-wide access, set `watchNamespaces: ""`
explicitly. If you set `image.manager.tag`, update it to v0.22.8 or remove
the override to use the chart default.

After installation, verify access with the actual operator identity. With
the example settings, the expected answers are `yes`, `yes`, and `no` if
there are no other grants.

```sh
sa='system:serviceaccount:<operator-namespace>:<operator-service-account>'
kubectl auth can-i list deployments.apps -n istio-system --as="$sa"
kubectl auth can-i create envoyfilters.networking.istio.io -n istio-system --as="$sa"
kubectl auth can-i get secrets -n istio-system --as="$sa"
```

Check the operator logs for cache errors and verify that the gateway EnvoyFilter
exists for a broker configured for gateway redirects.

### Operator metrics

See [the metrics reference](METRICS.md) for the metrics exposed by the
operator and examples of how to interpret them.

Import the [Private Cloud Grafana dashboard](dashboards/sn-operator-private-cloud.json)
and select a Prometheus data source that scrapes the operator metrics Service.
The dashboard discovers available sn-operator jobs from the license metric.

The manager exposes `/metrics` on `0.0.0.0:8080` by default. With
`metrics.secure: true`, the v0.20.14 image serves HTTPS and requires an
authorized Kubernetes ServiceAccount bearer token. The chart creates
a `sn-operator-controller-manager-metrics-service` Service on the same port.
It also binds the operator ServiceAccount to `system:auth-delegator` so the
operator can validate tokens and authorize requests.
You can enable a ServiceMonitor when the Prometheus Operator CRD is installed
and your Prometheus instance selects ServiceMonitors in the operator namespace:

```yaml
metrics:
  serviceMonitor:
    enabled: true
    additionalLabels:
      release: prometheus
    tlsConfig:
      insecureSkipVerify: true
    authorization:
      type: Bearer
      credentials:
        name: sn-operator-metrics-token
        key: token
  reader:
    enabled: true
    serviceAccountName: prometheus
    serviceAccountNamespace: monitoring
```

Set `metrics.service.annotations` if your scraper discovers Services through
annotations.

To use a different metrics port, change `metrics.port`; the manager, Service,
and ServiceMonitor will stay aligned. For example, port 8443 only requires:

```yaml
metrics:
  port: 8443
```

The Secret named in `authorization.credentials` must exist in the
ServiceMonitor namespace and contain a valid token for the reader
ServiceAccount. The optional `metrics.reader` settings create a ClusterRole
and ClusterRoleBinding that grant only GET access to the `/metrics`
non-resource URL. Use a trusted CA in `tlsConfig` instead of
`insecureSkipVerify` when one is available.

Kubernetes issues the bearer token for the reader ServiceAccount. For a
short-lived manual check, use `kubectl -n monitoring create token prometheus`.
That command does not create the Secret referenced by ServiceMonitor; a
long-running scraper needs a token source that it can refresh.

To disable token authentication, set:

```yaml
metrics:
  secure: false
  serviceMonitor:
    enabled: true
```

This serves `/metrics` over unauthenticated HTTP. The ServiceMonitor selects
HTTP automatically and omits TLS and authorization settings; the metrics
authorization RBAC resources are also omitted. Any client that can reach the
metrics Service can then read the endpoint.
