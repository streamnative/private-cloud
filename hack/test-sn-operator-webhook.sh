#!/usr/bin/env bash
# Offline chart checks. Requires Helm 3, Mike Farah yq 4 and jq.
set -euo pipefail
cd "$(dirname "$0")/.."

checkWebhookEnv() {
  local expected=$1
  shift
  helm template demo charts/sn-operator -n operators --show-only templates/deployment.yaml "$@" |
    yq -o=json '.spec.template.spec.containers[0].env' - |
    jq -e --arg expected "$expected" '
      [.[] | select(.name == "SN_OPERATOR_WEBHOOK_ENABLE").value] == [$expected]
    ' >/dev/null
}

checkWebhookEnv false
checkWebhookEnv false --set-string 'env[0].name=EXTRA,env[0].value=custom'
checkWebhookEnv true --set-string 'env[0].name=SN_OPERATOR_WEBHOOK_ENABLE,env[0].value=true'
checkWebhookEnv false --set-string 'env[0].name=SN_OPERATOR_WEBHOOK_ENABLE,env[0].value=false'
echo 'sn-operator webhook checks passed'
