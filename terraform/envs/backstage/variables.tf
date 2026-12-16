# Every value here is non-secret and committed as a default, so the root plans and applies
# without a tfvars file. Override with -var or a gitignored terraform.tfvars only for a
# deliberate change (for example maintenance_egress on an instance replacement).

variable "environment" {
  description = "Environment of the prod VPC and ALB this root attaches to, and the Backstage name suffix"
  type        = string
  default     = "prod"
}

variable "aws_region" {
  description = "AWS region"
  type        = string
  default     = "us-east-1"
}

variable "domain_name" {
  description = "Platform domain (Cloudflare zone; the prod ALB carries its wildcard certificate)"
  type        = string
  default     = "arclight-complex.net"
}

variable "hostname" {
  description = "Backstage host label under domain_name"
  type        = string
  default     = "backstage"
}

variable "downloads_hostname" {
  description = "Desktop downloads host label under domain_name (CloudFront alias, DNS-only Cloudflare CNAME)"
  type        = string
  default     = "backstage-downloads"
}

variable "desktop_release_environment" {
  description = "GitHub environment of Backstage's desktop-release workflow; the upload role trusts exactly this environment in each Backstage repository"
  type        = string
  default     = "desktop-release"
}

variable "github_org" {
  description = "GitHub owner of the Overcast and Backstage repositories"
  type        = string
  default     = "arclightintel-dev"
}

# Backstage moves from podbay to arclight-backstage. Both are trusted until an image built in
# arclight-backstage is live and its rollback is recorded; then podbay is removed. The subject
# formats differ: podbay predates GitHub's immutable subjects (name only), while arclight-backstage
# (created 2026-11-11) carries the owner and repository ids. Read a repository's prefix with
# `gh api repos/<owner>/<repo>/actions/oidc/customization/sub` before adding it.
variable "backstage_oidc_subject_prefixes" {
  description = "OIDC subject prefixes of the Backstage repositories: each one's main branch may push images, and its desktop-release environment may upload installers"
  type        = list(string)
  default = [
    "repo:arclightintel-dev/podbay",
    "repo:arclightintel-dev@224845687/arclight-backstage@1453364135",
  ]

  validation {
    condition     = length(var.backstage_oidc_subject_prefixes) > 0 && alltrue([for p in var.backstage_oidc_subject_prefixes : can(regex("^repo:[^:]+$", p))])
    error_message = "Each prefix is repo:<owner>/<repo> (or the immutable owner@id/repo@id form) with no context suffix."
  }
}

variable "backstage_oidc_client_id" {
  description = "Entra application (client) ID of arclight-backstage (O-014; a public identifier)"
  type        = string
  default     = "3c25e40a-07ca-4a4a-8491-1506fee590b8"
}

variable "host_az" {
  description = "Availability zone of the host; must match the prod interface endpoints (OW-6, us-east-1a)"
  type        = string
  default     = "us-east-1a"
}

variable "instance_type" {
  description = "Host instance type (owner OW-2: t3.xlarge, Portal cap 3)"
  type        = string
  default     = "t3.xlarge"
}

variable "root_volume_size_gb" {
  description = "Root volume size (OS, Docker images)"
  type        = number
  default     = 30
}

variable "data_volume_size_gb" {
  description = "Data volume size at /srv/backstage (corpus 12.7 GB on 2026-10-21, growing up to about 1.1 GB a month)"
  type        = number
  default     = 100
}

variable "portal_subnet" {
  description = "Subnet of the backstage-portal Docker bridge (outside the VPC and Docker's default pools)"
  type        = string
  default     = "10.255.0.0/24"
}

variable "bridge_ifname" {
  description = "Linux interface name of the backstage-portal bridge, named by the firewall"
  type        = string
  default     = "br-bkstgportal"

  validation {
    condition     = length(var.bridge_ifname) <= 15
    error_message = "Linux interface names are at most 15 characters."
  }
}

