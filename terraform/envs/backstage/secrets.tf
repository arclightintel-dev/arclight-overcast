# Secret shells only (INV-004): values are written by the owner with put-secret-value from a
# process variable (no trailing newline), never through Terraform. The host renders them at
# start and deploy (host/backstage-render-secrets.sh).
locals {
  secrets = {
    "cookie-key"                = "Backstage PODBAY_COOKIE_KEY: the existing 32-byte base64 key, copied from the PC (never regenerated; it decrypts proxy passwords and site cookies)"
    "oidc-client-secret"        = "Backstage PODBAY_OIDC_CLIENT_SECRET for the arclight-backstage Entra registration"
    "anthropic-api-key"         = "Backstage Engine PODBAY_ANTHROPIC_API_KEY (Engine only)"
    "categorization-capability" = "Backstage categorization capability token shared by the app and the Engine (32 or more characters)"
  }
}

resource "aws_secretsmanager_secret" "this" {
  for_each = local.secrets

  name        = "arclight/backstage/${var.environment}/${each.key}"
  description = each.value
}

# Backstage's keys-vault key (O-023 prerequisite): base64 of 32 random bytes. Cryptkeeper's signing
# key and every sealed control-store secret depend on it; losing it makes them unreadable, so the
# shell cannot be destroyed by Terraform and keeps the longest recovery window. Written once by
# scripts/backstage-vault-key.py (refuses if a value exists), never through Terraform, never
# rotated by overwrite. The owner keeps one offline copy.
resource "aws_secretsmanager_secret" "keys_vault_key" {
  name                    = "arclight/backstage/${var.environment}/keys-vault-key"
  description             = "Backstage keys-vault key (PODBAY_KEYS_KEY_FILE): base64 of 32 random bytes; never overwrite"
  recovery_window_in_days = 30

  lifecycle {
    prevent_destroy = true
  }
}
