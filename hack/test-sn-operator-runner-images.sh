#!/usr/bin/env bash
# Offline chart checks. Requires Helm, Mike Farah yq 4 and jq.
set -euo pipefail
cd "$(dirname "$0")/.."

chart=charts/sn-operator
render() {
  helm template demo "$chart" -n operators --show-only templates/deployment.yaml "$@" |
    yq -o=json '.spec.template.spec.containers[0].env' - |
    jq -e '[.[] | select(.name | test("^SN_OPERATOR_DEFAULT_.*_RUNNER_IMAGE$"))]
      | if (map(.name) | unique | length) != length then error("duplicate environment variable") else from_entries end'
}

reject() {
  local output
  if output=$(helm template demo "$chart" "$@" 2>&1); then
    echo "Expected failure for $*" >&2
    exit 1
  fi
  grep -Fq defaultFunctionRunnerImages <<<"$output" || { echo "$output" >&2; exit 1; }
}

defaults=$(yq -o=json '.defaultFunctionRunnerImages' "$chart/values.yaml")
render | jq -e --argjson pins "$defaults" '
  . == {
    SN_OPERATOR_DEFAULT_GENERIC_BASE_RUNNER_IMAGE: $pins.genericBase,
    SN_OPERATOR_DEFAULT_GENERIC_PYTHON_RUNNER_IMAGE: $pins.genericPython,
    SN_OPERATOR_DEFAULT_GENERIC_NODE_RUNNER_IMAGE: $pins.genericNode,
    SN_OPERATOR_DEFAULT_SN_JAVA_RUNNER_IMAGE: $pins.snJava,
    SN_OPERATOR_DEFAULT_AGENT_TRIGGER_RUNNER_IMAGE: $pins.agentTrigger
  } and all(.[]; test(":v?[0-9]+[.][0-9]+[.][0-9]+@sha256:[0-9a-f]{64}$"))
' >/dev/null

image="mirror.example.com:5000/runner:v1@sha256:$(printf 'a%.0s' {1..64})"
render --is-upgrade --set-string "defaultFunctionRunnerImages.genericBase=$image" \
  --set-string defaultFunctionRunnerImages.snJava= |
  jq -e --arg image "$image" 'length == 4 and .SN_OPERATOR_DEFAULT_GENERIC_BASE_RUNNER_IMAGE == $image
    and (has("SN_OPERATOR_DEFAULT_SN_JAVA_RUNNER_IMAGE") | not)' >/dev/null
render --set defaultFunctionRunnerImages=null | jq -e 'length == 0' >/dev/null
reject --set defaultFunctionRunnerImages.genericNodejs=typo
reject --set defaultFunctionRunnerImages.snJava=true
reject --set-string "defaultFunctionRunnerImages.genericBase=bad image"
reject --set 'env[0].name=SN_OPERATOR_DEFAULT_GENERIC_NODE_RUNNER_IMAGE,env[0].value=other'
