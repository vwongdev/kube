# Google Cloud Terraform Management

This project uses Terraform to manage Google Cloud infrastructure with a modular architecture mirroring the AWS provider.

## Structure

```
providers/gcp/
├── main.tf              # Root module orchestrating all resources
├── variables.tf         # Input variables (project, region, zone, domain, admin email)
├── outputs.tf           # Output values
├── bootstrap/           # Terraform for initial setup, deployed via Infrastructure Manager
└── modules/
    ├── vpc/              # VPC network, subnet with pod/service ranges, Cloud NAT
    ├── gke/              # Zonal GKE Standard cluster, Spot node pool, IAM access
    ├── artifact_registry/# Container registry with cleanup policies
    └── dns/              # Cloud DNS zone and Certificate Manager certificate map
```

## Bootstrap

Before using Terraform, deploy `bootstrap/` via Infrastructure Manager (Google's managed Terraform service, the CloudFormation equivalent) to create:
- Enabled project APIs
- GCS bucket for Terraform state (versioned; GCS provides native locking)
- Workload Identity pool and GitHub OIDC provider
- `primary-pipeline` service account impersonated by GitHub workflows
- Separate `github-registry` workload identity pool, restricted to the organisation's repositories, and the `registry-push` service account it impersonates to push images to Artifact Registry; a separate pool keeps those tokens from matching `primary-pipeline` bindings; repositories push through the reusable `.github/workflows/publish-image.yaml`

**Note:** The `infra-manager` service account and the first deployment must be created manually outside CI/CD with `providers/scripts/bootstrap.sh gcp.<environment>`. The workflow re-applies the deployment on each run.

## Differences from AWS

- No storage driver or Load Balancer Controller: GKE ships the Persistent Disk CSI driver and the Gateway controller (enabled with `gateway_api_config`)
- Workload Identity Federation for GKE replaces Pod Identity: IAM bindings target the Kubernetes service account principal directly (e.g. External Secrets Operator's read access to Secret Manager)
- Dataplane V2 enforces NetworkPolicy; on EKS the managed VPC CNI addon does
- Apps push images into the existing Artifact Registry repository, so nothing is created on first push as on ECR
- The shared Gateway references the Terraform-managed certificate map via the `networking.gke.io/certmap: shared-gateway` annotation; its certificate covers the domain and its subdomains

## Scripts

Shared scripts in `providers/scripts/` take a `<provider>.<environment>` argument (e.g. `gcp.prod`) and read its entry from `providers/config.yaml`:
- `bootstrap.sh` - Runs the first-time bootstrap outside CI/CD, first setting the GitHub environment secrets through `set-github-env.sh`
- `kubeconfig.sh` - Adds the cluster to the local kubeconfig using the current credentials
- `name-servers.sh` - Prints the DNS zone name servers to delegate at the registrar
- `set-github-env.sh` - Prompts for the GitHub environment secrets and variables kept out of the repository; run it alone to change them after bootstrap
- `terraform-init.sh` - Initialises Terraform against the environment's remote state (used by the workflow)
- `terraform.sh` - Runs a Terraform command such as `plan` or `apply` with the environment's variables (used by the workflow)

Provider scripts in `providers/gcp/scripts/`:
- `push-app-image.sh` - Pushes container images to Artifact Registry

## Configuration

`terraform.sh` reads per-environment values (account/project, region, domain, cluster and repository names) from `providers/config.yaml` under `gcp.<environment>` and passes them to Terraform as `-var` flags. The admin email stays a GitHub environment variable (`GCP_ADMIN_EMAIL`) to keep it out of the public repository; export it before running `terraform.sh` locally.

## Usage

```bash
providers/scripts/terraform-init.sh gcp.prod

GCP_ADMIN_EMAIL=admin@example.com providers/scripts/terraform.sh gcp.prod plan
```
