# StreamNative Operator chart changelog

## 0.22.2

The chart now deploys sn-operator v0.22.11 by default. If you set `image.manager.tag`,
update it to `v0.22.11` or remove the override to use the chart default.

| Default image | Tag | Multi-platform index digest |
| --- | --- | --- |
| `docker.io/streamnative/sn-operator` | `v0.22.11` | `sha256:68d2f3853649e29671a2c021bcadebffb3777d327bfa3e557a34e928fad6528f` |

### Chart upgrade notes

- When upgrading from 0.22.0, review the [watch scope and admission webhook defaults](README.md)
  introduced in 0.22.1. The operator watches all namespaces and disables admission webhooks
  by default.
- The chart now matches the CRDs shipped with the operator. New installations no longer
  install the obsolete `KafkaVkcGateway` CRD. A Helm upgrade leaves existing CRDs in place.
  The `RoleBinding` and `VirtualKafkaCluster` updates only change descriptions and field order.

### Operator v0.22.11

#### Security

- Updated the Go toolchain to 1.26.12 and `golang.org/x/net` to v0.64.0 to address
  CVE-2026-97044 and CVE-2026-97047. Standard operator images now use a minimal
  `scratch` runtime that removes BusyBox and `ssl_client`, addressing
  CVE-2025-60876, CVE-2026-38753, CVE-2026-38754, CVE-2026-38755,
  CVE-2026-124747 and CVE-2026-140044. The image retains CA certificates and a
  writable `/tmp`; the Red Hat image remains on UBI. The UBI Micro runtime was
  refreshed to include the fixed glibc packages for CVE-2026-146838.

#### Bug fixes

- The operator now preserves the `security.istio.io/tlsMode` label on ZooKeeper, BookKeeper, Pulsar
  broker, and Oxia pods when a namespace or workload enables Istio sidecar injection and `spec.istio`
  is omitted or disabled. Removing this label could cause connection resets in clusters that enforce
  strict mTLS, preventing BookKeeper and broker initialization jobs from connecting to ZooKeeper.
  If existing pods have already lost the label, you may need to reinject their sidecars after upgrading.

#### CRDs

No CRD changes since v0.22.8.
