terraform {
  required_providers {
    cloudflare = {
      source  = "cloudflare/cloudflare"
      version = "5.30.0"
    }
  }
  # State lives in R2 through its S3-compatible API; providers/k3s/scripts/r2-env.sh supplies the endpoint and keys
  backend "s3" {
    region                      = "auto"
    skip_credentials_validation = true
    skip_region_validation      = true
    skip_requesting_account_id  = true
    skip_metadata_api_check     = true
    skip_s3_checksum            = true
    use_path_style              = true
    use_lockfile                = true
  }
}

provider "cloudflare" {}

data "cloudflare_zone" "domain" {
  filter = {
    name = var.domain
  }
}

resource "cloudflare_zero_trust_tunnel_cloudflared" "k3s" {
  account_id = var.account_id
  name       = "k3s"
  config_src = "cloudflare"
}

# Every subdomain goes to the shared gateway's Envoy Service, named in core/providers/k3s/gateway.yaml;
# Envoy answers unknown hostnames with a 404
resource "cloudflare_zero_trust_tunnel_cloudflared_config" "k3s" {
  account_id = var.account_id
  tunnel_id  = cloudflare_zero_trust_tunnel_cloudflared.k3s.id
  config = {
    ingress = [
      {
        hostname = "*.${var.domain}"
        service  = "http://envoy-shared.envoy-gateway-system"
      },
      {
        service = "http_status:404"
      },
    ]
  }
}

resource "cloudflare_dns_record" "wildcard" {
  zone_id = data.cloudflare_zone.domain.zone_id
  name    = "*.${var.domain}"
  type    = "CNAME"
  content = "${cloudflare_zero_trust_tunnel_cloudflared.k3s.id}.cfargotunnel.com"
  proxied = true
  ttl     = 1
}

data "cloudflare_zero_trust_tunnel_cloudflared_token" "k3s" {
  account_id = var.account_id
  tunnel_id  = cloudflare_zero_trust_tunnel_cloudflared.k3s.id
}

# The team domain and Zero Trust plan are set up once in the dashboard; Terraform cannot enable Zero Trust
data "cloudflare_zero_trust_organization" "team" {
  account_id = var.account_id
}

resource "cloudflare_zero_trust_access_identity_provider" "google" {
  account_id = var.account_id
  name       = "Google"
  type       = "google"
  config = {
    client_id     = var.google_client_id
    client_secret = var.google_client_secret
  }
}

# Every subdomain requires a Google login by an allowed email before requests reach the tunnel. Access forwards the
# user's identity to apps in the Cf-Access-Jwt-Assertion header, signed for this application's audience tag.
resource "cloudflare_zero_trust_access_application" "subdomains" {
  account_id                = var.account_id
  name                      = "Subdomains"
  type                      = "self_hosted"
  domain                    = "*.${var.domain}"
  allowed_idps              = [cloudflare_zero_trust_access_identity_provider.google.id]
  auto_redirect_to_identity = true
  session_duration          = "720h"
  policies = [{
    name     = "Allowed emails"
    decision = "allow"
    include  = [for email in split(",", var.allowed_emails) : { email = { email = trimspace(email) } }]
  }]
  # Managed OAuth lets clients without a browser session, such as MCP clients, register themselves and sign in
  oauth_configuration = {
    enabled = true
    dynamic_client_registration = {
      enabled                = true
      allow_any_on_localhost = true
      allow_any_on_loopback  = true
      allowed_uris           = ["https://claude.ai/api/mcp/auth_callback"]
    }
  }
}
