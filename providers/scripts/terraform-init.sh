#!/bin/bash
# Initialises the provider's Terraform working directory against the environment's remote state
set -euo pipefail
source "$(dirname "$0")/config.sh"

case $PROVIDER in
aws)
    terraform -chdir=providers/aws init -reconfigure \
        -backend-config="bucket=tf-state-bucket-$(config account)" \
        -backend-config="key=$ENVIRONMENT/terraform.tfstate" \
        -backend-config="region=$(config region)" \
        -backend-config="dynamodb_table=tf-state-table"
    ;;
gcp)
    terraform -chdir=providers/gcp init -reconfigure \
        -backend-config="bucket=tf-state-bucket-$(config project)" \
        -backend-config="prefix=$ENVIRONMENT"
    ;;
k3s)
    source providers/k3s/scripts/r2-env.sh
    BUCKET=$(config state_bucket)
    R2_BUCKETS_URL="https://api.cloudflare.com/client/v4/accounts/$(config account_id)/r2/buckets"
    # Creates the state bucket on the first run, so a new account needs no separate bootstrap for it
    if ! curl --silent --fail --output /dev/null --header "Authorization: Bearer $CLOUDFLARE_API_TOKEN" \
        "$R2_BUCKETS_URL/$BUCKET"; then
        curl --silent --fail-with-body --header "Authorization: Bearer $CLOUDFLARE_API_TOKEN" \
            --header 'Content-Type: application/json' --data "{\"name\": \"$BUCKET\"}" "$R2_BUCKETS_URL"
    fi
    terraform -chdir=providers/k3s init -reconfigure \
        -backend-config="bucket=$(config state_bucket)" \
        -backend-config="key=$ENVIRONMENT/terraform.tfstate"
    ;;
*)
    echo "ERROR: Unsupported provider $PROVIDER" >&2
    exit 1
    ;;
esac
