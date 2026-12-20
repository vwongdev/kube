output "tunnel_token" {
  value       = data.cloudflare_zero_trust_tunnel_cloudflared_token.k3s.token
  description = "Token cloudflared runs the tunnel with"
  sensitive   = true
}

output "access_issuer" {
  value       = "https://${data.cloudflare_zero_trust_organization.team.auth_domain}"
  description = "Issuer of the Cloudflare Access assertion"
}

output "access_audience" {
  value       = cloudflare_zero_trust_access_application.subdomains.aud
  description = "Audience tag apps verify the Cloudflare Access assertion against"
}
