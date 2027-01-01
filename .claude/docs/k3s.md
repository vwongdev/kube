# k3s Management

k3s runs on a self-hosted Linux machine on the tailnet, published through a Cloudflare Tunnel. Other tailnet machines can join as nodes.

## Structure

```
providers/k3s/
├── Makefile                    # Cluster and node lifecycle
├── k3s.yaml                    # Committed k3s server configuration
├── k3s-block-pod-ssh.service   # Drops pod traffic to tailnet SSH on each node
├── main.tf                     # Cloudflare tunnel, its ingress, the wildcard DNS record and Access
├── variables.tf / outputs.tf   # Inputs (account ID, domain, Google client, allowed emails), the sensitive tunnel token and the Access issuer and audience tag
├── secret-store.example.yaml   # Template for the gitignored secret-store.yaml
└── scripts/
    ├── join-node.sh            # Joins a tailnet machine over Tailscale SSH
    ├── push-app-image.sh       # Pushes an image to GitHub Container Registry
    └── r2-env.sh               # Derives R2 credentials for the Terraform backend
```

## Request Path

`*.<domain>` → Cloudflare (TLS) → Cloudflare Access → tunnel → `cloudflared` → Envoy Service `envoy-shared` → app by hostname.

- One Access application covers `*.<domain>`: a Google login by an email in `ACCESS_ALLOWED_EMAILS`, so unauthenticated requests stop at Cloudflare. It covers one subdomain level only, matching the Universal SSL certificate
- Managed OAuth lets MCP and other non-browser clients register themselves and sign in; Access answers their unauthenticated requests with a 401 pointing at its own OAuth metadata
- Access forwards the user's identity in the `Cf-Access-Jwt-Assertion` header; apps verify it against the team domain's keys and the `ISSUER_URL` and `AUDIENCE` in the `cloudflare-access` secret store key, since Envoy does not
- Zero Trust and its team name are enabled once in the dashboard, which Terraform cannot do
- The `EnvoyProxy` in `core/providers/k3s/gateway.yaml` fixes the Envoy Service name the tunnel ingress in `main.tf` targets
- The Envoy Service is `ClusterIP`, so Envoy is reachable only through the tunnel and not on node addresses; Traefik is disabled
- The workflow writes the `tunnel-token` Secret in the `cloudflared` namespace from the Terraform output

## Cluster Configuration

