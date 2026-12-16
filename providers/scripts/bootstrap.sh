#!/bin/bash
# Bootstraps an account or project for Terraform management. Workflows re-apply it after the first manual run.
set -euo pipefail
source "$(dirname "$0")/config.sh"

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
    export CLOUDFLARE_ACCOUNT_ID
    CLOUDFLARE_ACCOUNT_ID=$(config account_id)
    BUCKET=$(config state_bucket)

    wrangler login
    if ! wrangler r2 bucket info "$BUCKET" >/dev/null 2>&1; then
        wrangler r2 bucket create "$BUCKET"
    fi

    # Adds the tags and grants the cluster needs to the tailnet policy file; the JSON round trip drops its comments
    read -rsp 'Tailscale API access token: ' TS_API_KEY && echo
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
    ;;
*)
    echo "ERROR: Unsupported provider $PROVIDER" >&2
    exit 1
    ;;
esac
