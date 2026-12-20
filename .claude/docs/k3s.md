# k3s Management

k3s runs on a self-hosted Linux machine on the tailnet, published through a Cloudflare Tunnel. Other tailnet machines can join as nodes.

## Structure

```
providers/k3s/
├── Makefile                    # Cluster and node lifecycle
├── k3s.yaml                    # Committed k3s server configuration
├── k3s-block-pod-ssh.service   # Drops pod traffic to tailnet SSH on each node
├── main.tf                     # Cloudflare tunnel, its ingress and the wildcard DNS record
├── variables.tf / outputs.tf   # Inputs (account ID, domain) and the sensitive tunnel token
├── secret-store.example.yaml   # Template for the gitignored secret-store.yaml
└── scripts/
    ├── join-node.sh            # Joins a tailnet machine over Tailscale SSH
    ├── push-app-image.sh       # Pushes an image to GitHub Container Registry
    └── r2-env.sh               # Derives R2 credentials for the Terraform backend
```

## Request Path

`*.<domain>` → Cloudflare (TLS) → tunnel → `cloudflared` → Envoy Service `envoy-shared` → app by hostname.

- The `EnvoyProxy` in `core/providers/k3s/gateway.yaml` fixes the Envoy Service name the tunnel ingress in `main.tf` targets
- The Envoy Service is `ClusterIP`, so Envoy is reachable only through the tunnel and not on node addresses; Traefik is disabled
- The workflow writes the `tunnel-token` Secret in the `cloudflared` namespace from the Terraform output

## Cluster Configuration

- Embedded etcd (`cluster-init`), flannel on `tailscale0`; Traefik and the bundled Gateway API CRDs are disabled, as Envoy Gateway installs its own experimental-channel CRDs and k3s's admission policy would block them
- `k3s-create` adds `node-ip` (the machine's tailnet IP) and `tls-san` (`api_server` from `providers/config.yaml`)
- Server and agent join tokens are generated once into the gitignored `providers/k3s/tokens/`

## Terraform Backend

State lives in R2 through the S3 backend. `r2-env.sh` derives the keys from `CLOUDFLARE_API_TOKEN`: the token's ID is the access key ID and the SHA-256 of its value is the secret. This needs a user API token, since it reads the ID from `/user/tokens/verify`. `terraform-init.sh` creates the bucket through the Cloudflare API when it does not exist, so the workflow's first run sets it up; this needs R2 enabled on the account.

## Bootstrap

`providers/scripts/bootstrap.sh k3s.prod` runs once:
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
4. Applies the secret store from `K3S_SECRET_STORE` once External Secrets Operator's CRDs exist

k3s version or configuration changes need `k3s-create` again; secret store changes need `gh secret set K3S_SECRET_STORE --env prod <providers/k3s/secret-store.yaml`, then a workflow run.

## Images

k3s has no registry credentials, so apps pull public images from GitHub Container Registry:
- `.github/workflows/publish-image.yaml` also pushes `ghcr.io/vwongdev/<repository>/<image>:<commit>`; callers grant `packages: write`
- A new package starts private and must be made public once in its package settings
- The k3s workflow pushes `sample-app` as `ghcr.io/vwongdev/kube/sample-app:latest` with `scripts/push-app-image.sh`, which also works locally once `gh` has the `write:packages` scope

## Secrets

GitHub environment secrets, set by bootstrap when missing unless noted; change one with `gh secret set`:
- `CLOUDFLARE_API_TOKEN` - Terraform provider and R2 backend
- `TS_OAUTH_CLIENT_ID`, `TS_OAUTH_SECRET` - Tailscale OAuth client for `tag:ci`, created by bootstrap
- `K3S_SECRET_STORE` - Contents of the gitignored `providers/k3s/secret-store.yaml`
- `K3S_KUBECONFIG` - Cluster admin kubeconfig, pushed by `k3s-create`

`GH_TOKEN` is an organisation secret shared with AWS and GCP; bootstrap does not set it.
