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
