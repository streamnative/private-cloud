# iam

The StreamNative IAM service for Private Cloud. It authenticates callers and checks their permissions for Pulsar
brokers that have IAM enabled (the `k8s.streamnative.io/iam-enabled: "true"` annotation on a `PulsarBroker`). It reads
the `OIDCProvider`, `IdentityPool`, `Role` and `RoleBinding` resources and serves gRPC on port 9090.

Earlier sn-operator releases deployed the service from an `IAM` resource. sn-operator no longer does: this chart
deploys it, and creates the `iam-client` ConfigMap that tells sn-operator where brokers reach it.

## Requirements

- Kubernetes 1.25 or later.
- **sn-operator, installed first.** Its chart ships the `OIDCProvider`, `IdentityPool`, `Role` and `RoleBinding` CRDs
  (`k8s.streamnative.io/v1alpha1`). This chart doesn't install them, because sn-operator owns them and uses the same
  resources. If they're missing, `helm install` prints a warning; the service starts anyway and loads them once they
  exist.
- Install the chart **in sn-operator's namespace** (its Helm release namespace). The
  `iam-client` ConfigMap has to be there. Use the release name `iam`.

## Install

```sh
helm install iam charts/iam -n <sn-operator namespace>
```

The chart deploys `docker.io/streamnative/iam:v2.0.2`, the version in its `appVersion`. The image is signed with the
StreamNative product key and comes with SLSA provenance and SBOMs. To pin it by digest:

```sh
helm install iam charts/iam -n <sn-operator namespace> \
  --set image.digest=sha256:dbd5e18b371b5565c1d802989e044588b752e08f12b217a7850c57361a792724
```

Then enable IAM on a broker with the annotation `k8s.streamnative.io/iam-enabled: "true"`. Before you do, bind the
identities that sn-operator and the brokers use internally to a role with `pulsar.admin.all` on the cluster. The IAM
service doesn't treat `superUserRoles` as administrators.

For a cluster that sn-operator manages in only some namespaces, limit the service to them:

```yaml
config:
  datastore:
    namespaces: [pulsar-a, pulsar-b]
```

Create those namespaces before you install or upgrade the chart: it creates a Role in each one.

## The `iam-client` ConfigMap

```yaml
apiVersion: v1
kind: ConfigMap
metadata:
  name: iam-client
  namespace: <sn-operator namespace>
data:
  target: iam.<release namespace>.svc.cluster.local:9090
```

sn-operator reads `target` from this ConfigMap in its own namespace and passes it to every broker with IAM enabled. It
has no default address. Without the ConfigMap, those brokers aren't rendered: sn-operator records a Warning event
`IAMTargetNotConfigured` on them and retries. Brokers without the annotation are unaffected.

A `snIamTarget` entry in a broker's `spec.config.custom` overrides the ConfigMap for that broker, with no event.
Migration step 2 shows how to check the target each broker uses.

| Value | Default | Meaning |
|---|---|---|
| `iamClient.create` | `true` | Create the ConfigMap. Set `false` only if you create it yourself |
| `iamClient.namespace` | the release namespace | sn-operator's namespace |
| `iamClient.target` | `<name>.<release namespace>.svc.cluster.local:9090` | `host:port`, for example a proxy in front of the service |

There is one `iam-client` per sn-operator namespace, so there is one release of this chart per sn-operator.

## Objects

| Object | Name | When |
|---|---|---|
| ServiceAccount | `<name>` | Always |
| ClusterRole and ClusterRoleBinding | `<namespace>-<name>` | Always |
| Role and RoleBinding, in each listed namespace | `<namespace>-<name>` | `config.datastore.namespaces` lists namespaces |
| ConfigMap (`iam.toml`) | `<name>-config` | Always |
| ConfigMap | `iam-client`, in `iamClient.namespace` | `iamClient.create` |
| Deployment | `<name>` | Always |
| Service (gRPC 9090, HTTP 8080, metrics 9464) | `<name>` | Always |
| PodDisruptionBudget (`maxUnavailable: 1`) | `<name>` | `podDisruptionBudget.enabled` (on by default) |
| HorizontalPodAutoscaler | `<name>` | `autoscaling.enabled` (on by default) |
| VerticalPodAutoscaler | `<name>` | `verticalAutoscaling.enabled` (on by default), and the cluster serves `autoscaling.k8s.io/v1` |
| PeerAuthentication and DestinationRule | `<name>` | `istio.enabled`, and `istio.mtls.mode` is not `none` |

