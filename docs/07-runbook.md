# Runbook

Commands assume you're in `infra/lab` with the backend initialized (`terraform init -backend-config=backend.hcl`) and your AWS CLI pointed at the lab's Region.

## Everyday tasks

**What's deployed right now?**
```bash
curl -s "$(terraform output -raw web_url)/version" | jq
aws s3 cp "s3://freelab-artifacts-<account>-<region>/releases/current.json" - | jq
```

**Watch a rollout on an instance**
```bash
$(terraform output -raw web_shell_command)                  # Session Manager shell on web
sudo tail -f /var/log/freelab/agent.log
systemctl list-timers freelab-agent.timer                   # when the next poll runs
sudo systemctl start freelab-agent.service                  # poll now instead of waiting
```

**Logs**
```bash
aws logs tail /freelab/web --follow                         # web tier and its agent, from anywhere
aws logs tail /freelab/web --since 1h --filter-pattern '{ $.status >= 500 }'
```
API instances don't ship logs (no route to CloudWatch). SSH in and read `/var/log/freelab/api.log` and `agent.log`.

**SSH to an API instance**
```bash
terraform output api_ssh_commands
aws ec2-instance-connect ssh --instance-id i-0123... --os-user ec2-user --connection-type eice
```

**Roll back the app**: Actions > release-rollback. Run once with an empty version to list releases, then with the one you want. Or from your laptop, overwrite `releases/current.json` with `{"version":"r41-abc1234"}`.

**Change the banner without a deploy**
```bash
aws ssm put-parameter --name /freelab/web/banner --overwrite --value "Maintenance at 18:00"
```
The page shows it within a minute.

**Scale the API tier**: set the repository variable `API_INSTANCE_COUNT` to 2 or 3 and re-run the terraform workflow. The new instance gets the next fixed IP and the web instance's `API_URLS` changes, so the web instance is replaced too (new public IP).

**Roll the AMI** (pick up the latest Amazon Linux)
```bash
terraform apply -replace='aws_instance.api[0]' -replace='aws_instance.web'
```
New instances pull the current release at boot.

**Start or stop everything**: Actions > lab-power, or
```bash
aws ec2 start-instances --instance-ids $(terraform output -json all_instance_ids | jq -r 'join(" ")')
```
After a start, the web instance has a new public IP: `terraform refresh && terraform output web_url`, or read it from the lab-power job summary.

## Troubleshooting

**The site doesn't load**
1. Is the instance running? `lab-power` status. The nightly stop may have stopped it.
2. Did the public IP change? Get the current one (above).
3. Is your IP allowed? Check `ALLOWED_HTTP_CIDRS`.
4. Has a release been published? Before the first app publish, the service unit is skipped by its `ConditionPathExists` and nothing listens on port 80. `agent.log` says "no release published yet".

**The smoke test timed out**
- `agent.log` on the instance shows why. Typical causes: health check failed and the agent rolled back (`failed_version` holds the bad version), the instance is stopped, or the binary for its architecture is missing.
- The web tier reports `api_version` from whichever API instance answered. With several API instances, one may still be rolling out.

**"health check failed" and a rollback in agent.log**: run the new binary by hand on the instance to see the error (on a spare port, since the old version still holds the real one):
```bash
sudo -u freelab env $(xargs </etc/freelab/api.env) PORT=18081 /opt/freelab/api/releases/<version>/api
```
Once fixed and published as a new version, the agent deploys it (it only skips the exact version that failed).

**The API instance can't reach DynamoDB or S3**
- From the instance: `curl -sI https://dynamodb.<region>.amazonaws.com` should connect. A hang means routing or security groups: check that the private route table has the endpoint prefix-list routes and the API security group's egress rules exist.
- `AccessDenied` means IAM or the endpoint policy. Both must allow the action.

**Terraform: "Error acquiring the state lock"**: another plan or apply is running, or one crashed. Check the Actions tab first. If nothing is running, `terraform force-unlock <lock id>` with the ID from the error message.

**Terraform plan in CI fails with AccessDenied on `sts:AssumeRoleWithWebIdentity`**
- The repository variables are wrong or missing.
- The repository name in bootstrap's `github_repository` doesn't match exactly (it's case sensitive).
- The job runs in an environment the role doesn't trust, or a PR comes from a fork.

**Apply fails creating an IAM role with AccessDenied**: the role name must start with `freelab-rt-` and it must have `permissions_boundary` set to `freelab-rt-boundary`. That's the permission boundary doing its job.

**No alarm emails**: confirm the SNS subscription (search your inbox for "AWS Notification - Subscription Confirmation"). `aws sns list-subscriptions-by-topic` shows `PendingConfirmation` until you do.

**Drift detected**: read the job summary. If someone changed something in the console, either re-run the terraform workflow to put it back, or change the code to match and merge.

## Teardown

1. Actions > lab-destroy, type `destroy freelab`. Or locally: `terraform destroy` in `infra/lab`.
2. Optionally delete the GitHub environments and variables.
3. Bootstrap, only if you're done for good: in `infra/bootstrap/buckets.tf` remove the state bucket's `lifecycle { prevent_destroy = true }` and add `force_destroy = true`, then `terraform apply` followed by `terraform destroy`.
4. Check Billing > Free Tier a day later to confirm usage stopped.
