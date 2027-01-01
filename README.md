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

Bootstrap prompts for any missing values; export one under the same name to skip its prompt, such as `TS_API_KEY` or `GCP_ADMIN_EMAIL`.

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
k3s runs on a Linux machine on the tailnet and is published through a Cloudflare Tunnel, so no port is forwarded from the internet. Cloudflare Access requires a Google login by an allowed email for every subdomain before requests reach the tunnel.

#### Prerequisites
- Linux machine on the tailnet with `sudo`
- Domain on Cloudflare, with R2 enabled on the account
- Zero Trust enabled on the account with a team name
- Google Cloud project with a consent screen of audience External, for the Access login's OAuth client; bootstrap prints what to create
- Tailscale API access token, used once by the bootstrap

#### Setup
1. Add an entry to [`providers/config.yaml`](providers/config.yaml). `api_server` is the machine's tailnet name:
   ```yaml
   k3s:
     prod:
       account_id: "cloudflare-account-id"
       domain: example.com
       state_bucket: tf-state-bucket
       backup_bucket: kube-backup
       k3s_version: v1.37.3+k3s1
       api_server: desktop.tailnet-name.ts.net
   ```
2. Bootstrap, approving the Cloudflare login in the browser and saving the backup password it prints in a password manager. Switch on the permission to create account API tokens, which is off by default. Only needed once; the workflow creates the Terraform state bucket on its first run:
   ```sh
   providers/scripts/bootstrap.sh k3s.prod
   ```
3. Tag the machine as a server:
   ```sh
   sudo tailscale up --ssh --advertise-tags=tag:k3s,tag:k3s-server
   ```
4. Install k3s and run the workflow:
   ```sh
   make -f providers/k3s/Makefile k3s-create
   ```

Uninstall k3s and remove the Cloudflare resources with `make -f providers/k3s/Makefile k3s-destroy`. The backup bucket is kept; to reuse its backups without the original GitHub secrets, export the saved password as `RESTIC_PASSWORD` before bootstrapping again.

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
gh secret set ACCESS_ALLOWED_EMAILS --env prod
```
Use `gh variable set` for variables such as `GCP_ADMIN_EMAIL`. After editing `providers/k3s/secret-store.yaml`, push it and apply it:
```sh
gh secret set K3S_SECRET_STORE --env prod <providers/k3s/secret-store.yaml && gh workflow run k3s.yaml
```
Replace the Cloudflare token by deleting its secret, re-running bootstrap, then revoking the old token in the dashboard:
```sh
gh secret delete CLOUDFLARE_API_TOKEN --env prod && providers/scripts/bootstrap.sh k3s.prod
```
Change the organisation token with `gh secret set GH_TOKEN --org vwongdev`.
