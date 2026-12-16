#!/bin/bash
# Prompts for the secrets and variables a provider workflow needs that are kept out of the repository
set -euo pipefail
source "$(dirname "$0")/config.sh"

case $PROVIDER in
aws) ;;
gcp)
    gh variable set GCP_ADMIN_EMAIL --env "$ENVIRONMENT"
    ;;
k3s)
    # User API token with Cloudflare Tunnel edit, Workers R2 Storage edit, and DNS edit and zone read on the domain
    gh secret set CLOUDFLARE_API_TOKEN --env "$ENVIRONMENT"
    # Tailscale OAuth client with auth keys write for tag:ci, letting the workflow reach the cluster API
    gh secret set TS_OAUTH_CLIENT_ID --env "$ENVIRONMENT"
    gh secret set TS_OAUTH_SECRET --env "$ENVIRONMENT"
    gh secret set K3S_SECRET_STORE --env "$ENVIRONMENT" <providers/k3s/secret-store.yaml
    ;;
*)
    echo "ERROR: Unsupported provider $PROVIDER" >&2
    exit 1
    ;;
esac

# Personal access token with read access to the repository contents, used by ArgoCD to read the manifests
gh secret set GH_TOKEN --env "$ENVIRONMENT"
