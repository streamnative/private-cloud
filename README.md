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

### Releasing the sn-operator chart

The `charts/sn-operator` chart is released from `main`:

1. Open a pull request that sets `version` in `charts/sn-operator/Chart.yaml` to the new chart version, sets
   `appVersion` to the sn-operator release the chart deploys (for example `v0.21.24`), and syncs `crds/` from that
   release.
2. Once it is merged, a project maintainer pushes the tag `sn-operator-<version>` (for example `sn-operator-0.21.3`)
   on the merge commit on `main`.
3. A release maintainer then runs the release pipeline for that tag (pushing the tag alone publishes nothing). It
   packages the chart at the tag, signs it, publishes `sn-operator-<version>.tgz`, its SBOM, and the chart's
   signature, provenance and SBOM attestation bundles on the GitHub Release for the tag, and adds the chart to
   https://charts.streamnative.io. The Release notes show how to verify them.
