# Next Steps & Exercises

Ways to extend the lab, roughly from easiest to biggest. Each one is a good story for "tell me about something you built". Cost notes assume the free tier.

## Small, free

1. **Pin actions to commit SHAs.** Replace every `@v5` with a SHA and a version comment; watch Dependabot update them. (Free)
2. **Add a `moved` block.** Rename `aws_instance.web` to `aws_instance.frontend` with a `moved { from = ... to = ... }` block and confirm the plan shows no replacement. (Free)
3. **Import something.** Create a security group in the console, then adopt it with an `import` block and `terraform plan -generate-config-out=generated.tf`. (Free)
4. **Customer managed policy for the CloudWatch agent.** Replace `CloudWatchAgentServerPolicy` with a policy scoped to the log group ARN. Verify the agent still ships logs. (Free)
5. **Session tags or `job_workflow_ref` in the OIDC trust.** Restrict the publisher role to `app.yml` on `main` by matching the `job_workflow_ref` claim (needs a customized `sub` claim template set through the GitHub API). (Free)
6. **A Terraform module.** Move the instance resources into `infra/modules/service` with inputs for subnet, port, env and role, and call it twice. (Free)
7. **Policy as code.** Add conftest or OPA rules on `terraform show -json` output, for example "every aws_instance must have http_tokens = required". (Free)
8. **Coordinated rollout.** Make the API agents deploy one at a time: add a short random delay or an S3 object per instance acting as a "slot". (Free)

## Medium

9. **Lambda + API Gateway.** Rewrite the API tier as a Lambda behind an HTTP API, reading the same table. Compare cold starts and cost model. (Lambda: 1 million requests a month always free. HTTP API: 1 million calls a month on the legacy 12-month tier.)
10. **CloudFront in front of the web tier**, with the instance as a custom origin. Adds HTTPS on a `*.cloudfront.net` name with no certificate work. (Legacy always-free: 1 TB out and 10 million requests a month.)
11. **Bake an AMI with Packer** (or EC2 Image Builder) that contains the agent and units, so user data only writes config. Compare boot times. (Snapshots bill per GB-month; delete old ones.)
12. **Terratest or `terraform test`.** Write `.tftest.hcl` files that run `plan` with mocked providers and assert on the instance type and security group rules. (Free with mocks)
13. **Secrets.** Add a SecureString parameter for an API key the web tier sends to the API, and rotate it with a Lambda on a schedule. (SecureString with `aws/ssm`: free)

## Big, and not free

14. **ALB + Auto Scaling group** with a launch template, rolling instance refresh on new AMIs, target group health checks. (ALB: about $16+ a month. On the free plan it draws credits; legacy accounts get 750 ALB hours a month for 12 months.)
15. **ECS on Fargate.** Containerize both services, push to ECR, deploy with ECS rolling or blue/green updates through CodeDeploy. (Fargate bills per vCPU-second; a tiny task runs about $9 a month 24/7.)
16. **EKS.** Your Kubernetes background makes this the strongest interview story: the same app with Helm or Kustomize, Argo CD pulling from Git, IRSA or EKS Pod Identity instead of instance roles, the AWS Load Balancer Controller. (The control plane is about $73 a month; do it in a short burst and destroy.)
17. **Multi-account.** AWS Organizations with separate dev and prod accounts, SCPs, IAM Identity Center, and the pipeline promoting the same release from dev to prod with an approval in between. (Organizations is free; each account has its own free tier status.)

## Interview stories this project gives you

- "I designed a free tier AWS lab with a two-tier app, no NAT, gateway endpoints and endpoint policies, and explained the trade-offs."
- "I built CI/CD with GitHub OIDC and four least-privilege roles, a permission boundary to prevent privilege escalation, and environment-gated applies."
- "Deployments are pull-based with checksum verification, atomic switches, health checks and automatic rollback, the same model as Argo CD, and the agent is tested in CI."
- "Terraform split into bootstrap and workload stacks, S3 native locking, preconditions and check blocks as cost guardrails, drift detection weekly."

Connect it to your on-prem work: the agent is GitOps on EC2; the permission boundary is the AWS version of scoping a Kubernetes operator's RBAC; gateway endpoints are like keeping cluster traffic on an internal network instead of going out through a proxy.
