#!/bin/bash
# Adds the environment's cluster to the local kubeconfig using the current provider credentials
set -euo pipefail
source "$(dirname "$0")/config.sh"

case $PROVIDER in
aws)
    aws eks update-kubeconfig \
        --name "$(config cluster_name)" \
        --region "$(config region)"
    ;;
gcp)
    gcloud container clusters get-credentials "$(config cluster_name)" \
        --project "$(config project)" \
        --location "$(config zone)"
    ;;
k3s)
    API_SERVER=$(config api_server)
    KUBECONFIG_FILE=${KUBECONFIG:-$HOME/.kube/config}
    KUBECONFIG_FILE=${KUBECONFIG_FILE%%:*}
    CLUSTER=$(mktemp)
    MERGED=$(mktemp)
    trap 'rm -f "$CLUSTER" "$MERGED"' EXIT
    # The server's admin kubeconfig points at localhost and names its cluster, user and context default
    tailscale ssh "root@$API_SERVER" cat /etc/rancher/k3s/k3s.yaml |
        NAME="k3s-$ENVIRONMENT" SERVER="https://$API_SERVER:6443" yq '
            (.clusters[].name, .users[].name, .contexts[].name, .contexts[].context.cluster,
                .contexts[].context.user, .["current-context"]) = env(NAME)
            | .clusters[].cluster.server = env(SERVER)' >"$CLUSTER"
    # Listed first so its entries replace those from an earlier run
    mkdir -p "$(dirname "$KUBECONFIG_FILE")"
    KUBECONFIG="$CLUSTER:$KUBECONFIG_FILE" kubectl config view --flatten >"$MERGED"
    install -m 600 "$MERGED" "$KUBECONFIG_FILE"
    ;;
*)
    echo "ERROR: Unsupported provider $PROVIDER" >&2
    exit 1
    ;;
esac
