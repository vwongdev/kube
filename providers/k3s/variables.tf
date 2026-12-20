variable "account_id" {
  type = string
}

variable "domain" {
  type = string
}

variable "google_client_id" {
  type = string
}

variable "google_client_secret" {
  type      = string
  sensitive = true
}

# Comma-separated, kept out of the public repository
variable "allowed_emails" {
  type      = string
  sensitive = true
}
