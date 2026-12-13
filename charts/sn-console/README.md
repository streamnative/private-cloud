# StreamNative Console for Private Cloud

Install one Console for an organization and its Pulsar clusters. The chart runs
in your Kubernetes cluster. It does not require access to a hosted Cloud API.

| Component | Responsibility |
| --- | --- |
| Console | Serves the UI, signs users in with Auth0 and calls the local API. |
| Private Cloud API Server | Reports inventory, membership and permissions from the selected namespaces. Only the Console needs access to its ClusterIP Service. |
| Route controller | Watches workloads and Services and maintains one Istio VirtualService for the workload proxy. Runs separately from the API server using the same image. |

This is the `sn-console` v2 release candidate. Use the local chart directory
and supply verified image digests in your site values. The chart has no default
release images yet.

## Migrate from v1

The [sn-console 1.x chart](https://github.com/streamnative/charts/tree/sn-console-1.13.0/charts/sn-console)
and the operator-managed `Console` CR both deploy `streamnative/private-cloud-console`.
You can keep either deployment during the transition. The v2 chart runs
`streamnative/sn-console` and does not adopt or remove the CR.

1. Keep the existing release or CR and its values, credentials and routes.
   Pin the 1.x chart version for any maintenance upgrades.
2. Install v2 under a different release name with separate hostnames and
   fresh values. Register the new Auth0 URLs before signing in. Do not
   upgrade a 1.x release in place or pass its values to v2.
3. [Verify access](#verify-and-upgrade) and switch traffic only after the
   expected allowed and denied operations match. Keep the original routes
   available for rollback until the cutover is complete.

## Before you install

1. Choose the release namespace and the namespaces containing your Pulsar
   workloads. Create them before installation. Install the operator and CRDs for
   `PulsarBroker`, `OIDCProvider`, `IdentityPool`, `Role` and `RoleBinding`.
   The API server watches these resources in every selected workload namespace.
2. Provide separate HTTPS origins for Console and the workload proxy. The example
   below uses an existing Ingress class and TLS Secret for Console, plus an
   existing Istio Gateway serving the proxy hostname on port 443. Configure DNS
   and certificates for both. See [exposure options](#exposure-options) for alternatives.
3. Configure an Auth0 public SPA client with Authorization Code and PKCE. Allow
   only intended users to sign in. With the example values, register the following
   settings and configure the API to issue RS256 access tokens.

   | Auth0 setting | Example |
   | --- | --- |
   | Allowed Callback URLs | `https://console.example.org/api/auth/callback/auth0` |
   | Allowed Web Origins | `https://console.example.org` |
   | Allowed Logout URLs | `https://console.example.org/` |
   | API Identifier | `urn:sn:cloud:example` |

   The API Identifier must be `urn:sn:cloud:<standalone.org>`. The chart derives
   the audience from the organization. No Auth0 client secret is required.
4. In the release namespace, create a Secret named `customer-console-auth` with
   an `AUTH_SECRET` key containing a random session signing secret. Keep this
   Secret stable across upgrades. Use your secret manager or create it once
   with the following commands.

   ```sh
   kubectl create namespace console
   openssl rand -base64 32 | tr -d '\n' | kubectl -n console create secret generic customer-console-auth --from-file=AUTH_SECRET=/dev/stdin
   ```

5. Ensure the nodes can pull both images. For a private registry, create a
   pull Secret in the release namespace and add it to `imagePullSecrets`.
   All three Deployments use this list. A mirror requires its exact host and
   optional port in `imageMirror` plus full digest-pinned references to that
   registry. For mixed-architecture clusters use the multi-platform index
   digests. For a single architecture set `nodeSelector.kubernetes.io/arch`
   using the literal label key in the YAML map.

## Validate release candidates

For a test installation, override either image or both in your site values.
Each field accepts only its corresponding repository under `docker.io/snstage`.
The API server and route controller share `standalone.apiServerImage`.

```yaml
image: docker.io/snstage/sn-console@sha256:<verified-console-index-digest>
standalone:
  apiServerImage: docker.io/snstage/private-cloud-api-server@sha256:<verified-api-index-digest>
```

Before installing, verify each candidate's signature with the StreamNative
product public key and match the signed release tag and digest. A staging
repository can also contain unsigned CI snapshots. Helm checks the repository
and digest format offline and cannot verify provenance. Leave `imageMirror`
unset for these overrides. It cannot enable other staging repositories.

For production, use the verified final digests from `docker.io/streamnative`
as shown below. Final images are rebuilt from the candidate commits and can
have different digests.

## Install

Save the following as `site.yaml` outside the repository. Replace the digest
placeholders with the 64 hexadecimal characters from each verified release.
Adapt the domains, client ID, namespaces, Ingress and Gateway to your cluster.

```yaml
image: docker.io/streamnative/sn-console@sha256:<console-digest>
imagePullSecrets:
  - name: registry
authUrl: https://console.example.org
auth0:
  issuer: https://tenant.example.org/
  clientId: <spa-client-id>
standalone:
  org: example
  instance: default
  namespaces: [pulsar]
  apiServerImage: docker.io/streamnative/private-cloud-api-server@sha256:<api-server-digest>
ingress:
  enabled: true
  className: nginx
  tlsSecretName: console-tls
workloadApiBaseUrl: https://proxy.example.org
workloadProxy:
  gateway:
    namespace: console-gateway
    name: workloads
  pulsarCorsOrigins:
    - exact: https://console.example.org
```

Run these commands from the repository root. Helm and Argo CD can render the
chart offline. Workloads are discovered after deployment.

```sh
helm lint charts/sn-console --strict -f site.yaml
helm template sn-console charts/sn-console -n console -f site.yaml
helm upgrade --install sn-console charts/sn-console -n console -f site.yaml --wait
kubectl -n console get deployments
```

### Exposure options

- To use Istio for Console, disable Ingress and set `consoleGateway.enabled: true`.
  Set `consoleGateway.existingGateway` to `namespace/name`, or supply
  `consoleGateway.credentialName` and `gatewaySelector` to create a Gateway.
  With both options disabled, provide your own HTTPS route to the Console
  Service on port 80.
- To create the workload Gateway, set `workloadProxy.gateway.create: true`,
  its `namespace`, `name` and `credentialName`, and the ingress pod labels in
  `gatewaySelector`. The ingress gateway must have access to the TLS credential.
- With an externally managed proxy, set `workloadProxy.manageRoutes: false` and
  supply its HTTPS origin in `workloadApiBaseUrl`. Omit discovery, gateway creation
  and route admission settings. Only Console and the API server are deployed.

### Access and routing

The API server has read-only access to workload resources. The controller has
a separate ServiceAccount. Its Role allows it to read its configuration and
get, update and delete its own VirtualService. Kubernetes RBAC grants
VirtualService creation across the **entire gateway namespace**.

`workloadProxy.routeAdmissionPolicy` defaults to `false`. The chart warns in
Helm NOTES and the controller logs when the policy is disabled. Use a dedicated
gateway namespace, or protect shared gateways with equivalent admission controls
or the built-in policy. Setting the option to `true` requires Kubernetes 1.30+
and permission to install a cluster-scoped ValidatingAdmissionPolicy and
binding. The policy limits the controller to its designated namespace,
VirtualService name, host and gateway. The controller selects paths and
destinations from workload inventory.

The API server and controller include all Pulsar clusters in
`standalone.namespaces`. An empty list selects the release namespace. Keep
cluster names unique within the organization. The controller omits conflicting
routes and logs their owners.

### Choose the Pulsar cluster UID

Keep any nonempty `cloud.streamnative.io/pulsar-cluster-uid` annotation on
the PulsarBroker. The API server and route controller use it for inventory
and routing. For a standalone broker without a Cloud parent, an absent or
empty annotation selects the PulsarBroker resource's `metadata.uid`.

- **sn-operator v0.22.8 and later** use the same fallback for OIDC and RBAC
  synchronization when the annotation is absent or empty.
- **sn-operator v0.22.7 and earlier** (including v0.21.x) require an explicit
  annotation. A route can work while permissions fail to sync.

For a new cluster, generate a unique lowercase UUID once with
`uuidgen | tr '[:upper:]' '[:lower:]'` and save it in the broker manifest.

If the broker already uses the fallback, read the PulsarBroker UID after the
first install. Set `NAMESPACE` and `BROKER` to the resource namespace and name.

```sh
kubectl -n "$NAMESPACE" get pulsarbroker "$BROKER" -o jsonpath='{.metadata.uid}'
```

Copy the result into the annotation in the source manifest.
Keep the same value on upgrades and restores. Recreating an unannotated
PulsarBroker changes its UID and route path. Restarting a Pod does not.

Verify that the workload route contains `/pulsar-admin/<org>/pulsarcluster-<uid>`.
For the OIDCProvider, IdentityPool, Role and RoleBinding, check that
`status.syncedClusters[<uid>]` equals each object's `metadata.generation`.
If a generation is missing or stale, find the broker by namespace and
name in `status.failedClusters[]` and check its `reason`.

### Optional Kafka Admin and Schema Registry routes

By default the controller discovers Pulsar only. Configuring
`workloadProxy.jwtIssuerHosts` also enables Kafka Admin and Schema Registry
discovery across all selected namespaces. Install the corresponding
`KafkaRestProxy` and `SnSchemaRegistry` CRDs before enabling them. To select
specific kinds and namespaces, add discovery entries as shown below. Pulsar
discovery continues in all inventory namespaces. The ingress listener must
have Istio's JWT filter, and the installer needs permission to create the
EnvoyFilter in the ingress namespace.

```yaml
gatewaySelector:
  istio: ingressgateway
workloadProxy:
  ingressNamespace: istio-system
  jwtIssuerHosts:
    auth: tenant.example.org
  discovery:
    - namespace: pulsar
      kafkaAdmin: "*"
      schemaRegistry: [orders]
```

The gateway checks the organization audience. Configuring these proxy routes
does not add Kafka inventory to the local API. Use `pulsarClusters: "*"` as
the only selector in an entry for Pulsar only. To resolve an ambiguous
advertised domain, set `pulsarAuthorities` in the entry to a map of cluster
names to hostnames.

## Verify and upgrade

- Check that the Deployments are ready. For managed routes, follow the commands
  in Helm NOTES to check the controller and its VirtualService. The controller
  creates the VirtualService after finding a matching workload and Service.
  Do not declare this dynamic resource separately in GitOps.
- Sign in and select the configured organization and instance. With a test
  identity granted tenant, namespace and topic read access, open a permitted
  namespace's Topics page. Check that a second, unauthorized target denies
  access. The broker enforces Pulsar Admin permissions. Reload Console after
  a grant change to refresh the permission review.
- For an existing v2 release, keep the release name, namespace, gateway,
  organization, workload scope and session Secret. If migrating from an
  earlier standalone preview with the same controller, remove the obsolete
  `standalone.enabled`, `cloudApiBaseUrl` and `auth0.audience` keys. Review the
  complete site values against [values.yaml](values.yaml) and run
  `helm upgrade --reset-values` with the updated file. If the existing release
  owns static workload routes, plan a maintenance window to prevent competing
  routes during the transition.
