# ShuttleForge bootstrap (O-023; docs/proposals/backstage-sf-bootstrap.md). Backstage's
# collectors lease proxies from the ShuttleForge that runs in staging. The path stays inside AWS:
# this interface endpoint, PrivateLink, ShuttleForge's internal NLB (TLS 9000 and 9050, the
# *.staging certificate), the task. The host's egress gains two rules, 9000 and 9050 to this
# endpoint's group; 9100 stays closed. Same shape as the Bandersnatch admin link (O-021).
#
# Caller: the app. The app, the Engine and Litestream all run with network_mode host, so the host's
# group admits all three; the others would still need a token or a lease credential. The Portal
# bridge reaches only the source proxies (host/backstage-firewall.sh), not this endpoint.
#
# The name is the one SF's certificate and leases carry (shuttleforge-internal.staging.<domain>).
# It resolves only inside the prod VPC, through a private zone for that one name, to this
# endpoint. Created only once the staging root has published the service.
#
# Temporary: DR-28 moves Backstage's ShuttleForge off staging.

locals {
  sf_link       = var.shuttleforge_service_name != ""
  sf_link_fqdn  = "shuttleforge-internal.staging.${var.domain_name}"
  sf_link_ports = toset(["9000", "9050"])
}

resource "aws_security_group" "sf_endpoint" {
  count = local.sf_link ? 1 : 0

  name        = "${local.name}-sf-endpoint"
  description = "ShuttleForge endpoint (lease API 9000, proxy 9050): the Backstage host only"
  vpc_id      = data.aws_vpc.prod.id

  tags = { Name = "${local.name}-sf-endpoint" }
}

resource "aws_vpc_security_group_ingress_rule" "sf_endpoint_from_host" {
  for_each = local.sf_link ? local.sf_link_ports : toset([])

  security_group_id            = aws_security_group.sf_endpoint[0].id
  referenced_security_group_id = aws_security_group.host.id
  ip_protocol                  = "tcp"
  from_port                    = tonumber(each.value)
  to_port                      = tonumber(each.value)
  description                  = "Backstage host to ShuttleForge ${each.value}"
}

resource "aws_vpc_security_group_egress_rule" "host_to_sf" {
  for_each = local.sf_link ? local.sf_link_ports : toset([])

  security_group_id            = aws_security_group.host.id
  referenced_security_group_id = aws_security_group.sf_endpoint[0].id
  ip_protocol                  = "tcp"
  from_port                    = tonumber(each.value)
  to_port                      = tonumber(each.value)
  description                  = "ShuttleForge ${each.value} (PrivateLink endpoint)"
}

resource "aws_vpc_endpoint" "sf" {
  count = local.sf_link ? 1 : 0

  vpc_id              = data.aws_vpc.prod.id
  service_name        = var.shuttleforge_service_name
  vpc_endpoint_type   = "Interface"
  subnet_ids          = [data.aws_subnet.host.id]
  security_group_ids  = [aws_security_group.sf_endpoint[0].id]
  private_dns_enabled = false
  ip_address_type     = "ipv4"

  tags = { Name = "${local.name}-shuttleforge" }
}

resource "aws_route53_zone" "sf_link" {
  count = local.sf_link ? 1 : 0

  name    = local.sf_link_fqdn
  comment = "ShuttleForge (O-023 bootstrap); resolves to the PrivateLink endpoint inside the prod VPC only"

  vpc {
    vpc_id = data.aws_vpc.prod.id
  }

  tags = { Name = local.sf_link_fqdn }
}

resource "aws_route53_record" "sf_link" {
  count = local.sf_link ? 1 : 0

  zone_id = aws_route53_zone.sf_link[0].zone_id
  name    = local.sf_link_fqdn
  type    = "A"

  alias {
    name                   = aws_vpc_endpoint.sf[0].dns_entry[0].dns_name
    zone_id                = aws_vpc_endpoint.sf[0].dns_entry[0].hosted_zone_id
    evaluate_target_health = false
  }
}
