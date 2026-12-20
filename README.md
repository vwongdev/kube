# Multicloud Kubernetes Provisioning
This repository contains IaC and scripts to provision a Kubernetes cluster across multiple cloud providers.

## Repository Layout
Directories are listed in deployment order.

1. [`providers/`](providers): Cluster provisioning for each infrastructure provider.
2. [`argocd/`](argocd): ArgoCD installer and Applications that deploy core components and discover apps.
3. [`core/`](core): Cluster components such as operators and controllers, synced by ArgoCD.
4. [`apps/`](apps): Workloads deployed by ArgoCD, one directory per app.

## Prerequisites
The tools each provider needs are installed automatically with:
- [Nix](https://nixos.org/download) with flakes enabled
- [direnv](https://direnv.net) hooked into your shell

Load the tools on entering the repository:
```sh
direnv allow
```

Alternatively, install the packages listed in [`flake.nix`](flake.nix) manually.

Bootstrap prompts for any missing values; export one under the same name to skip its prompt, such as `CLOUDFLARE_API_TOKEN`, `TS_API_KEY` or `GCP_ADMIN_EMAIL`.

ArgoCD reads the manifests with the `GH_TOKEN` organisation secret, a personal access token with read access to all repositories in the `vwongdev` organisation.

## Providers
### k3d (Local / Self-Hosted)
#### Prerequisites
- Running Docker daemon, such as Docker Desktop or Colima

#### Setup
1. Create the cluster:
   ```sh
   make -f providers/k3d/Makefile k3d-create CLUSTER_NAME=cluster-name
   ```
2. Initialise the development environment:
   ```sh
   make -f providers/k3d/Makefile skaffold-init
   ```
3. Start the development environment:
   ```sh
   make -f providers/k3d/Makefile skaffold-dev
   ```

### Amazon Web Services
#### Prerequisites
- Credentials for the target account

#### Setup
1. Add an entry to [`providers/config.yaml`](providers/config.yaml):
   ```yaml
   aws:
     prod:
       account: "123456789012"
       region: us-east-1
       domain: api.example.com
       cluster_name: kube-cluster
       repository_name: kube
   ```
2. Bootstrap the account. Only needed once; the workflow re-applies it afterwards:
   ```sh
   providers/scripts/bootstrap.sh aws.prod
   ```
3. Run the workflow. The first run halts until these name servers are added at the domain registrar:
   ```sh
   providers/scripts/name-servers.sh aws.prod
   ```

### Google Cloud
#### Prerequisites
- Project with billing linked

#### Setup
1. Add an entry to [`providers/config.yaml`](providers/config.yaml). Get the project number with `gcloud projects describe project-id --format='value(projectNumber)'`:
   ```yaml
   gcp:
     prod:
       project: project-id
       project_number: "123456789012"
       region: us-east1
       zone: us-east1-b
       domain: api.gcp.example.com
       cluster_name: kube-cluster
       repository_name: kube
   ```
2. Bootstrap the project, which first prompts for any missing GitHub environment secrets, including the admin email. Only needed once; the workflow re-applies it afterwards:
   ```sh
   providers/scripts/bootstrap.sh gcp.prod
   ```
3. Run the workflow. The first run halts until these name servers are added at the domain registrar:
   ```sh
   providers/scripts/name-servers.sh gcp.prod
   ```

### k3s (Self-Hosted)
k3s runs on a Linux machine on the tailnet and is published through a Cloudflare Tunnel, so no port is forwarded from the internet. Cloudflare Access requires a Google login by an allowed email for every subdomain before requests reach the tunnel. Apps verify the identity Access forwards against the issuer and audience in the `cloudflare-access` secret store key, which the workflow adds.

#### Prerequisites
- Linux machine on the tailnet with `sudo`
- Domain on Cloudflare, with R2 enabled on the account
- Zero Trust enabled on the account at [one.dash.cloudflare.com](https://one.dash.cloudflare.com), on the free plan or above, with a team name; Terraform cannot enable it
- Cloudflare user API token with Cloudflare Tunnel edit, Workers R2 Storage edit, Access: Apps and Policies edit, Access: Organizations, Identity Providers, and Groups edit, and DNS edit and zone read on the domain; [create one with these pre-filled](https://dash.cloudflare.com/profile/api-tokens?permissionGroupKeys=%5B%7B%22key%22%3A%22argotunnel%22%2C%22type%22%3A%22edit%22%7D%2C%7B%22key%22%3A%22workers_r2%22%2C%22type%22%3A%22edit%22%7D%2C%7B%22key%22%3A%22access%22%2C%22type%22%3A%22edit%22%7D%2C%7B%22key%22%3A%22access_acct%22%2C%22type%22%3A%22edit%22%7D%2C%7B%22key%22%3A%22dns%22%2C%22type%22%3A%22edit%22%7D%2C%7B%22key%22%3A%22zone%22%2C%22type%22%3A%22read%22%7D%5D&accountId=*&zoneId=all&name=kube%20k3s), then limit zone resources to the domain
- Google Cloud project to hold the OAuth client for the Access login. Bootstrap prints the client's URIs; in [Google Auth Platform](https://console.cloud.google.com/auth/overview), set up the consent screen with audience External and add each allowed email as a test user, since only test users can sign in while the app is in testing
- Tailscale API access token, used once by the bootstrap

#### Setup
1. Add an entry to [`providers/config.yaml`](providers/config.yaml). `api_server` is the machine's tailnet name:
   ```yaml
   k3s:
     prod:
       account_id: "cloudflare-account-id"
       domain: example.com
       state_bucket: tf-state-bucket
       k3s_version: v1.37.3+k3s1
       api_server: desktop.tailnet-name.ts.net
   ```
2. Bootstrap, which checks Zero Trust is enabled, prints the URIs for the Google OAuth client, prompts for the client and the comma-separated emails allowed through Access, creates `providers/k3s/secret-store.yaml` from [the example](providers/k3s/secret-store.example.yaml) when missing, sets any missing GitHub environment secrets, adds the tailnet tags and grants, and creates the Tailscale OAuth client the workflow uses. Only needed once; the workflow creates the Terraform state bucket on its first run:
   ```sh
   providers/scripts/bootstrap.sh k3s.prod
   ```
3. Tag the machine as a server, which lets it manage other nodes over Tailscale SSH; `k3s-create` blocks app containers from using that access, though anyone who can deploy to the cluster can still reach it:
   ```sh
   sudo tailscale up --ssh --advertise-tags=tag:k3s,tag:k3s-server
   ```
4. Install k3s and run the workflow:
   ```sh
   make -f providers/k3s/Makefile k3s-create
   ```

Uninstall k3s and remove the Cloudflare resources with `make -f providers/k3s/Makefile k3s-destroy`.

#### Adding Nodes
1. On the node, adding `tag:k3s-server` to the tags for a control plane node:
   ```sh
   sudo tailscale up --ssh --advertise-tags=tag:k3s
   ```
2. From the first machine, with `ROLE=server` to add a control plane node:
   ```sh
   make -f providers/k3s/Makefile k3s-join NODE=tailnet-name
   ```

Remove a node with `make -f providers/k3s/Makefile k3s-leave NODE=tailnet-name`.

## Updating Secrets
Bootstrap only sets GitHub environment secrets and variables that are missing. Change one afterwards with:
```sh
gh secret set CLOUDFLARE_API_TOKEN --env prod
```
Use `gh variable set` for variables such as `GCP_ADMIN_EMAIL`. After editing `providers/k3s/secret-store.yaml`, push it and apply it:
```sh
gh secret set K3S_SECRET_STORE --env prod <providers/k3s/secret-store.yaml && gh workflow run k3s.yaml
```
Change the organisation token with `gh secret set GH_TOKEN --org vwongdev`. To replace the k3s Tailscale OAuth client, delete `TS_OAUTH_CLIENT_ID` with `gh secret delete TS_OAUTH_CLIENT_ID --env prod`, re-run bootstrap, then revoke the old client in the Tailscale admin console.
