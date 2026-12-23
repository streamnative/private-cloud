#!/usr/bin/env bash
# Offline chart checks. Requires Helm 3, Mike Farah yq 4 and jq.
set -euo pipefail
cd "$(dirname "$0")/.."

render() {
  helm template demo charts/sn-operator -n operators "$@" |
    yq eval -o=json -I=0 '.' - | jq -s 'map(select(. != null))'
}

reject() {
  local expected=$1 output
  shift
  if output=$(helm template demo charts/sn-operator -n operators "$@" 2>&1); then
    echo "Expected render failure: $expected" >&2
    exit 1
  fi
  grep -Fq "$expected" <<<"$output" || { echo "$output" >&2; exit 1; }
}

scoped=(--set watchNamespaces=pulsar)
enabled=(--set istio.rbac.create=true)

# Explicit null keeps the Deployment and manager RBAC in the install namespace.
checkInstallScope() {
  local namespace=$1
  shift
  render --set watchNamespaces=null "$@" | jq -e --arg ns "$namespace" '
    [.[] | select(.kind=="Deployment")][0] as $deploy |
    $deploy.metadata.namespace==$ns and
    ([$deploy.spec.template.spec.containers[0].args[] | select(startswith("--watch-namespace="))]==["--watch-namespace="+$ns]) and
    ([.[] | select(.metadata.name | contains("-manager-cluster-role")) | [.kind,.metadata.namespace]]==[["Role",$ns]]) and
    ([.[] | select(.metadata.name | contains("-manager-rolebinding")) | [.kind,.metadata.namespace]]==[["RoleBinding",$ns]]) and
    ([.[] | select(.metadata.namespace=="istio-system") | .kind] | sort)==["Role","RoleBinding"]' >/dev/null
}
checkInstallScope operators
checkInstallScope tenant --set namespace=tenant

render "${scoped[@]}" --set istio.rbac.create=false | jq -e '
  all(.[]; .metadata.namespace != "istio-system") and
  all(.[] | select(.kind=="Deployment").spec.template.spec.containers[].env[];
      .name != "ISTIO_NAMESPACE")' >/dev/null

render "${scoped[@]}" | jq -e '
  [.[] | select(.metadata.namespace=="istio-system")] as $extra |
  ($extra | length)==2 and
  ([.[] | select(.kind=="Deployment")][0].spec.template.spec as $pod |
   ($pod.containers[0].args | index("--watch-namespace=pulsar") != null) and
   ([$pod.containers[0].env[] | select(.name=="ISTIO_NAMESPACE").value]==["istio-system"]) and
   ([$extra[] | select(.kind=="Role")][0] as $role |
    [$extra[] | select(.kind=="RoleBinding")][0] as $binding |
    $binding.roleRef=={apiGroup:"rbac.authorization.k8s.io",kind:"Role",name:$role.metadata.name} and
    $binding.subjects==[{kind:"ServiceAccount",name:$pod.serviceAccountName,namespace:"operators"}] and
    $role.rules==[
      {apiGroups:["apps"],resources:["deployments"],verbs:["get","list","watch"]},
      {apiGroups:["networking.istio.io"],resources:["envoyfilters"],verbs:["get","list","watch","create","update","delete"]},
      {apiGroups:["security.istio.io"],resources:["authorizationpolicies","requestauthentications"],verbs:["get","list","watch"]}
    ]))' >/dev/null

render "${scoped[@]}" "${enabled[@]}" --set namespace=tenant --set istio.namespace=mesh \
  --set serviceAccount.create=false --set serviceAccount.name=existing \
  --set istio.rbac.manageMetricsPolicies=true | jq -e '
  any(.[]; .kind=="RoleBinding" and .metadata.namespace=="mesh" and
      .subjects==[{kind:"ServiceAccount",name:"existing",namespace:"tenant"}]) and
  any(.[]; .kind=="Role" and .metadata.namespace=="mesh" and
      any(.rules[]; .apiGroups==["security.istio.io"] and
          .verbs==["get","list","watch","create","update","delete"])) and
  any(.[] | select(.kind=="Deployment").spec.template.spec.containers[].env[];
      .name=="ISTIO_NAMESPACE" and .value=="mesh")' >/dev/null

# No redundant Role for a namespace already covered by the manager.
noExtraRole() {
  render "${enabled[@]}" "$@" | jq -e '
    all(.[] | select(.kind=="Role" or .kind=="RoleBinding");
        .metadata.name | endswith("-istio") | not)' >/dev/null
}
render | jq -e '
  any(.[]; .kind=="ClusterRole" and (.metadata.name | endswith("-manager-cluster-role"))) and
  any(.[]; .kind=="ClusterRoleBinding" and (.metadata.name | endswith("-manager-rolebinding"))) and
  all(.[]; .metadata.namespace != "istio-system") and
  all(.[] | select(.kind=="Deployment").spec.template.spec.containers[0].args[];
      startswith("--watch-namespace=") | not)' >/dev/null
noExtraRole --set 'watchNamespaces=pulsar\,istio-system'
noExtraRole "${scoped[@]}" --set namespace=istio-system

reject 'watchNamespaces must be a comma-separated string or null' --set watchNamespaces=false
reject 'istio.namespace is required' "${enabled[@]}" --set istio.namespace=
reject 'valid Kubernetes namespace' "${enabled[@]}" --set istio.namespace=Bad.Name
reject 'istio.rbac.create must be a boolean' --set-string istio.rbac.create=false
reject 'manageMetricsPolicies must be a boolean' "${enabled[@]}" --set-string istio.rbac.manageMetricsPolicies=false
reject 'set serviceAccount.name' "${scoped[@]}" "${enabled[@]}" --set serviceAccount.create=false
reject 'set istio.namespace instead' "${enabled[@]}" --set 'env[0].name=ISTIO_NAMESPACE,env[0].value=other'
echo 'sn-operator Istio RBAC checks passed'
