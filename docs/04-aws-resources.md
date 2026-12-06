# AWS Resources, One by One

For each resource: what it does here, the free tier angle, and what an interviewer might ask about it.

## Bootstrap stack

### S3 buckets (state and artifacts)
- **Here:** `freelab-tfstate-<account>-<region>` holds Terraform state; `freelab-artifacts-<account>-<region>` holds releases. Both versioned, encrypted with SSE-S3, Block Public Access on, Object Ownership "bucket owner enforced" (ACLs disabled), and a bucket policy that denies non-TLS requests.
- **Free tier:** legacy: 5 GB Standard storage, 20,000 GET and 2,000 PUT requests a month for 12 months. A release is about 30 MB and the pipeline keeps five. The instances' polling is the main GET consumer: one request per instance every 5 minutes is about 8,640 a month per instance while running.
- **Interview:** bucket names are global, hence account and Region in the name. Know the four encryption options (SSE-S3, SSE-KMS, DSSE-KMS, SSE-C), that ACLs are legacy, and that S3 has been strongly consistent for reads after writes since 2020. Lifecycle rules here expire old object versions so versioning doesn't grow forever.

### IAM OIDC provider for GitHub
- **Here:** lets GitHub Actions exchange its signed job token for AWS credentials with `sts:AssumeRoleWithWebIdentity`.
- **Free tier:** IAM is free.
- **Interview:** the trust policy must check `aud` and `sub`. Without the `sub` condition, any GitHub repository in the world could assume the role. Thumbprints are no longer required for GitHub; AWS validates the certificate chain itself.

### CI roles and the permission boundary
- **Here:** `freelab-ci-plan` (ReadOnlyAccess plus lock files), `-apply` (PowerUserAccess plus scoped IAM), `-publisher` (release prefix in the artifact bucket), `-operator` (start and stop tagged instances). `freelab-rt-boundary` caps every role the apply role creates.
- **Interview:** effective permissions are the intersection of identity policies, the boundary, SCPs and session policies, minus explicit denies. Permission boundaries are how you safely delegate role creation. The operator role uses ABAC (`aws:ResourceTag/Project`) instead of listing instance IDs.

### AWS Budgets
- **Here:** a monthly cost budget (default $5) emailing at 50% and 100% actual, and 100% forecast. `include_credit = false` so it measures real usage even while credits pay for it.
- **Free tier:** budgets that only notify are free.
- **Interview:** budgets alert, they don't stop spending (budget actions can apply an SCP or IAM policy, or stop instances). Cost Anomaly Detection is the complementary, ML-based control.

## Lab stack: network

### VPC and subnets
- **Here:** `10.42.0.0/16`, one public and one private /24 per AZ, in up to two AZs that offer the chosen instance type. DNS support and hostnames enabled (needed for endpoint DNS and private hostnames).
- **Free tier:** VPCs, subnets, route tables and internet gateways are free. Public IPv4 addresses are not (see below).
- **Interview:** AWS reserves 5 addresses per subnet (network, router, DNS, future use, broadcast). "Public" just means the route table has a route to an internet gateway. Plan CIDRs so they won't overlap networks you may peer with later.

### Internet gateway and route tables
- **Here:** the public route table sends `0.0.0.0/0` to the internet gateway. The private one has no default route; only the gateway endpoints add routes, through prefix lists.
- **Interview:** an internet gateway does 1:1 NAT for instances with public IPs; a NAT gateway lets private instances start outbound connections. NAT gateways cost about $0.045 an hour plus $0.045 per GB in many Regions, the most common surprise on a lab bill.

### Gateway VPC endpoints (S3 and DynamoDB)
- **Here:** give the private subnet a path to S3 and DynamoDB without a NAT gateway. Endpoint policies restrict what can be reached: the release bucket and the Amazon Linux repositories for S3, the notes table for DynamoDB.
- **Free tier:** gateway endpoints are free. Interface endpoints (PrivateLink, for every other service) cost about $0.01 per hour per AZ plus data.
- **Interview:** gateway endpoints exist only for S3 and DynamoDB and work through route table entries; interface endpoints are ENIs with private IPs and DNS. Endpoint policies plus bucket policies with `aws:SourceVpce` give you data perimeters.

### Subnet CIDR reservations
- **Here:** a small "explicit" reservation (`10.42.10.16/28` and `10.42.11.16/28` by default) in each private subnet. AWS never auto-assigns addresses from it, so the API instances' fixed IPs can't be taken by another network interface, such as the Instance Connect Endpoint's.
- **Free tier:** free.
- **Interview:** a little-known feature. The other reservation type, "prefix", sets aside a range for prefix delegation, which EKS uses to give pods many IPs per network interface.

### EC2 Instance Connect Endpoint
- **Here:** SSH into the private API instances with no bastion, no public IP and no stored keys. `aws ec2-instance-connect ssh --connection-type eice` pushes a one-time key and tunnels through the endpoint.
- **Free tier:** no additional charge. One endpoint per VPC, 20 concurrent connections, connections last up to an hour.
- **Interview:** compare bastion hosts (patching, exposed port 22, key sprawl), Session Manager (needs the SSM agent and a route to SSM, full audit) and EICE (needs only a security group path). All access is controlled by IAM and logged in CloudTrail.