`<name>` is the release name, or `nameOverride`.

The pods:
- **Probes:** `/healthz` for liveness and startup, `/readyz` for readiness, over HTTP on port 8080. A pod is ready
  once it has loaded the resources.
- **Security:** they run as UID 65532 with a read-only root filesystem and no capabilities.
- **Placement:** they spread across zones, then nodes.
- **Restarts:** they roll when `iam.toml` changes, through the `cloud.streamnative.io/checksum-config` annotation.
- **Metrics:** Prometheus format on port 9464 (`prometheus.io/*` annotations).

`helm template` doesn't see the cluster's APIs or version. Pass `--api-versions
autoscaling.k8s.io/v1/VerticalPodAutoscaler` to render the VPA, and `--kube-version` for the Service's
`trafficDistribution: PreferClose` (Kubernetes 1.31 and later).

## Values

| Value | Default |
|---|---|
| `nameOverride` | the release name |
| `image.repository`, `.tag`, `.digest`, `.pullPolicy` | `docker.io/streamnative/iam`, the chart's `appVersion` (`v2.0.2`), none, unset. A digest wins over the tag |
| `replicas` | `2`, used only with autoscaling off |
| `minReadySeconds` | `10` |
| `podDisruptionBudget.enabled` | `true` |
| `autoscaling.enabled`, `.minReplicas`, `.maxReplicas`, `.targetCPUUtilizationPercentage` | `true`, `2`, `10`, `70` |
| `verticalAutoscaling.enabled`, `.updateMode`, `.minMemory`, `.maxMemory` | `true`, `Recreate`, `512Mi`, `16Gi` |
| `pod.labels`, `.nodeSelector`, `.tolerations`, `.imagePullSecrets`, `.resources` | resources: requests 500m CPU and 1Gi, limit 2Gi |
| `istio.enabled`, `.revision`, `.dataplaneMode`, `.mtls` | `false`, `default`, `sidecar`, `null` (PERMISSIVE; `{}` is STRICT; `{mode: none}` opts the pods out of the mesh) |
| `istio.peerAuthenticationApiVersion`, `.destinationRuleApiVersion` | `v1`, or `v1beta1` when only that is served |
| `config` | `{}` |
| `rbac.apiGroups` | `[k8s.streamnative.io]` |
| `revocationSecrets` | `[]` |
| `iamClient.create`, `.namespace`, `.target` | see above |

**Checks:**
- **The schema** checks each value's type, the bounds and the enums. It refuses unknown values, such as a misspelt
  `replica`.
- **The templates** refuse:
  - a missing `pod.resources.limits.memory` (the service sizes its backpressure from it);
  - a missing CPU request, or `minReplicas` over `maxReplicas`, when autoscaling is on;
  - fewer than 2 pods (`replicas`, or `autoscaling.minReplicas` with autoscaling on) while the PodDisruptionBudget is on;
  - a `server` table in `config`;
  - a `datastore.namespaces` entry that isn't a namespace name;
  - a `null` in `config`.

### Autoscaling

Both autoscalers are on by default. They don't conflict: the HorizontalPodAutoscaler scales the number of pods on
CPU, and the VerticalPodAutoscaler sizes only their memory.

- **HorizontalPodAutoscaler:** 2 to 10 pods at 70% of the CPU request. While it is on, the Deployment has no
  `replicas` field. Turning it on for a release that had it off briefly scales the Deployment to one pod, until the
  autoscaler acts, so do that at a quiet time. With Argo CD, ignore differences in the Deployment's `/spec/replicas`.
- **VerticalPodAutoscaler:** memory requests and limits between 512Mi and 16Gi. It needs the VPA CRDs
  (`autoscaling.k8s.io/v1`). On a cluster without them, the chart skips it without a message. `helm template`
  doesn't see the cluster's APIs: pass `--api-versions autoscaling.k8s.io/v1/VerticalPodAutoscaler` to render it.
  With `updateMode: Recreate`, the VPA applies a new size by evicting pods. Evictions go through the
  PodDisruptionBudget, so one pod at a time is replaced. The service reads its memory limit once at start, so the
  VPA never resizes pods in place. Set `verticalAutoscaling.enabled: false`, or `updateMode: Off` for
  recommendations only, to keep the sizes you set in `pod.resources`.

### `config`

`config` is `iam.toml` as an object, with one nested object per table. Settings you leave out keep the service's
defaults. The `[server]` table belongs to the chart.