- Embedded etcd (`cluster-init`), flannel on `tailscale0`; Traefik and the bundled Gateway API CRDs are disabled, as Envoy Gateway installs its own experimental-channel CRDs and k3s's admission policy would block them
- `k3s-create` adds `node-ip` (the machine's tailnet IP) and `tls-san` (`api_server` from `providers/config.yaml`)
- Server and agent join tokens are generated once into the gitignored `providers/k3s/tokens/`

## Terraform Backend

State lives in R2 through the S3 backend. `r2-env.sh` derives the keys from `CLOUDFLARE_API_TOKEN`: the token's ID is the access key ID and the SHA-256 of its value is the secret. This needs an account API token, since it reads the ID from the account's `/tokens/verify`. `terraform-init.sh` creates the bucket through the Cloudflare API when it does not exist, so the workflow's first run sets it up; this needs R2 enabled on the account.

## Bootstrap

`providers/scripts/bootstrap.sh k3s.prod` runs once:
- Signs in to Cloudflare through the browser with `cf` when `CLOUDFLARE_API_TOKEN`, `GOOGLE_CLIENT_ID` or a backup secret is missing, creates the account API token for the workflow if its secret is missing, and signs out on exit; the login can only create tokens within the scopes it requests, so a new permission group also needs its scope in `cloudflare_login`. To replace the token, delete its secret, re-run bootstrap and revoke the old one
- Creates the R2 bucket `backup_bucket`, an API token limited to its objects, and the restic password, which it prints once to save outside GitHub. They stay out of Terraform so `k3s-destroy` keeps the backups. When the bucket exists but `RESTIC_PASSWORD` is not set as a secret or environment variable, bootstrap exits, since a new password cannot open the existing backups
- Before prompting for the Google OAuth client, reads the Zero Trust team domain, exits with a pointer to the dashboard when Zero Trust is not enabled, and prints the client's JavaScript origin and redirect URI; allowed emails must also be test users of the Google app while it is in testing
- Prompts for any missing GitHub environment secrets, and for the Tailscale API access token, or reads each from the environment variable of the same name (`TS_API_KEY` for the token); if `K3S_SECRET_STORE` is missing and `secret-store.yaml` does not exist, copies the example there and uploads it, since no app reads from the store yet
- Adds `tag:ci`, `tag:k3s` and `tag:k3s-server` to the tailnet policy file, with grants for CI and admins to reach the API (TCP 6443), for nodes to reach each other (TCP 6443, 10250, 2379–2380; UDP 8472), and Tailscale SSH (TCP 22) as root to `tag:k3s` from admins, who re-authenticate through `check`, and `tag:k3s-server` only, so a worker or its pods cannot reach a server as root; the JSON round trip drops the policy file's comments
- Creates an OAuth client with the `auth_keys` scope for `tag:ci` and sets it as the `TS_OAUTH_CLIENT_ID` and `TS_OAUTH_SECRET` secrets, unless `TS_OAUTH_CLIENT_ID` exists; to replace the client, delete that secret, re-run bootstrap and revoke the old client
- Server nodes carry both `tag:k3s` and `tag:k3s-server`; `k3s-join` and `k3s-leave` run from a server
- Pod traffic to the tailnet leaves with its node's address, so `k3s-create` and `k3s-join` install `k3s-block-pod-ssh.service`, which drops pod traffic to TCP 22 on tailnet addresses; otherwise a pod on a server could SSH as root to every node. This stops a compromised app container, not anyone who can deploy to the cluster: `hostNetwork` pods and Services with tailnet endpoints get past it

## Makefile Targets

- `k3s-create` - Installs k3s on the local machine, pushes the kubeconfig to the `K3S_KUBECONFIG` secret, then runs the workflow
- `k3s-destroy` - Uninstalls k3s, then runs the workflow with `destroy=true`
- `k3s-join NODE=<tailnet name> [ROLE=server]` - Installs k3s on a `tag:k3s` machine over Tailscale SSH and waits for it to be Ready
- `k3s-leave NODE=<tailnet name>` - Drains the node, uninstalls k3s on it, then deletes it

`providers/scripts/kubeconfig.sh k3s.prod` adds the cluster to the local kubeconfig as context `k3s-prod` from any admin machine on the tailnet: it reads the server's admin kubeconfig over Tailscale SSH, so admins re-authenticate through `check`, and points it at `api_server`

## Workflow

`.github/workflows/k3s.yaml` runs on pushes to `main` and on demand:
1. Applies Terraform (or destroys it with `destroy=true`, skipping the rest)
2. Joins the tailnet as `tag:ci` with the Tailscale OAuth client and reaches the API at `api_server`
3. Writes the tunnel token Secret, installs ArgoCD and applies `argocd/overlays/k3s-prod`
4. Applies the secret store from `K3S_SECRET_STORE` once External Secrets Operator's CRDs exist, adding a `cloudflare-access` key with `ISSUER_URL` and `AUDIENCE` from the Terraform outputs, and a `backup` key with `ENDPOINT`, `BUCKET`, `ACCESS_KEY_ID`, `SECRET_ACCESS_KEY` and `RESTIC_PASSWORD`; these replace any keys of those names in the stored file

k3s version or configuration changes need `k3s-create` again; secret store changes need `gh secret set K3S_SECRET_STORE --env prod <providers/k3s/secret-store.yaml`, then a workflow run.

## Backups

K8up backs up to the R2 bucket `backup_bucket` with restic, reading its repository settings and credentials from the `backup` secret store key:
- An app opts in with a `Schedule` (`k8up.io/v1`) in its namespace, without a `backend`; it covers every volume claim in the namespace, which `local-path` keeps only on the node's disk
- Databases are dumped through the `k8up.io/backupcommand` Pod annotation, as a copy of a running database's files may not restore
- The repository is shared, with snapshots told apart by namespace as their host
- Restore with a K8up `Restore`, or with `restic` from any machine using the bucket's keys and the restic password

## Images

k3s has no registry credentials, so apps pull public images from GitHub Container Registry:
- `.github/workflows/publish-image.yaml` also pushes `ghcr.io/vwongdev/<repository>/<image>:<commit>`; callers grant `packages: write`
- A new package starts private and must be made public once in its package settings
- The k3s workflow pushes `sample-app` as `ghcr.io/vwongdev/kube/sample-app:latest` with `scripts/push-app-image.sh`, which also works locally once `gh` has the `write:packages` scope

## Secrets

GitHub environment secrets, set by bootstrap when missing unless noted; change one with `gh secret set`:
- `CLOUDFLARE_API_TOKEN` - Account API token for the Terraform provider and R2 backend, created by bootstrap
- `GOOGLE_CLIENT_ID`, `GOOGLE_CLIENT_SECRET` - Google OAuth client for the Access login
- `ACCESS_ALLOWED_EMAILS` - Comma-separated emails allowed through Access, kept out of the public repository
- `TS_OAUTH_CLIENT_ID`, `TS_OAUTH_SECRET` - Tailscale OAuth client for `tag:ci`, created by bootstrap
- `R2_BACKUP_ACCESS_KEY_ID`, `R2_BACKUP_SECRET_ACCESS_KEY` - Keys for the backup bucket, created by bootstrap
- `RESTIC_PASSWORD` - Encrypts the backups, created by bootstrap; never change it, since existing backups only open with it
- `K3S_SECRET_STORE` - Contents of the gitignored `providers/k3s/secret-store.yaml`
- `K3S_KUBECONFIG` - Cluster admin kubeconfig, pushed by `k3s-create`

`GH_TOKEN` is an organisation secret shared with AWS and GCP; bootstrap does not set it.
