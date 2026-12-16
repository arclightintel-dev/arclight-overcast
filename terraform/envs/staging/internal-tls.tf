################################################################################
# Internal TLS for Core (D-077, DR-10), phase P1
#
# Spec: docs/proposals/internal-tls-nlb.md (revision 3, merged a9979c6). An internal NLB
# terminates TLS with the public *.staging certificate in front of Core :8000. The last hop
# stays plain inside the private subnets (owner's option A).
#
# Core gets its own NLB. An NLB's zonal DNS health spans every attached target group and fails
# open on empty groups, so ShuttleForge gets a separate NLB in P2 and never shares this one.
#
# Fixed settings, all deliberate (see the spec's "NLB gates"):
#   - cross-zone ON for Core's target group (owner, 2026-11-10; overrides the NLB-level off).
#     Core runs one task, and every deploy can move it to the other AZ. With cross-zone off, P1
#     measured the empty AZ's node staying in DNS for 4-6 minutes and failing after connect.
#     With it on, either node forwards to the task. The residual cost is AWS's documented
#     5-tuple collision class (client IP preservation, few targets); watch
#     TCP_Target_Reset_Count. This NLB carries only Core's group, so the shared-NLB coupling
#     that gave SF its own NLB does not apply;
#   - client IP preserved and proxy protocol v2 OFF: Core keys its rate limiter on the transport
#     peer, and uvicorn cannot parse a PPv2 header;
#   - NO target_group_health block: an empty dns_failover {} makes the provider set the count
#     to "off", which would keep the AZ without a task in DNS.
################################################################################

locals {
  internal_tls_env   = { staging = "stg", prod = "prd" }[var.environment]
  core_internal_fqdn = "core-internal.${var.environment}.${var.domain_name}"
}

resource "aws_security_group" "core_nlb" {
  name_prefix = "arclight-${var.environment}-core-nlb-"
  description = "Internal NLB in front of Core (TLS 443 to Core 8000)"
  vpc_id      = module.vpc.vpc_id

  tags = { Name = "sg-core-nlb-${var.environment}" }

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_security_group_rule" "core_nlb_from_sf_443" {
  type                     = "ingress"
  from_port                = 443
  to_port                  = 443
  protocol                 = "tcp"
  security_group_id        = aws_security_group.core_nlb.id
  source_security_group_id = module.vpc.sg_shuttleforge_id
  description              = "ShuttleForge to Core internal NLB (JWKS)"
}

resource "aws_security_group_rule" "core_nlb_from_nf_443" {
  type                     = "ingress"
  from_port                = 443
  to_port                  = 443
  protocol                 = "tcp"
  security_group_id        = aws_security_group.core_nlb.id
  source_security_group_id = aws_security_group.nerfherder.id
  description              = "Nerfherder to Core internal NLB (token endpoint, JWKS)"
}

resource "aws_security_group_rule" "core_nlb_to_core_8000" {
  type                     = "egress"
  from_port                = 8000
  to_port                  = 8000
  protocol                 = "tcp"
  security_group_id        = aws_security_group.core_nlb.id
  source_security_group_id = module.vpc.sg_core_id
  description              = "Core internal NLB to Core (traffic and health checks)"
}

resource "aws_security_group_rule" "core_from_core_nlb_8000" {
  type                     = "ingress"
  from_port                = 8000
  to_port                  = 8000
  protocol                 = "tcp"
  security_group_id        = module.vpc.sg_core_id
  source_security_group_id = aws_security_group.core_nlb.id
  description              = "Core internal NLB to Core (client IP preserved)"
}

resource "aws_lb" "core_internal" {
  name                             = "arclight-${local.internal_tls_env}-int-core"
  internal                         = true
  load_balancer_type               = "network"
  ip_address_type                  = "ipv4"
  subnets                          = module.vpc.private_app_subnet_ids
  security_groups                  = [aws_security_group.core_nlb.id]
  enable_cross_zone_load_balancing = false
  dns_record_client_routing_policy = "any_availability_zone"

  tags = { Name = "arclight-${local.internal_tls_env}-int-core" }
}

