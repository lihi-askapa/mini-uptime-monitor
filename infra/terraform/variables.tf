variable "environment" {
  description = "This existing root owns production and shared account resources. Use environments/dev for dev."
  type        = string
  default     = "prod"
  validation {
    condition     = var.environment == "prod"
    error_message = "This root is prod-only. Use the separate environments/dev root and state for dev."
  }
}
