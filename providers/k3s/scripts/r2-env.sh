#!/bin/bash
# Sourced after config.sh to give Terraform's S3 backend access to R2. The Cloudflare API token doubles as
# the R2 key: its ID is the access key ID and the SHA-256 of its value is the secret access key.

: "${CLOUDFLARE_API_TOKEN:?CLOUDFLARE_API_TOKEN must be set}"

export AWS_ENDPOINT_URL_S3 AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY
AWS_ENDPOINT_URL_S3="https://$(config account_id).r2.cloudflarestorage.com"
AWS_ACCESS_KEY_ID=$(
    curl --silent --fail --header "Authorization: Bearer $CLOUDFLARE_API_TOKEN" \
        "https://api.cloudflare.com/client/v4/accounts/$(config account_id)/tokens/verify" | yq -p json '.result.id'
)
AWS_SECRET_ACCESS_KEY=$(printf %s "$CLOUDFLARE_API_TOKEN" | sha256sum | cut -d ' ' -f 1)
