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

Before installing StreamNative Private Cloud, you need to import a valid license. You can contact StreamNative to apply for a [free trial](https://streamnative.io/deployment/private-cloud-license). 

### Quick Start

Follow our [Quick Start](https://docs.streamnative.io/private/private-cloud-quickstart) guide to quickly provision and manage Pulsar clusters with the StreamNative Private Cloud.

### StreamNative Console

Keep your current Console installation while evaluating v2. The v1 and v2
labels refer to the `sn-console` Helm chart generations. The operator-managed
`Console` resource is another way to deploy the legacy application.

| Capability | v1 · Existing installations | v2 · Release candidate |
| --- | --- | --- |
| Installation | [Operator-managed Console example](console/console.yaml) or [sn-console 1.x](https://github.com/streamnative/charts/tree/sn-console-1.13.0/charts/sn-console) | [sn-console 2.0.0-rc.0](charts/sn-console/README.md) |
| Console image | `streamnative/private-cloud-console` | `streamnative/sn-console` |
| Sign-in | The 1.x chart includes Pulsar JWT, Vault and SSO settings for Google, Azure and Okta. | Auth0 SPA with PKCE and an organization-specific audience. The local API reports permissions from workload identity pools and role bindings. |
| Pulsar connections | Configure the broker web service URL and authentication for the installation. | Discover Pulsar clusters across selected namespaces. Brokers enforce Pulsar Admin permissions. |
| Workload routing | The legacy example points Console at a configured service endpoint. | A separate controller maintains Istio routes for Pulsar Admin and optionally Kafka Admin and Schema Registry. An externally managed proxy is also supported. |

**To move to v2**, install a separate release with new values and hostnames.
Follow the [migration steps](charts/sn-console/README.md#migrate-from-v1)
before switching traffic. Existing v1 deployments can continue using their current configuration.

### IAM service

The [`iam` chart](charts/iam/README.md) deploys the StreamNative IAM service for Pulsar brokers that have IAM enabled.
Install it in sn-operator's namespace, where it also creates the `iam-client` ConfigMap that tells sn-operator where
those brokers reach the service. The `OIDCProvider`, `IdentityPool`, `Role` and `RoleBinding` CRDs come with the
sn-operator chart. The chart isn't released yet: it waits for a public image of the service.

### Releasing the sn-operator chart

The `charts/sn-operator` chart is released from tags on `main`, after the sn-operator release it deploys:

1. Open a pull request that sets `version` in `charts/sn-operator/Chart.yaml` to the new chart version (`X.Y.Z`, or
   `X.Y.Z-rc.N` for a release candidate), sets `appVersion` to the sn-operator release the chart deploys (for example
   `v0.21.24`), and syncs `crds/` from that release. A final chart version can't deploy a release candidate of
   sn-operator. The chart declares no dependencies. The only images it may deploy by tag are the sn-operator images
   at `appVersion`: leave `image.manager.tag` empty so the image tag follows `appVersion`. Any other image must be
   pinned by digest.
2. Once it is merged, a maintainer pushes the tag `sn-operator-<version>` (for example `sn-operator-0.21.3`) on the
   merge commit on `main`. The tag must point to a commit on `main`, and `version` in `Chart.yaml` at that commit must
   be `<version>`.
3. A release maintainer then runs the release pipeline for that tag (pushing the tag alone publishes nothing). It
   packages the chart at the tag, signs it, publishes `sn-operator-<version>.tgz`, its SBOM, and the chart's
   signature, provenance and SBOM attestation bundles on the GitHub Release for the tag, and adds the chart to
   https://charts.streamnative.io. It refuses a chart whose `appVersion` is not an sn-operator release already
   published and signed. The Release notes show how to verify the chart with the StreamNative product public key.
