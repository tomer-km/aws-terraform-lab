variable "project" {
  type        = string
  description = "Prefix for every resource name. The GitHub workflows assume \"freelab\"; if you change it, change PROJECT in the workflows too."
  default     = "freelab"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{2,15}$", var.project))
    error_message = "project must be 3 to 16 lowercase letters, digits or hyphens, starting with a letter."
  }
}

variable "region" {
  type        = string
  description = "AWS Region for every resource, for example eu-central-1."
  default     = "eu-central-1"
}

variable "github_repository" {
  type        = string
  description = "The only GitHub repository allowed to assume the CI roles, as owner/name (for example tomer/freelab)."

  validation {
    condition     = can(regex("^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$", var.github_repository))
    error_message = "Use the form owner/name, for example tomer/freelab."
  }
}

variable "alert_email" {
  type        = string
  description = "Email address that receives budget alerts."

  validation {
    condition     = can(regex("^[^@[:space:]]+@[^@[:space:]]+\\.[^@[:space:]]+$", var.alert_email))
    error_message = "alert_email must be a valid email address."
  }
}

variable "monthly_budget_usd" {
  type        = number
  description = "Monthly cost budget in USD. You get emails at 50% and 100% of actual spend and at 100% of forecast spend."
  default     = 5

  validation {
    condition     = var.monthly_budget_usd > 0
    error_message = "monthly_budget_usd must be greater than zero."
  }
}

variable "create_github_oidc_provider" {
  type        = bool
  description = "Create the GitHub Actions OIDC provider. Set to false if this account already has one for token.actions.githubusercontent.com (only one per URL is allowed)."
  default     = true
}

variable "github_oidc_repo_subject" {
  type        = string
  default     = null
  description = "Repository part of GitHub's OIDC sub claim when it includes IDs, for example owner@123/name@456. Defaults to github_repository."
}