variable "proxy_endpoints" {
  description = "Proxy endpoints (ip:port) the host and Portal containers may reach (OW-1: three fixed proxy-cheap endpoints). Adding one is a Terraform change the owner applies; the host reads the list at run time, so the instance is not replaced."
  type        = list(string)
  default     = ["103.115.16.128:41620", "103.115.16.145:42017", "103.115.16.29:49964"]

  validation {
    condition     = alltrue([for ep in var.proxy_endpoints : can(regex("^(\\d{1,3}\\.){3}\\d{1,3}:\\d{1,5}$", ep))])
    error_message = "Each proxy endpoint is ip:port."
  }
}

variable "entra_cidrs" {
  description = "Microsoft Entra sign-in addresses (Microsoft 365 endpoint set 56, login.microsoftonline.com; fetched 2026-10-21). The deploy fails if the host resolves the name outside this list."
  type        = list(string)
  default     = ["20.20.32.0/19", "20.190.128.0/18", "20.231.128.0/19", "40.126.0.0/18"]
}

variable "anthropic_cidrs" {
  description = "Anthropic API inbound range (published, fetched 2026-10-21). The deploy fails if the host resolves api.anthropic.com outside this list."
  type        = list(string)
  default     = ["160.79.104.0/23"]
}

variable "maintenance_egress" {
  description = "Open 80/443 to anywhere for package installation. Must be true on any apply that creates or replaces the instance (first boot installs Docker); false otherwise (OW-7)."
  type        = bool
  default     = false
}

variable "busy_grace_seconds" {
  description = "Seconds after boot during which the host always counts as busy (keeps a fresh start from stopping at once)"
  type        = number
  default     = 3600
}

variable "idle_stop_enabled" {
  description = "Whether the idle alarm stops the instance. Off since 2026-10-23: the owner chose always-on (O-012 note)"
  type        = bool
  default     = false
}

variable "idle_stop_minutes" {
  description = "Consecutive idle minutes before the host stops"
  type        = number
  default     = 30
}

variable "scheduled_start_enabled" {
  description = "Whether the morning schedule starts the instance"
  type        = bool
  default     = true
}

variable "start_schedule" {
  description = "EventBridge Scheduler expression for the morning start"
  type        = string
  default     = "cron(0 7 ? * MON-FRI *)"
}

variable "start_timezone" {
  description = "Time zone of start_schedule"
  type        = string
  default     = "America/New_York"
}

variable "listener_rule_priority" {
  description = "Priority of the backstage host rule on the prod HTTPS listener (prod's rules use 2-6, auto-assigned)"
  type        = number
  default     = 100
}

variable "log_retention_days" {
  description = "CloudWatch log retention for the four Backstage log groups"
  type        = number
  default     = 30
}

variable "backup_retention_days" {
  description = "Weekly EBS snapshot retention (O-012 item 5)"
  type        = number
  default     = 30
}

variable "bandersnatch_admin_service_name" {
  description = "PrivateLink service name of the Bandersnatch admin interface (staging output bandersnatch_admin_endpoint_service_name, applied 2026-11-21); empty creates nothing (O-021)"
  type        = string
  default     = "com.amazonaws.vpce.us-east-1.vpce-svc-05926d3f82ea6127f"

  validation {
    condition     = var.bandersnatch_admin_service_name == "" || can(regex("^com\\.amazonaws\\.vpce\\.[a-z0-9-]+\\.vpce-svc-[0-9a-f]+$", var.bandersnatch_admin_service_name))
    error_message = "bandersnatch_admin_service_name must be a PrivateLink service name (com.amazonaws.vpce.<region>.vpce-svc-...)."
  }
}

variable "shuttleforge_service_name" {
  description = "PrivateLink service name of ShuttleForge's internal NLB (staging output shuttleforge_endpoint_service_name); empty creates nothing (O-023). Committed as the default after the staging apply, as for Bandersnatch admin"
  type        = string
  default     = ""

  validation {
    condition     = var.shuttleforge_service_name == "" || can(regex("^com\\.amazonaws\\.vpce\\.[a-z0-9-]+\\.vpce-svc-[0-9a-f]+$", var.shuttleforge_service_name))
    error_message = "shuttleforge_service_name must be a PrivateLink service name (com.amazonaws.vpce.<region>.vpce-svc-...)."
  }
}
