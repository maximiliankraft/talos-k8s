# `flux-custom-resources.yaml` is a readable snapshot of the 18 Flux Operator and
# Flux Toolkit CRDs currently installed in the cluster. It is informational,
# not a Helmfile apply input. The Flux Operator Helm release and FluxInstance
# manage these CRDs; do not apply or delete this snapshot independently.
#
# Refresh from the live cluster after changing Flux Operator or Flux versions.
# Remove each CRD's status and cluster-generated metadata before committing.
