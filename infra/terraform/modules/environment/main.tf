terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

variable "environment" {
  type = string
  validation {
    condition     = contains(["dev", "prod"], var.environment)
    error_message = "Environment must be dev or prod."
  }
}
variable "instance_id" { type = string }
variable "region" { type = string }
variable "account_id" { type = string }
variable "oidc_provider_arn" { type = string }

locals {
  project_name = var.environment == "prod" ? "mini-uptime-monitor" : "pulse-dev"
  project_dir  = var.environment == "prod" ? "/home/ec2-user/mini-uptime-monitor" : "/home/ec2-user/pulse-dev"
  port         = var.environment == "prod" ? 8081 : 8082
  tags         = { Project = "mini-uptime-monitor", Environment = var.environment }
  files = {
    "compose.environment.yaml" = templatefile("${path.module}/compose.yaml.tftpl", {
      environment = var.environment, project_name = local.project_name, port = local.port
    })
    "Caddyfile" = file("${path.module}/../../../../Caddyfile")
  }
}

# Terraform manages secret metadata only. Values are generated outside Terraform,
# so they never enter plans, variables or state.
resource "aws_secretsmanager_secret" "session" {
  name                    = "pulse/${var.environment}/session-key"
  description             = "Flask session signing key for Pulse ${var.environment}; value managed outside Terraform."
  recovery_window_in_days = 7
  tags                    = local.tags
  lifecycle { prevent_destroy = true }
}

resource "aws_ssm_parameter" "configuration" {
  name = "/pulse/${var.environment}/configuration"
  type = "String"
  value = jsonencode({
    environment  = var.environment
    project_name = local.project_name
    project_dir  = local.project_dir
    port         = local.port
    secret_arn   = aws_secretsmanager_secret.session.arn
  })
  tags = local.tags
}

resource "aws_ssm_document" "deploy" {
  name            = "pulse-${var.environment}-deploy"
  document_type   = "Command"
  document_format = "JSON"
  content = jsonencode({
    schemaVersion = "2.2"
    description   = "Deploy a tested Pulse image to the fixed ${var.environment} environment."
    parameters = {
      ImageTag = {
        type              = "String"
        allowedPattern    = "^[0-9a-f]{40}$"
        interpolationType = "ENV_VAR"
      }
    }
    mainSteps = [{
      action       = "aws:runShellScript"
      name         = "deployEnvironment"
      precondition = { StringEquals = ["platformType", "Linux"] }
      inputs = {
        timeoutSeconds = "900"
        runCommand = [
          "/bin/bash <<'PULSE_ENVIRONMENT_SCRIPT'",
          "export PULSE_ENVIRONMENT=${var.environment}",
          "export PULSE_FILES_B64=${base64encode(jsonencode(local.files))}",
          file("${path.module}/deploy.sh"),
          "PULSE_ENVIRONMENT_SCRIPT",
        ]
      }
    }]
  })
  tags = local.tags
}

resource "aws_iam_role" "deployer" {
  name = "pulse-${var.environment}-github-deployer"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Federated = var.oidc_provider_arn }
      Action    = "sts:AssumeRoleWithWebIdentity"
      Condition = { StringEquals = {
        "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com"
        "token.actions.githubusercontent.com:sub" = "repo:lihi-askapa@223032576/mini-uptime-monitor@1470667743:environment:${var.environment}"
      } }
    }]
  })
  tags = local.tags
}
resource "aws_iam_role_policy" "deploy" {
  name = "deploy-fixed-${var.environment}-environment"
  role = aws_iam_role.deployer.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = "ssm:SendCommand"
        Resource = [
          "arn:aws:ec2:${var.region}:${var.account_id}:instance/${var.instance_id}",
          aws_ssm_document.deploy.arn,
        ]
      },
      { Effect = "Allow", Action = "ssm:GetCommandInvocation", Resource = "*" },
    ]
  })
}

output "session_secret_arn" { value = aws_secretsmanager_secret.session.arn }
output "deployment_role_arn" { value = aws_iam_role.deployer.arn }
output "deployment_document" { value = aws_ssm_document.deploy.name }
output "project_name" { value = local.project_name }
output "port" { value = local.port }