resource "aws_lb_target_group" "core_internal_8000" {
  name                              = "${local.internal_tls_env}-int-core-8000"
  port                              = 8000
  protocol                          = "TCP"
  target_type                       = "ip"
  vpc_id                            = module.vpc.vpc_id
  preserve_client_ip                = "true"
  proxy_protocol_v2                 = false
  deregistration_delay              = 30
  load_balancing_cross_zone_enabled = "true"

  health_check {
    protocol            = "HTTP"
    port                = "traffic-port"
    path                = "/ready"
    matcher             = "200"
    interval            = 10
    healthy_threshold   = 2
    unhealthy_threshold = 2
  }

  tags = { Name = "${local.internal_tls_env}-int-core-8000" }
}

resource "aws_lb_listener" "core_internal_443" {
  load_balancer_arn = aws_lb.core_internal.arn
  port              = 443
  protocol          = "TLS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn   = data.aws_acm_certificate.staging.arn

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.core_internal_8000.arn
  }
}

# One private zone per name, so the name resolves to the NLB inside the VPC and never to
# Cloudflare, without shadowing the public *.staging names.
resource "aws_route53_zone" "core_internal" {
  name    = local.core_internal_fqdn
  comment = "Core's internal TLS name (D-077); resolves to the internal NLB inside the VPC"

  vpc {
    vpc_id = module.vpc.vpc_id
  }

  tags = { Name = local.core_internal_fqdn }
}

resource "aws_route53_record" "core_internal" {
  zone_id = aws_route53_zone.core_internal.zone_id
  name    = local.core_internal_fqdn
  type    = "A"

  alias {
    name                   = aws_lb.core_internal.dns_name
    zone_id                = aws_lb.core_internal.zone_id
    evaluate_target_health = false
  }
}

# Pages when Core has no healthy target behind the internal NLB. Missing data is breaching:
# AWS reports the metric only while targets are registered.
resource "aws_cloudwatch_metric_alarm" "core_internal_healthy" {
  alarm_name          = "arclight-${var.environment}-core-internal-healthy-hosts"
  alarm_description   = "Core has no healthy target behind its internal NLB (D-077)"
  namespace           = "AWS/NetworkELB"
  metric_name         = "HealthyHostCount"
  statistic           = "Maximum"
  comparison_operator = "LessThanThreshold"
  threshold           = 1
  period              = 60
  evaluation_periods  = 3
  datapoints_to_alarm = 3
  treat_missing_data  = "breaching"
  alarm_actions       = [module.observability.alarm_topic_arn]
  ok_actions          = [module.observability.alarm_topic_arn]

  dimensions = {
    LoadBalancer = aws_lb.core_internal.arn_suffix
    TargetGroup  = aws_lb_target_group.core_internal_8000.arn_suffix
  }
}

################################################################################
# Acceptance probe (spec: "Probe family arclight-probe-staging")
#
# Terraform owns only the execution role and the log group. The task definition is
# registered by hand for each run (scripts/internal-tls-probe/), pinned to Core's live
# image digest, and deregistered afterwards. It carries no secrets and has no task role.
################################################################################

resource "aws_cloudwatch_log_group" "probe" {
  name              = "/arclight/${var.environment}/probe"
  retention_in_days = 30

  tags = { Name = "/arclight/${var.environment}/probe" }
}

# Injection canary (spec nf-egress-lockdown.md, D5). A shell only: its fixed, non-sensitive value
# is set out of band, so it never enters state (INV-004). Only the probe role can read it, and
# the probe reports its presence and length, never the value.
resource "aws_secretsmanager_secret" "probe_canary" {
  name        = "arclight/${var.environment}/probe/canary"
  description = "Non-sensitive canary proving secret injection from a security group (egress spec D5)"

  tags = { Name = "arclight/${var.environment}/probe/canary" }
}

resource "aws_iam_role" "probe_exec" {
  name               = "arclight-ecs-exec-probe-${var.environment}"
  assume_role_policy = data.aws_iam_policy_document.ecs_assume.json

  tags = { Name = "arclight-ecs-exec-probe-${var.environment}" }
}

resource "aws_iam_role_policy" "probe_exec" {
  name = "probe-exec"
  role = aws_iam_role.probe_exec.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "ECRAuth"
        Effect   = "Allow"
        Action   = ["ecr:GetAuthorizationToken"]
        Resource = ["*"]
      },
      {
        Sid    = "ECRPullCore"
        Effect = "Allow"
        Action = [
          "ecr:BatchCheckLayerAvailability",
          "ecr:GetDownloadUrlForLayer",
          "ecr:BatchGetImage",
        ]
        Resource = [module.ecr.repository_arns["arclight/core"]]
      },
      {
        Sid      = "Logs"
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = ["${aws_cloudwatch_log_group.probe.arn}:*"]
      },
      {
        # Default aws/secretsmanager key, so no KMS statement is needed (spec D5).
        Sid      = "ReadCanary"
        Effect   = "Allow"
        Action   = ["secretsmanager:GetSecretValue"]
        Resource = [aws_secretsmanager_secret.probe_canary.arn]
      },
    ]
  })
}

