terraform {
  required_version = ">= 1.10, < 2.0"
  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 6.0" }
  }
  backend "s3" {
    bucket              = "pulse-944464821297-tfstate-eu-north-1"
    key                 = "pulse/environments/dev/terraform.tfstate"
    region              = "eu-north-1"
    encrypt             = true
    use_lockfile        = true
    allowed_account_ids = ["944464821297"]
  }
}
provider "aws" {
  region              = "eu-north-1"
  allowed_account_ids = ["944464821297"]
}
variable "environment" {
  type = string
  validation {
    condition     = var.environment == "dev"
    error_message = "This root is dev-only. Production has its own root and state."
  }
}
module "development" {
  source            = "../../modules/environment"
  environment       = var.environment
  region            = "eu-north-1"
  account_id        = "944464821297"
  instance_id       = "i-07451294bf374f84c"
  oidc_provider_arn = "arn:aws:iam::944464821297:oidc-provider/token.actions.githubusercontent.com"
}
output "development_environment" {
  value = {
    document   = module.development.deployment_document
    role       = module.development.deployment_role_arn
    secret_arn = module.development.session_secret_arn
  }
}
