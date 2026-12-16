output "tunnel_token" {
  value       = data.cloudflare_zero_trust_tunnel_cloudflared_token.k3s.token
  description = "Token cloudflared runs the tunnel with"
  sensitive   = true
}