################################################################################
# Internal TLS for ShuttleForge (D-077, DR-10), phase P2
#
# Spec: docs/proposals/internal-tls-nlb.md, P2 and amendment 3c. SF gets its own NLB, never
# Core's: TLS on 9000, 9050 and 9100 with the *.staging certificate, one TCP target group per
# port in front of SF's single task, client IP preserved. All three groups health-check /ready on
# 9000 (SF's manifest, "Internal TLS").
#
# Fixed settings, all deliberate:
#   - cross-zone ON for SF's three target groups (amendment 3c; owner, 2026-11-11). SF is a
#     singleton like Core (3a). The groups share SF's task on different ports, so no target
#     IP:port is shared between groups or NLBs;
#   - client IP preserved and proxy protocol v2 OFF;
#   - NO target_group_health block (see P1).
################################################################################

locals {
  sf_internal_fqdn  = "shuttleforge-internal.${var.environment}.${var.domain_name}"
  sf_internal_ports = toset(["9000", "9050", "9100"])
}

resource "aws_security_group" "sf_nlb" {
  name_prefix = "arclight-${var.environment}-sf-nlb-"
  description = "Internal NLB in front of ShuttleForge (TLS 9000, 9050, 9100)"
  vpc_id      = module.vpc.vpc_id

  tags = { Name = "sg-sf-nlb-${var.environment}" }

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_security_group_rule" "sf_nlb_from_nf" {
  for_each = local.sf_internal_ports

  type                     = "ingress"
  from_port                = tonumber(each.key)
  to_port                  = tonumber(each.key)
  protocol                 = "tcp"
  security_group_id        = aws_security_group.sf_nlb.id
  source_security_group_id = aws_security_group.nerfherder.id
  description              = "Nerfherder to ShuttleForge internal NLB ${each.key}"
}

resource "aws_security_group_rule" "sf_nlb_to_sf" {
  for_each = local.sf_internal_ports

  type                     = "egress"
  from_port                = tonumber(each.key)
  to_port                  = tonumber(each.key)
  protocol                 = "tcp"
  security_group_id        = aws_security_group.sf_nlb.id
  source_security_group_id = module.vpc.sg_shuttleforge_id
  description              = "ShuttleForge internal NLB to ShuttleForge ${each.key} (traffic and health checks)"
}

resource "aws_security_group_rule" "sf_from_sf_nlb" {
  for_each = local.sf_internal_ports

  type                     = "ingress"
  from_port                = tonumber(each.key)
  to_port                  = tonumber(each.key)
  protocol                 = "tcp"
  security_group_id        = module.vpc.sg_shuttleforge_id
  source_security_group_id = aws_security_group.sf_nlb.id
  description              = "ShuttleForge internal NLB to ShuttleForge ${each.key} (client IP preserved)"
}

resource "aws_security_group_rule" "nf_to_sf_nlb" {
  for_each = local.sf_internal_ports

  type                     = "egress"
  from_port                = tonumber(each.key)
  to_port                  = tonumber(each.key)
  protocol                 = "tcp"
  security_group_id        = aws_security_group.nerfherder.id
  source_security_group_id = aws_security_group.sf_nlb.id
  description              = "Nerfherder to ShuttleForge internal NLB ${each.key}"
}

# PrivateLink traffic from Backstage (O-023) is not filtered by this group ("off"), as for the
# Bandersnatch admin NLB: the consumer endpoint's group (Backstage root) admits the Backstage host
# on 9000 and 9050 only, and the endpoint service admits this account only. In-VPC traffic is
# still filtered: the group admits Nerfherder only.
resource "aws_lb" "sf_internal" {
  name                                                         = "arclight-${local.internal_tls_env}-int-sf"
  internal                                                     = true
  load_balancer_type                                           = "network"
  ip_address_type                                              = "ipv4"
  subnets                                                      = module.vpc.private_app_subnet_ids
  security_groups                                              = [aws_security_group.sf_nlb.id]
  enforce_security_group_inbound_rules_on_private_link_traffic = "off"
  enable_cross_zone_load_balancing                             = false
  dns_record_client_routing_policy                             = "any_availability_zone"

  tags = { Name = "arclight-${local.internal_tls_env}-int-sf" }
}