| Table | Keys |
|---|---|
| `datastore` | `namespaces`: the namespaces to read; empty means all |
| `authentication` | `providers`: OIDC providers trusted in every namespace, each with `name`, `discovery-url`, optional `revocation` and `permanent-tokens` token lists, and `pools` (`name`, `expression`, optional `subject-claim`, `auth-type`); see [Revocation lists](#revocation-lists) |
| `limits` | `max-request-bytes` (1048576), `request-timeout-seconds` (10) |
| `backpressure` | `high-watermark-percent` (20), `low-watermark-percent` (15), `wait-ms` (100), `heap-guard-percent` (90): shares of the memory limit |
| `connections` | `max` (4096), `header-read-timeout-seconds` (10), `idle-timeout-seconds` (120), `max-header-bytes` (65536) |
| `connections.http2` | `max-concurrent-streams` (200), `keepalive-interval-seconds` (30), `keepalive-timeout-seconds` (10) |

```yaml
config:
  limits:
    request-timeout-seconds: 30
```

### RBAC

The service only reads.

| Scope | IAM resources (`get`, `list`, `watch`) | Secrets, by name |
|---|---|---|
| ClusterRole, without `datastore.namespaces` | `roles`, `rolebindings`, `oidcproviders`, `identitypools` and `clusterroles` in each `rbac.apiGroups` group | `get` on the `revocationSecrets`; `list` and `watch` on those that `config.authentication.providers` names |
| ClusterRole, with `datastore.namespaces` | `clusterroles` only | none |
| Role in each listed namespace | `roles`, `rolebindings`, `oidcproviders`, `identitypools` | `get` on the `revocationSecrets` |

The service lists every IAM kind that the cluster serves, and one it may not read stops it from loading. So
`clusterroles` is always granted, even where no CRD defines it yet.

### Revocation lists

A provider's token lists (`revocation`, and `permanent-tokens` for tokens without an expiry) are read from a Secret,
`{type: KubernetesSecret, name, key}`. The service reads a list's Secret with `get` and reads it again every 30
seconds. List their names in `revocationSecrets`, which grants `get` on those names only. If a list's Secret isn't
granted, the service logs the error and can't check tokens against that list.

The service also watches the Secrets that the providers in `config.authentication.providers` name, in every
namespace, so a change applies at once. The chart grants that `list` and `watch`, by name, only for those Secrets,
only when they are in `revocationSecrets`, and only without `datastore.namespaces` (a Role can't grant a watch in every
namespace). Otherwise the watch is refused, the service logs a warning, and changes apply at the next read.

**Define a provider that needs token lists in the config.** A provider in `config.authentication.providers` is
trusted in every namespace. Its lists also name the namespace their Secret is read in: `namespace` is a CEL
expression over the verified token's claims (`aud` is always a list), here a fixed one:

```yaml
revocationSecrets: [oidc-token-lists]
config:
  authentication:
    providers:
      - name: keys
        discovery-url: https://issuer.example.com/.well-known/openid-configuration
        revocation:
          type: KubernetesSecret
          name: oidc-token-lists
          key: revocation-list.json
          namespace: "'pulsar'"
        pools:
          - name: keys
            expression: "'pulsar' in claims.aud"
```

With `datastore.namespaces`, the Secret's namespace must be one of them: the Secret grant is in those namespaces only.

**An `OIDCProvider` resource can't carry token lists yet.** The CRD that the sn-operator chart installs defines only
`revocation: {enabled: true}` and `permanentTokens: {enabled: true}`, so Kubernetes drops `type`, `name` and `key`, and
this version of the service doesn't read the `enabled` form. If an `OIDCProvider` resource relies on revocation or
permanent tokens today, move that provider into `config.authentication.providers` as above, or defer the migration:
turning those lists off removes the protection they give.

## Availability during restarts

With the defaults, the IAM pods never all restart at once, whatever replaces them:

| Cause | What keeps a pod serving |
|---|---|
| Rollout (new image, settings or `iam.toml`) | `RollingUpdate` with `maxSurge: 1` and `maxUnavailable: 0`: a new pod starts first, and an old one stops only after the new one has been Ready for `minReadySeconds` (10) |
| Node drain, VerticalPodAutoscaler `Recreate` | Both evict through the Kubernetes eviction API, which honours the PodDisruptionBudget (`maxUnavailable: 1`, same selector as the Deployment): one pod at a time. The VPA also evicts only while at least 2 pods run |
| Scale-down | The HorizontalPodAutoscaler keeps at least 2 pods and removes at most 1 a minute |
| Node or zone loss | Pods spread across zones, then nodes (best effort: on a single node or zone they still schedule) |

A pod is Ready only once it has loaded every IAM resource it serves (`/readyz`), and it stops being Ready while its
heap guard refuses calls, so traffic and the rollout wait for it. A new pod fetches each issuer's signing keys on its
first call for that issuer, so those first calls take a little longer.

The chart refuses fewer than 2 pods while the PodDisruptionBudget is on: with one pod, the budget can't protect it, and
a node drain or VPA eviction stops the service. To run a single pod, for a test, set
`podDisruptionBudget.enabled: false` and accept that downtime. Losing several nodes at once, or deleting pods
directly, bypasses these safeguards.

## Migrate from an sn-operator `IAM` resource

Clusters where an `IAM` resource exists have an sn-operator-managed service named after it, usually `iam`. Run this
chart next to it under another name, move the brokers to it, then remove the old one. The brokers always have a
service to call.

If an `OIDCProvider` resource relies on revocation or permanent tokens, move it into the config first, or wait: see
[Revocation lists](#revocation-lists).

1. **With the current sn-operator still running,** install the chart under another release name, with the same
   `config` as the resource's `spec.config`:

   ```sh
   helm install iam-service charts/iam -n <sn-operator namespace> -f values.yaml
   ```

   This creates `iam-client` with the target `iam-service.<namespace>.svc.cluster.local:9090`. Earlier sn-operator
   releases ignore it, and their brokers keep calling the old service. Both services read the same resources and
   answer the same way.
2. **Upgrade sn-operator** to a release that reads `iam-client`. Brokers with IAM enabled roll to the new target.
   Check that no `IAMTargetNotConfigured` events remain:

   ```sh
   kubectl get events -A --field-selector reason=IAMTargetNotConfigured
   ```

   A broker whose `spec.config.custom` sets `snIamTarget` keeps that target and raises no event, so it may still
   call the old service. Remove or update those entries, then check the target each broker with IAM enabled uses
   (the broker's ConfigMap): every line must show the new target.

   ```sh
   kubectl get pulsarbrokers.pulsar.streamnative.io -A -o jsonpath='{range .items[*]}{.metadata.namespace}/{.metadata.name}{"\t"}{.spec.config.custom}{"\n"}{end}' | grep snIamTarget
   kubectl get configmaps -A -o jsonpath='{range .items[?(@.data.PULSAR_PREFIX_snIamTarget)]}{.metadata.namespace}/{.metadata.name}{"\t"}{.data.PULSAR_PREFIX_snIamTarget}{"\n"}{end}'
   ```

   Helm doesn't delete CRDs, so the `IAM` resource and its service are still there, no longer managed.
3. **Remove the old service** once every broker with IAM enabled has rolled and uses the new target. The `IAM`
   resource keeps a finalizer that no controller removes any more. Clear it, then delete the resource: Kubernetes
   removes the Deployment, Service and other objects it owns. Then delete the cluster-wide RBAC and the CRD:

   ```sh
   kubectl get iams.k8s.streamnative.io -A -o jsonpath='{range .items[*]}{.metadata.namespace}{" "}{.metadata.name}{"\n"}{end}' |
     while read ns name; do
       kubectl -n "$ns" patch iams.k8s.streamnative.io "$name" --type=merge -p '{"metadata":{"finalizers":null}}'
     done
   kubectl delete iams.k8s.streamnative.io --all -A
   kubectl delete clusterrolebinding,clusterrole -l iam.k8s.streamnative.io/name
   kubectl delete rolebinding,role -A -l iam.k8s.streamnative.io/name
   kubectl delete crd iams.k8s.streamnative.io
   ```

   This chart's objects don't carry the `iam.k8s.streamnative.io/name` label, so these commands leave them alone.

On a cluster without an `IAM` resource, install the chart as `iam` before you upgrade sn-operator. Otherwise brokers
with IAM enabled stop being reconciled until `iam-client` exists.

## Upgrade

Review your saved values, then run `helm upgrade` with the new chart. Pods roll only when the image, the pod
settings or `iam.toml` change. A change to `config.datastore.namespaces` changes the RBAC: Roles for namespaces you
remove are deleted.

## Release

The chart is released from tags `iam-<version>` on `main`, like the other charts in this repository.
`ci/scan-values.yaml` pins the image by digest for the release build's lint and scan.
