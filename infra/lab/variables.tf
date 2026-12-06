variable "project" {
  type        = string
  description = "Prefix for every resource name. Must match the bootstrap stack and the workflows."
  default     = "freelab"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{2,15}$", var.project))
    error_message = "project must be 3 to 16 lowercase letters, digits or hyphens, starting with a letter."
  }
}

variable "region" {
  type        = string
  description = "AWS Region. Must match the bootstrap stack."
  default     = "eu-central-1"
}

variable "github_repository" {
  type        = string
  description = "owner/name of the GitHub repository, used for tagging. The workflows set it automatically."
  default     = "local"
}

variable "alert_email" {
  type        = string
  description = "Email address that receives CloudWatch alarm notifications (confirm the SNS subscription email)."

  validation {
    condition     = can(regex("^[^@[:space:]]+@[^@[:space:]]+\\.[^@[:space:]]+$", var.alert_email))
    error_message = "alert_email must be a valid email address."
  }
}

variable "allowed_http_cidrs" {
  type        = list(string)
  description = "Networks allowed to reach the web instance on port 80. Best practice: your own IP, for example [\"203.0.113.7/32\"]. The default allows everyone so the pipeline's smoke test can reach the site."
  default     = ["0.0.0.0/0"]

  validation {
    condition     = length(var.allowed_http_cidrs) > 0 && alltrue([for c in var.allowed_http_cidrs : can(cidrhost(c, 0))])
    error_message = "allowed_http_cidrs must be a non-empty list of IPv4 CIDR blocks."
  }
}

variable "vpc_cidr" {
  type        = string
  description = "VPC IP range, /16 to /18. Pick one that won't overlap networks you may connect later."
  default     = "10.42.0.0/16"

  validation {
    condition     = can(cidrhost(var.vpc_cidr, 0)) && contains([16, 17, 18], try(tonumber(split("/", var.vpc_cidr)[1]), 0))
    error_message = "vpc_cidr must be a valid IPv4 CIDR block between /16 and /18 (subnets are carved out of it as /24s for a /16)."
  }
}

variable "instance_type" {
  type        = string
  description = "EC2 instance type. Leave null to pick the cheapest free tier eligible type for this account automatically."
  default     = null
}

variable "allow_non_free_tier_instance" {
  type        = bool
  description = "Safety switch. While false, plan fails if the instance type isn't free tier eligible for this account."
  default     = false
}

variable "api_instance_count" {
  type        = number
  description = "Number of API instances (1 to 3). The web tier load-balances across them. Every instance uses free tier hours, so 1 is the frugal default."
  default     = 1

  validation {
    condition     = var.api_instance_count >= 1 && var.api_instance_count <= 3 && floor(var.api_instance_count) == var.api_instance_count
    error_message = "api_instance_count must be 1, 2 or 3."
  }
}

variable "root_volume_gb" {
  type        = number
  description = "Root EBS volume size per instance, in GiB (gp3)."
  default     = 8

  validation {
    condition     = var.root_volume_gb >= 8 && var.root_volume_gb <= 15
    error_message = "root_volume_gb must be between 8 and 15 to stay well inside the free tier."
  }
}

variable "enable_instance_connect_endpoint" {
  type        = bool
  description = "Create an EC2 Instance Connect Endpoint for SSH to the private API instance. It has no extra charge."
  default     = true
}

variable "nightly_stop_enabled" {
  type        = bool
  description = "Stop all lab instances every evening with EventBridge Scheduler, so forgotten instances don't burn free tier hours."
  default     = true
}

variable "nightly_stop_cron" {
  type        = string
  description = "When to stop the instances, as an EventBridge Scheduler cron expression."
  default     = "cron(0 20 * * ? *)"
}

variable "schedule_timezone" {
  type        = string
  description = "IANA time zone for the nightly stop, for example Asia/Jerusalem."
  default     = "UTC"
}

variable "deploy_poll_seconds" {
  type        = number
  description = "How often instances check S3 for a new release. 300 keeps two instances under the legacy free tier's 20,000 S3 GET requests per month."
  default     = 300

  validation {
    condition     = var.deploy_poll_seconds >= 60
    error_message = "deploy_poll_seconds must be at least 60."
  }
}

variable "banner_message" {
  type        = string
  description = "Initial banner on the web page. Change it later in Parameter Store; no deploy needed."
  default     = "Running on the AWS free tier."
}

variable "log_retention_days" {
  type        = number
  description = "CloudWatch Logs retention for the web tier, in days."
  default     = 7

  validation {
    condition     = contains([1, 3, 5, 7, 14, 30], var.log_retention_days)
    error_message = "log_retention_days must be 1, 3, 5, 7, 14 or 30."
  }
}

variable "dynamodb_capacity_units" {
  type        = number
  description = "Provisioned read and write capacity units for the notes table. The always-free allowance is 25 of each per account."
  default     = 5

  validation {
    condition     = var.dynamodb_capacity_units >= 1 && var.dynamodb_capacity_units <= 25
    error_message = "dynamodb_capacity_units must be between 1 and 25."
  }
}
