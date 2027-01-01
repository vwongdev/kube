#!/bin/bash
# Bootstraps an account or project for Terraform management. Workflows re-apply it after the first manual run.
set -euo pipefail
source "$(dirname "$0")/config.sh"

# Whether a secret or variable exists; stdin is kept for the value set_missing pipes in
has() {
    [ "$(gh "$1" list --env "$ENVIRONMENT" --json name --jq "any(.[]; .name == \"$2\")" </dev/null)" = true ]
}

# Sets a secret or variable only when it is missing, so a re-run skips it; change one later with gh secret set or gh variable set.
# Takes the value from the environment variable of the same name when set, otherwise prompts
set_missing() {
    has "$1" "$2" && return
    if [ -n "${!2:-}" ]; then
        printf '%s' "${!2}" | gh "$1" set "$2" --env "$ENVIRONMENT"
    else
        gh "$1" set "$2" --env "$ENVIRONMENT"
    fi
}

# Signs in to Cloudflare through the browser with only the scopes the tokens it creates need, and signs out on exit.
# Uses its own profile to leave any existing cf login alone
cloudflare_login() {
    unset CLOUDFLARE_API_TOKEN # cf prefers it over the login
    export CLOUDFLARE_ACCOUNT_ID
    CLOUDFLARE_ACCOUNT_ID=$(config account_id)
    trap '{ cf auth logout --profile kube-bootstrap; cf auth delete kube-bootstrap; } >/dev/null 2>&1 || true' EXIT
    cf auth create kube-bootstrap --scopes account:read account_api_tokens:create \
        argotunnel.write workers-r2.write workers-r2-bucket-item.write access.write access-acct.write dns.write zone.read >&2
}

cloudflare() {
    cf "$@" --profile kube-bootstrap
}

# Prompts for the missing GitHub environment secrets and variables kept out of the repository first, so their prompts
# come before the slower steps below
case $PROVIDER in
aws) ;;
gcp)
    set_missing variable GCP_ADMIN_EMAIL
    ;;
k3s)
    if ! has secret CLOUDFLARE_API_TOKEN || ! has secret GOOGLE_CLIENT_ID ||
        ! has secret RESTIC_PASSWORD || ! has secret R2_BACKUP_SECRET_ACCESS_KEY; then
        cloudflare_login
    fi
    # Account API token the workflow runs Terraform with
    if ! has secret CLOUDFLARE_API_TOKEN; then
        ZONE_ID=$(cloudflare zones list --name "$(config domain)" | jq -er '.[0].id')
        POLICIES=$(jq -n --arg account "com.cloudflare.api.account.$CLOUDFLARE_ACCOUNT_ID" \
            --arg zone "com.cloudflare.api.account.zone.$ZONE_ID" '[
                {effect: "allow", resources: {($account): "*"}, permission_groups: [
                    {id: "c07321b023e944ff818fec44d8203567"}, # Cloudflare Tunnel Write
                    {id: "bf7481a1826f439697cb59a20b22293e"}, # Workers R2 Storage Write
                    {id: "1e13c5124ca64b72b1969a67e8829049"}, # Access: Apps and Policies Write
                    {id: "bfe0d8686a584fa680f4c53b5eb0de6d"}  # Access: Organizations, Identity Providers, and Groups Write
                ]},
                {effect: "allow", resources: {($zone): "*"}, permission_groups: [
                    {id: "4755a26eedb94da69e1066d98aa820be"}, # DNS Write
                    {id: "c8fed203ed3043cba015a93ad1616f1f"}  # Zone Read
                ]}
            ]')
        TOKEN=$(cloudflare accounts tokens create --name "kube-k3s-$ENVIRONMENT" --policies "$POLICIES" | jq -er .value)
        printf '%s' "$TOKEN" | gh secret set CLOUDFLARE_API_TOKEN --env "$ENVIRONMENT"
    fi
    # Backups must outlive the cluster, so the bucket and password stay out of Terraform, which the destroy workflow empties
    if ! has secret RESTIC_PASSWORD || ! has secret R2_BACKUP_SECRET_ACCESS_KEY; then
        BACKUP_BUCKET=$(config backup_bucket)
        BUCKET_EXISTS=$(cloudflare r2 buckets list --name-contains "$BACKUP_BUCKET" |
            jq --arg name "$BACKUP_BUCKET" 'any(.buckets[]; .name == $name)')
        if ! has secret RESTIC_PASSWORD && [ -z "${RESTIC_PASSWORD:-}" ]; then
            if [ "$BUCKET_EXISTS" = true ]; then
                echo "ERROR: $BACKUP_BUCKET exists, and its backups only open with their original password" >&2
                echo "Export that password as RESTIC_PASSWORD, then re-run" >&2
                exit 1
            fi
            RESTIC_PASSWORD=$(openssl rand -hex 32)
            echo "Save this password in a password manager; backups cannot be restored without it: $RESTIC_PASSWORD" >&2
        fi
        set_missing secret RESTIC_PASSWORD
        [ "$BUCKET_EXISTS" = true ] || cloudflare r2 buckets create --name "$BACKUP_BUCKET" >/dev/null
        # R2 takes the token's ID as the access key ID and the SHA-256 of its value as the secret access key
        if ! has secret R2_BACKUP_SECRET_ACCESS_KEY; then
            POLICIES=$(jq -n --arg bucket "com.cloudflare.edge.r2.bucket.${CLOUDFLARE_ACCOUNT_ID}_default_$BACKUP_BUCKET" '[
                {effect: "allow", resources: {($bucket): "*"}, permission_groups: [
                    {id: "2efd5506f9c8494dacb1fa10a3e7d5b6"} # Workers R2 Storage Bucket Item Write
                ]}
            ]')
            TOKEN=$(cloudflare accounts tokens create --name "$BACKUP_BUCKET" --policies "$POLICIES" | jq -ec '{id, value}')
            jq -j .id <<<"$TOKEN" | gh secret set R2_BACKUP_ACCESS_KEY_ID --env "$ENVIRONMENT"
            jq -j .value <<<"$TOKEN" | sha256sum | cut -d ' ' -f 1 |
                gh secret set R2_BACKUP_SECRET_ACCESS_KEY --env "$ENVIRONMENT"
        fi
    fi
    # The Google OAuth client is registered against the Zero Trust team domain, which only the dashboard can create,
    # so check it exists and print the client's URIs before prompting for it
    if ! has secret GOOGLE_CLIENT_ID; then
        if ! AUTH_DOMAIN=$(cloudflare zero-trust organization get | jq -er .auth_domain); then
            echo "Enable Zero Trust and choose a team name at https://one.dash.cloudflare.com, then re-run" >&2
            exit 1
        fi
        cat >&2 <<EOT
