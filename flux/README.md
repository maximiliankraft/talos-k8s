# Flux configuration

- `flux-instance.yaml` is the persistent desired configuration for the live
  FluxInstance. Helmfile applies it after installing/upgrading the operator.
- `crds/flux-custom-resources.yaml` is a readable snapshot of all 18 Flux
  Operator and Flux Toolkit CRDs currently installed in the cluster. The
  versioned operator Helm chart installs and owns these CRDs; the snapshot is
  informational and must not be applied independently.
- `crds/README.md` explains how to refresh the CRD snapshot after upgrades.
- `cluster/` stores the ImageRepository, ImagePolicy, ImageUpdateAutomation,
  learn HelmRelease, and its Helm values ConfigMap.

The operator chart values are in `../environments/flux-operator.values.yaml`.

`cluster/` contains the Flux-managed learn HelmRelease, image scan policy, and
image update automation. The FluxInstance sync watches that path. The Helmfile
`learn` release is removed so it cannot compete with the Flux HelmRelease.
Flux Git reconciliation is currently blocked: GitHub advertises the cluster
repository with SHA-256 object IDs, but the installed source-controller rejects
that object format. The image automation cannot scan/update its Git source until
the source can be fetched.
