# Free Tier & Costs

## Which free tier do you have?

AWS changed the free tier on 15 July 2025. Your account's creation date decides which rules apply.

| | Free plan (accounts created on or after 15 July 2025) | Legacy free tier (older accounts) |
| --- | --- | --- |
| How it works | $100 in credits at sign-up, plus up to $100 more for completing activities. Lasts 6 months or until the credits run out. | Fixed monthly allowances per service for 12 months after sign-up, plus "always free" offers. |
| Can you be billed? | No. The free plan never charges beyond the credits. When it ends, the account is closed unless you upgrade; data is kept for 90 days. | Yes. Anything beyond the allowances bills your card. |
| EC2 | Eligible types include t3.micro, t3.small, t4g.micro, t4g.small and a few larger flex types. Usage draws down the credits. | 750 hours a month of t2.micro or t3.micro (depending on the Region), shared by all your instances. |
| Limits | Some services and purchase options aren't available on the free plan. | None, beyond what you're willing to pay. |

To see what EC2 considers free tier eligible for your account and Region:

```bash
aws ec2 describe-instance-types --filters Name=free-tier-eligible,Values=true \
  --query 'InstanceTypes[].InstanceType' --output text
```

The lab stack runs the same query and picks from the result (`terraform output free_tier_eligible_instance_types`). If you set `instance_type` to something not on that list, the plan fails unless you also set `allow_non_free_tier_instance = true`.

## What each resource costs here

| Resource | In this project | Legacy free tier | Free plan |
| --- | --- | --- | --- |
| EC2 instances | 2 micro instances (1 web, 1 api) | Covered while the total stays under 750 hours a month. 2 instances × 24 h × 30 days = 1,440, hence the nightly stop. | Draws credits: roughly 0.8 to 1.2 US cents per instance-hour for micro types, depending on type and Region. |
| EBS | 2 × 8 GB gp3 | 30 GB covered | Draws credits, cents per month |
| Public IPv4 | 1 (web) | 750 hours a month covered | Draws credits, $0.005 an hour (about $3.65 a month) |
| S3 | ~150 MB of releases, ~17,000 GETs a month with 2 instances running 24/7 | 5 GB, 20,000 GET, 2,000 PUT covered | Draws credits, cents |
| DynamoDB | Provisioned 5 RCU / 5 WCU, tiny data | Always free: 25 GB, 25 RCU, 25 WCU | Same always-free offer |
| CloudWatch | 1 log group, 1 custom metric, up to 7 alarms | Always free: 5 GB logs, 10 custom metrics, 10 alarms | Same |
| SNS | email alerts | 1,000 emails a month | Same |
| EventBridge Scheduler | 1 schedule, 1 run a day | 14 million invocations a month | Same |
| SSM Parameter Store | 1 standard parameter | Free | Free |
| VPC, subnets, IGW, gateway endpoints, security groups, IAM, EICE | | Free | Free |
| AWS Budgets | 1 notification budget | Free | Free |

Rough total on the free plan with the defaults and the nightly stop (instances up about 12 hours a day): well under $15 a month, so the credits last the whole 6 months. Running 24/7 roughly doubles the instance part. These are estimates; check the AWS Pricing Calculator for your Region.

## The guardrails, all in one place

1. **Instance type auto-selection and a precondition** (`data.tf`, `compute.tf`).
2. **Standard CPU credit mode** on burstable types: throttle instead of billing for bursts.
3. **No NAT gateway, no load balancer, no interface endpoints.** Gateway endpoints for S3 and DynamoDB instead.
4. **One public IPv4** (the API tier has none), and no Elastic IP, which would bill while the instance is stopped.
5. **Provisioned DynamoDB capacity** inside the always-free allowance; validation keeps it at 25 or below.
6. **No customer managed KMS keys** ($1 a month each); AWS managed or AWS owned keys throughout.
7. **Detailed monitoring off**, 7-day log retention, one custom metric.
8. **Nightly stop schedule** (EventBridge Scheduler), plus the `lab-power` workflow to start and stop on demand.
9. **Check blocks** that warn about EBS over 30 GB or instance hours over 750.
10. **Budget alerts** at 50% and 100% of $5, plus a forecast alert, in the bootstrap stack so they survive a lab destroy.
11. **Release pruning:** only the newest 5 releases stay in S3.
12. **`lab-destroy`** workflow for a clean teardown.

## Things that would cost money if you change them

- `api_instance_count = 3`: 4 instances share the 750 hours. Fine for a few hours a day, not 24/7.
- `allowed_http_cidrs` doesn't matter for cost, but an open site can attract bot traffic and data transfer (100 GB a month out to the internet is free across AWS).
- Adding a NAT gateway, ALB, interface endpoint, Elastic IP on a stopped instance, Secrets Manager secret or KMS key: each bills hourly or monthly from the first minute.
- `deploy_poll_seconds` below 300 with several instances can push S3 GETs past 20,000 a month (still only cents).
- Turning on PITR, on-demand DynamoDB, detailed monitoring or long log retention.
- Leaving EBS snapshots or AMIs around if you create them while experimenting.

## Checking your usage

- **Billing and Cost Management > Free Tier**: usage against each allowance, with a forecast. On the free plan, the credit balance and days remaining.
- **Cost Explorer**, grouped by service, filtered by the tag `Project = freelab` once you activate it as a cost allocation tag (Billing > Cost allocation tags).
- Free tier usage alerts: Billing preferences > "Receive Free Tier usage alerts".