Create a Google OAuth client at https://console.cloud.google.com/auth/clients/create:
  Application type: Web application
  Authorised JavaScript origin: https://$AUTH_DOMAIN
  Authorised redirect URI: https://$AUTH_DOMAIN/cdn-cgi/access/callback
Add each allowed email as a test user under Audience while the app is in testing.
EOT
    fi
    # Google OAuth client for the Cloudflare Access login, and the comma-separated emails allowed through it
    set_missing secret GOOGLE_CLIENT_ID
    set_missing secret GOOGLE_CLIENT_SECRET
    set_missing secret ACCESS_ALLOWED_EMAILS
    # The example store works until an app reads secrets from it
    SECRET_STORE=providers/k3s/secret-store.yaml
    if ! has secret K3S_SECRET_STORE; then
        if [ ! -f "$SECRET_STORE" ]; then
            cp providers/k3s/secret-store.example.yaml "$SECRET_STORE"
            echo "Created $SECRET_STORE from the example; edit it when an app needs secrets" >&2
        fi
        gh secret set K3S_SECRET_STORE --env "$ENVIRONMENT" <"$SECRET_STORE"
    fi
    ;;
*)
    echo "ERROR: Unsupported provider $PROVIDER" >&2
    exit 1
    ;;
esac

read -r ORG_NAME ORG_ID REPO_NAME REPO_ID < <(
    gh api 'repos/{owner}/{repo}' --jq '"\(.owner.login) \(.owner.id) \(.name) \(.id)"'
)

case $PROVIDER in
aws)
    ACCOUNT=$(config account)
    if [ "$(aws sts get-caller-identity --query Account --output text)" != "$ACCOUNT" ]; then
        echo "ERROR: AWS credentials are not for account $ACCOUNT" >&2
        exit 1
    fi

    aws cloudformation deploy \
        --region "$(config region)" \
        --stack-name bootstrap \
        --template-file providers/aws/bootstrap.yaml \
        --parameter-overrides OrgName="$ORG_NAME" OrgId="$ORG_ID" RepoName="$REPO_NAME" RepoId="$REPO_ID" \
        --capabilities CAPABILITY_NAMED_IAM
    ;;