### Security groups
- **Here:** `web` (80 in from allowed CIDRs; 443 out, 8081 out to `api`), `api` (8081 in from `web`, 22 in from `eice`; 443 out only to the S3 and DynamoDB prefix lists), `eice` (22 out to `api`). The default group is emptied.
- **Interview:** security groups are stateful and allow-only; network ACLs are stateless, ordered and support deny. Referencing groups instead of CIDRs keeps rules valid as IPs change. Traffic to the Amazon DNS resolver, IMDS and the time sync service isn't filtered by security groups.

## Lab stack: compute

### EC2 instances
- **Here:** one web instance (public subnet, public IP) and 1 to 3 API instances (private subnets, fixed private IPs). Amazon Linux 2023, gp3 root volumes, IMDSv2 required, basic monitoring, standard CPU credits. User data writes the systemd units and the deploy agent.
- **Free tier:** the type is chosen from what `DescribeInstanceTypes` reports as `free-tier-eligible` for your account, preferring Graviton (`t4g.micro`). Legacy free tier: 750 hours a month of t2.micro or t3.micro in total, 30 GB of EBS. Free plan: eligible types include t3.micro, t3.small, t4g.micro, t4g.small and some others, paid from credits.
- **Interview:**
  - **Burstable instances** earn CPU credits below their baseline and spend them above it. "Standard" mode throttles at zero credits; "unlimited" keeps bursting and bills for it. The CPU credit alarm warns before throttling.
  - **Stop vs terminate:** stopping keeps the EBS volume (still billed for storage) and private IP, but the public IP changes. Elastic IPs keep the public IP but bill while the instance is stopped.
  - **IMDSv2:** session tokens via `PUT`, hop limit 1 so containers can't reach it.
  - **User data** runs once at first boot as root via cloud-init, limited to 16 KB.

### IAM roles and instance profiles
- **Here:** `freelab-rt-web` (Session Manager, CloudWatch agent, read releases, read the banner), `freelab-rt-api` (read releases, item-level DynamoDB actions on one table). An instance profile is the container that attaches a role to an instance.
- **Interview:** the SDK on EC2 gets credentials from IMDS, which serves temporary credentials for the role and rotates them before expiry. `iam:PassRole` is what lets someone attach a role to a resource; it's a privilege escalation vector if granted on `*`.

## Lab stack: data and config

### DynamoDB table
- **Here:** `freelab-notes`, partition key `id`, provisioned 5 read and 5 write capacity units.
- **Free tier:** always free: 25 GB, 25 RCU and 25 WCU per account (provisioned mode). On-demand mode bills per request and isn't covered by that allowance.
- **Interview:** one RCU is one strongly consistent read per second of up to 4 KB (two eventually consistent); one WCU is one write per second of up to 1 KB. Scan reads the whole table; design keys so you can Query. Know GSIs vs LSIs, conditional writes (used here), TTL, Streams, PITR and global tables.

### SSM Parameter Store
- **Here:** `/freelab/web/banner`, a String parameter the web tier re-reads every minute. Terraform sets the initial value and then ignores changes, so you can edit it live.
- **Free tier:** standard parameters with standard throughput are free. SecureString uses KMS; with the AWS managed `aws/ssm` key there's no key charge.
- **Interview:** Parameter Store vs Secrets Manager: Secrets Manager costs $0.40 per secret a month but has built-in rotation, cross-account sharing and replication. Hierarchical names (`/app/env/key`) let you grant access by path.

## Lab stack: operations

### CloudWatch Logs, metric filter and alarms
- **Here:** the CloudWatch agent on the web instance ships the service and agent logs to `/freelab/web` (7-day retention). A metric filter turns `{ $.status >= 500 }` into the `freelab/web Http5xx` metric. Alarms: status check per instance, web CPU, web CPU credits, web 5xx.
- **Free tier:** always free: 10 custom metrics, 10 alarms, 5 GB of log data (ingestion and storage combined), basic EC2 metrics. Detailed monitoring (1-minute metrics) costs extra, so it's off.
- **Interview:** `treat_missing_data` matters: here it's `notBreaching` because stopped instances send no data. Logs without retention are kept forever and cost forever. Basic monitoring is 5-minute resolution; alarms can't be faster than the metric.

### SNS topic and email subscription
- **Here:** `freelab-alerts`, email subscription to `alert_email`.
- **Free tier:** 1,000 email deliveries a month.
- **Interview:** CloudWatch can't publish to a topic encrypted with the AWS managed `aws/sns` key, because you can't edit that key's policy. Use no encryption or a customer managed key with a policy for `cloudwatch.amazonaws.com`.

### EventBridge Scheduler
- **Here:** `freelab-nightly-stop` calls `ec2:StopInstances` directly through a universal target (`arn:aws:scheduler:::aws-sdk:ec2:stopInstances`), with retries, in your time zone. The role it assumes can only stop instances tagged `Project=freelab`.
- **Free tier:** 14 million invocations a month.
- **Interview:** Scheduler vs EventBridge rules with schedules: Scheduler supports time zones, one-time schedules, flexible windows and 270+ services directly, with no Lambda glue. The trust policy uses `aws:SourceAccount` against the confused deputy problem.