# Backstage bootstrap (O-023): the Backstage host reaches SF's lease API (9000) and proxy port
# (9050) through an interface endpoint in the prod VPC (Backstage root, shuttleforge-link.tf).
# This account only, accepted without a manual step. The service carries every listener on the
# NLB; the consumer's group is what limits Backstage to 9000 and 9050. Through PrivateLink SF sees
# the NLB's addresses, never the host's; admission is the caller's token (D-074) and the lease
# credential, not the address. Temporary: DR-28 moves Backstage's SF off staging.
resource "aws_vpc_endpoint_service" "sf" {
  acceptance_required        = false
  network_load_balancer_arns = [aws_lb.sf_internal.arn]
  allowed_principals         = ["arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"]
  supported_ip_address_types = ["ipv4"]

  tags = { Name = "arclight-${var.environment}-shuttleforge" }
}

resource "aws_lb_target_group" "sf_internal" {
  for_each = local.sf_internal_ports

  name                              = "${local.internal_tls_env}-int-sf-${each.key}"
  port                              = tonumber(each.key)
  protocol                          = "TCP"
  target_type                       = "ip"
  vpc_id                            = module.vpc.vpc_id
  preserve_client_ip                = "true"
  proxy_protocol_v2                 = false
  deregistration_delay              = 30
  load_balancing_cross_zone_enabled = "true"

  # All three groups check SF's /ready on 9000: one task, one readiness (SF's manifest).
  health_check {
    protocol            = "HTTP"
    port                = "9000"
    path                = "/ready"
    matcher             = "200"
    interval            = 10
    healthy_threshold   = 2
    unhealthy_threshold = 2
  }

  tags = { Name = "${local.internal_tls_env}-int-sf-${each.key}" }
}

resource "aws_lb_listener" "sf_internal" {
  for_each = local.sf_internal_ports

  load_balancer_arn = aws_lb.sf_internal.arn
  port              = tonumber(each.key)
  protocol          = "TLS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn   = data.aws_acm_certificate.staging.arn

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.sf_internal[each.key].arn
  }
}

resource "aws_route53_zone" "sf_internal" {
  name    = local.sf_internal_fqdn
  comment = "ShuttleForge's internal TLS name (D-077); resolves to the internal NLB inside the VPC"

  vpc {
    vpc_id = module.vpc.vpc_id
  }

  tags = { Name = local.sf_internal_fqdn }
}

resource "aws_route53_record" "sf_internal" {
  zone_id = aws_route53_zone.sf_internal.zone_id
  name    = local.sf_internal_fqdn
  type    = "A"

  alias {
    name                   = aws_lb.sf_internal.dns_name
    zone_id                = aws_lb.sf_internal.zone_id
    evaluate_target_health = false
  }
}

# One per SF group. Applied in a second targeted step, only after SF's task is healthy in all
# three groups (amendment 3c): created earlier, missing data is breaching and would page during
# the planned stop-before-start window.
resource "aws_cloudwatch_metric_alarm" "sf_internal_healthy" {
  for_each = local.sf_internal_ports

  alarm_name          = "arclight-${var.environment}-shuttleforge-internal-healthy-hosts-${each.key}"
  alarm_description   = "ShuttleForge has no healthy target behind its internal NLB on ${each.key} (D-077)"
  namespace           = "AWS/NetworkELB"
  metric_name         = "HealthyHostCount"
  statistic           = "Maximum"
  comparison_operator = "LessThanThreshold"
  threshold           = 1
  period              = 60
  evaluation_periods  = 3
  datapoints_to_alarm = 3
  treat_missing_data  = "breaching"
  actions_enabled     = var.shuttleforge_desired_count > 0
  alarm_actions       = [module.observability.alarm_topic_arn]
  ok_actions          = [module.observability.alarm_topic_arn]

  dimensions = {
    LoadBalancer = aws_lb.sf_internal.arn_suffix
    TargetGroup  = aws_lb_target_group.sf_internal[each.key].arn_suffix
  }
}