gcp)
    PROJECT=$(config project)
    SA=infra-manager@$PROJECT.iam.gserviceaccount.com

    gcloud services enable config.googleapis.com --project "$PROJECT"
    if ! gcloud iam service-accounts describe "$SA" --project "$PROJECT" >/dev/null 2>&1; then
        gcloud iam service-accounts create infra-manager --project "$PROJECT"
        until gcloud iam service-accounts describe "$SA" --project "$PROJECT" >/dev/null 2>&1; do sleep 5; done
    fi
    for role in roles/config.agent roles/owner; do
        gcloud projects add-iam-policy-binding "$PROJECT" --member "serviceAccount:$SA" --role "$role"
    done

    rm -rf providers/gcp/bootstrap/.terraform # Infrastructure Manager rejects a local .terraform directory
    # The deployment location only holds Infrastructure Manager metadata; resources use the input region
    gcloud infra-manager deployments apply \
        "projects/$PROJECT/locations/us-central1/deployments/bootstrap" \
        --project "$PROJECT" \
        --service-account "projects/$PROJECT/serviceAccounts/$SA" \
        --local-source providers/gcp/bootstrap \
        --input-values "project=$PROJECT,region=$(config region),org_name=$ORG_NAME,org_id=$ORG_ID,repo_name=$REPO_NAME,repo_id=$REPO_ID"
    ;;
k3s)
    # Adds the tags and grants the cluster needs to the tailnet policy file; the JSON round trip drops its comments
    [ -n "${TS_API_KEY:-}" ] || { read -rsp 'Tailscale API access token: ' TS_API_KEY && echo; }
    TS_POLICY_URL=https://api.tailscale.com/api/v2/tailnet/-/acl
    curl --silent --fail-with-body --user "$TS_API_KEY:" --header 'Accept: application/json' "$TS_POLICY_URL" |
        jq '
            def ensure($items): reduce $items[] as $item (. // []; if any(.[]; . == $item) then . else . + [$item] end);
            .tagOwners["tag:ci"] //= ["autogroup:admin"]
            | .tagOwners["tag:k3s"] //= ["autogroup:admin"]
            | .tagOwners["tag:k3s-server"] //= ["autogroup:admin"]
            | .grants |= ensure([
                {src: ["tag:ci", "autogroup:admin"], dst: ["tag:k3s"], ip: ["tcp:6443"]},
                {src: ["tag:k3s"], dst: ["tag:k3s"], ip: ["tcp:6443", "tcp:10250", "udp:8472", "tcp:2379-2380"]},
                {src: ["autogroup:admin", "tag:k3s-server"], dst: ["tag:k3s"], ip: ["tcp:22"]}
            ])
            # Only servers join and remove nodes, so workers and their pods cannot reach a server as root;
            # admins re-authenticate periodically, which tagged servers cannot do
            | .ssh |= ensure([
                {action: "check", src: ["autogroup:admin"], dst: ["tag:k3s"], users: ["root"]},
                {action: "accept", src: ["tag:k3s-server"], dst: ["tag:k3s"], users: ["root"]}
            ])
        ' |
        curl --silent --fail-with-body --user "$TS_API_KEY:" --header 'Content-Type: application/json' \
            --data-binary @- "$TS_POLICY_URL" >/dev/null

    # OAuth client the workflow joins the tailnet with; its tag must be in the policy file first
    if ! has secret TS_OAUTH_CLIENT_ID; then
        TS_CLIENT=$(curl --silent --fail-with-body --user "$TS_API_KEY:" --header 'Content-Type: application/json' \
            --data '{"keyType": "client", "description": "GitHub Actions", "scopes": ["auth_keys"], "tags": ["tag:ci"]}' \
            https://api.tailscale.com/api/v2/tailnet/-/keys) || { echo "ERROR: $TS_CLIENT" >&2; exit 1; }
        jq -r .id <<<"$TS_CLIENT" | gh secret set TS_OAUTH_CLIENT_ID --env "$ENVIRONMENT"
        jq -r .key <<<"$TS_CLIENT" | gh secret set TS_OAUTH_SECRET --env "$ENVIRONMENT"
    fi
    ;;
*)
    echo "ERROR: Unsupported provider $PROVIDER" >&2
    exit 1
    ;;
esac
