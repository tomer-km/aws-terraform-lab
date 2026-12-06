# tflint catches what terraform validate doesn't: unused variables and
# locals, missing types and version constraints, deprecated syntax.
# The terraform ruleset is bundled with tflint, so no download is needed.
#
# Run locally from the infra directory:
#   tflint --init --config "$PWD/.tflint.hcl"
#   tflint --recursive --config "$PWD/.tflint.hcl"
#
# Optional: the AWS ruleset adds checks such as invalid instance types. Enable
# it by adding a plugin "aws" block with its source and version from
# https://github.com/terraform-linters/tflint-ruleset-aws

config {
  call_module_type = "local"
}

plugin "terraform" {
  enabled = true
  preset  = "recommended"
}

rule "terraform_naming_convention" {
  enabled = true
}
