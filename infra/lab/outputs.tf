output "web_url" {
  description = "The app. The public IP changes after a stop and start; run terraform refresh or the lab-power workflow to see the new one."
  value       = "http://${aws_instance.web.public_ip}"
}

output "instance_type" {
  description = "Instance type in use (auto-selected unless you set instance_type)."
  value       = local.instance_type
}

output "architecture" {
  description = "CPU architecture of the instances; the agent downloads the matching build."
  value       = local.arch
}

output "free_tier_eligible_instance_types" {
  description = "Instance types EC2 reports as free tier eligible for this account."
  value       = sort(data.aws_ec2_instance_types.free_tier.instance_types)
}

output "availability_zones" {
  description = "AZs in use."
  value       = local.azs
}

output "web_instance_id" {
  value = aws_instance.web.id
}

output "api_instance_ids" {
  value = aws_instance.api[*].id
}

output "api_private_ips" {
  description = "Fixed private IPs of the API instances."
  value       = aws_instance.api[*].private_ip
}

output "all_instance_ids" {
  description = "Every lab instance, for start-instances and stop-instances."
  value       = values(local.monitored_instances)
}

output "web_shell_command" {
  description = "Open a shell on the web instance with Session Manager (needs the Session Manager plugin for the AWS CLI)."
  value       = "aws ssm start-session --region ${var.region} --target ${aws_instance.web.id}"
}

output "api_ssh_commands" {
  description = "SSH to each API instance through EC2 Instance Connect Endpoint. No keys, bastion or public IP needed."
  value = var.enable_instance_connect_endpoint ? [
    for instance in aws_instance.api :
    "aws ec2-instance-connect ssh --region ${var.region} --instance-id ${instance.id} --os-user ec2-user --connection-type eice"
  ] : []
}

output "notes_table" {
  value = aws_dynamodb_table.notes.name
}

output "web_logs_command" {
  description = "Follow the web tier's logs from your terminal."
  value       = "aws logs tail ${aws_cloudwatch_log_group.web.name} --region ${var.region} --follow"
}

output "banner_update_command" {
  description = "Change the banner live, with no deploy."
  value       = "aws ssm put-parameter --region ${var.region} --name ${aws_ssm_parameter.banner.name} --overwrite --value 'Hello from Parameter Store'"
}
