module "production" {
  source            = "./modules/environment"
  environment       = var.environment
  region            = "eu-north-1"
  account_id        = "944464821297"
  instance_id       = "i-07451294bf374f84c"
  oidc_provider_arn = aws_iam_openid_connect_provider.github.arn
}

# One shared host role can read both environment keys. Separate containers and
# state do not constitute a security boundary against compromise of this host.
resource "aws_iam_role_policy" "ec2_session_secrets" {
  name = "read-pulse-session-secrets"
  role = aws_iam_role.ec2_ecr_reader.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = "secretsmanager:GetSecretValue"
      Resource = [
        module.production.session_secret_arn,
        "arn:aws:secretsmanager:eu-north-1:944464821297:secret:pulse/dev/session-key-??????",
      ]
    }]
  })
}
output "production_environment" {
  value = {
    document   = module.production.deployment_document
    role       = module.production.deployment_role_arn
    secret_arn = module.production.session_secret_arn
  }
}
