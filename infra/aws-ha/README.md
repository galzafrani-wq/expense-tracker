# Production on AWS: highly available, backed up, secured

This stack runs the Expense Tracker for real users, reachable from anywhere, on
**3 servers behind a load balancer**, with a **database standby (DR)**, **automatic
backups**, **security controls at every layer**, and **budget alerts**.
Everything is in your AWS project's Region, **eu-north-1** (Stockholm).

> The single-server stack in `infra/terraform` stays as a cheap development and demo
> environment. This one (`infra/aws-ha`) is production.

## Architecture

```
                        Users, anywhere on the internet
                                     │  HTTP / HTTPS
                          ┌──────────▼──────────┐
                          │      AWS WAF        │  attacks, bad IPs, rate limit
                          ├─────────────────────┤
                          │ Application Load    │  public subnets, all 3 zones
                          │ Balancer (ALB)      │  health checks every 15 s
                          └───┬───────┬───────┬─┘
              ┌───────────────┘       │       └───────────────┐
 eu-north-1a  │          eu-north-1b  │          eu-north-1c  │      private subnets
     ┌────────▼───────┐     ┌─────────▼──────┐     ┌──────────▼─────┐  (no public IPs,
     │ Server 1 (k3s) │◄───►│ Server 2 (k3s) │◄───►│ Server 3 (k3s) │   no SSH)
     │ frontend+backend│    │ frontend+backend│    │ frontend+backend│
     │ ArgoCD, monitoring (spread over the 3 servers)                │
     └────────┬───────┘     └─────────┬──────┘     └──────────┬─────┘
              └───────────────┬───────┴───────────────────────┘
                     ┌────────▼─────────┐    sync     ┌─────────────────┐
                     │ RDS PostgreSQL   │────────────►│ Standby (DR)    │  database subnets
                     │ primary          │             │ other zone      │  (no internet)
                     └──────────────────┘             └─────────────────┘

  AWS Backup vault (daily + weekly) · etcd snapshots in S3 · KMS encryption · Budget alerts
```

| You asked for | How it is built | Why this way |
|---|---|---|
| 3 servers for users | 3 EC2 servers forming one **k3s Kubernetes cluster**, one per Availability Zone; 3 copies of the frontend and backend spread over them | A failed server is replaced by the others automatically; the cluster keeps working with 2 of 3 |
| A load balancer in front | **Application Load Balancer**, managed by AWS and itself spread over 3 zones | A single load-balancer server would be a single point of failure |
| Online from anywhere | Public ALB address, or your own domain with **HTTPS** (`domain_name`) | Only the ALB is public; servers and database are private |
| DR server | **RDS Multi-AZ**: a synchronous standby database in another zone with automatic failover, plus app servers in 3 zones | Survives the loss of a whole data center without manual work |
| Backup server | **AWS Backup** (managed) + **RDS point-in-time restore** + **etcd snapshots in S3** | Encrypted, scheduled, retained and restorable from the console |
| Security for all the process | See [Security](#security-measures) | Defense in depth, from Git to the database |
| Usage and budget control | **AWS Budgets** alerts + resource tags + one-command teardown | See [Costs](#costs) |

> **About DR in another Region:** in the new AWS experience a project can only create
> resources in its own Region, so DR here protects against the loss of servers and whole
> Availability Zones (separate data centers in Stockholm), not of the entire Region.

## Deploy

**Prerequisites** (on Windows, run everything in **WSL**):
AWS CLI signed in with `aws login --profile expense-tracker`, Terraform ≥ 1.6, `jq`,
`kubectl`, and the [Session Manager plugin](https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-working-with-install-plugin.html).

```bash
export AWS_PROFILE=expense-tracker
cd infra/aws-ha
cp terraform.tfvars.example terraform.tfvars    # set alert_email (and optionally a domain)
terraform init
terraform plan
terraform apply                                  # ~15 minutes (RDS Multi-AZ is the slow part)
```

Confirm the **AWS Budgets email** you receive, so alerts can reach you.

Wait ~5 minutes for the servers to form the cluster, then:

```bash
# Terminal 1: private tunnel to the cluster (keep it open)
./scripts/k8s-tunnel.sh

# Terminal 2
export KUBECONFIG=~/.kube/expense-tracker-ha.yaml
kubectl get nodes -o wide          # 3 nodes Ready, one per zone
./scripts/bootstrap-ha.sh          # ArgoCD + monitoring + app on RDS, 3 replicas
terraform output app_url           # open it from anywhere
```

From then on, deployments are GitOps as before: push to `main`, CI builds and scans,
ArgoCD rolls the new version out across the 3 servers without downtime.

## Security measures

| Layer | Measure |
|---|---|
| **Code and pipeline** | Lint and tests on every change; Trivy scans of images (blocks HIGH/CRITICAL) and of this Terraform; actions pinned (Trivy by commit SHA); CI has no cloud credentials (GitOps pull model) |
| **Edge** | AWS WAF: AWS managed rules (common attacks, SQL injection, known bad inputs, malicious IPs) and per-IP rate limiting; ALB drops malformed headers; HTTPS with TLS 1.2+ when a domain is set |
| **Network** | Three-tier VPC: only the ALB is public; servers in private subnets with no public IPs; database subnets with no internet route; security groups allow exactly ALB → servers :80 → database :5432; default security group locked; VPC flow logs |
| **Servers** | No SSH and no open admin ports: access only through AWS Systems Manager (audited); IMDSv2 only; encrypted disks; automatic OS security updates; least-privilege IAM role |
| **Kubernetes** | Secrets encrypted at rest in etcd; non-root containers with dropped capabilities and seccomp; PodDisruptionBudgets; admin API reachable only through the SSM tunnel |
| **Data** | One customer-managed KMS key (yearly rotation) encrypts the database, backups, snapshots, logs and secrets; database accepts encrypted connections only (`rds.force_ssl`); S3 bucket private, versioned, TLS-only |
| **Secrets** | The DB password is generated and stored by RDS in Secrets Manager; the cluster join token is in SSM Parameter Store; none of them are in Git, user data or the CI |
| **Cost safety** | Budget alerts at 50/80/100% and on forecast; deletion protection on the database |

## Backup and DR runbook

| What fails | What happens | Recovery time (RTO) | Data loss (RPO) |
|---|---|---|---|
| One app server | ALB stops sending traffic to it within ~45 s; Kubernetes reschedules its pods | Automatic, < 2 min | None |
| A whole zone (data center) | Same as above for its server; RDS fails over to the standby | Automatic, ~2 min | None (synchronous) |
| Database primary | RDS promotes the standby at the same address | Automatic, 1–2 min | None |
| Bad data (bug, mistake) | Restore the database to any second in the last 7 days | ~20 min | Up to the chosen point |
| A server's disk | Restore its volume from AWS Backup (daily, 14 days; weekly, 8 weeks) | ~30 min | Up to 24 h |
| The whole cluster | Re-create with `terraform apply`; apps come back from Git via ArgoCD; optionally restore cluster state from an etcd snapshot in S3 | ~30–45 min | Up to 6 h of cluster state; app data is in RDS |

**Restore the database to a point in time:** RDS console → the database → *Actions →
Restore to point in time* → new instance; then point `database.external.host` at it
(`bootstrap-ha.sh` patch) and delete the old one when verified.

**Restore from AWS Backup:** AWS Backup console → *Backup vaults* →
`expense-tracker-vault` → recovery point → *Restore*.

**DR drill (worth showing in the project demo):**

```bash
# Stop one server, as if its zone failed
aws ec2 stop-instances --instance-ids $(terraform output -json node_instance_ids | jq -r '.[0]')
# The site keeps answering through the other two
watch -n 2 curl -s -o /dev/null -w '%{http_code}\n' "$(terraform output -raw app_url)"
# Test database failover
aws rds reboot-db-instance --db-instance-identifier expense-tracker-db --force-failover
# Bring the server back
aws ec2 start-instances --instance-ids $(terraform output -json node_instance_ids | jq -r '.[0]')
```

## Costs

Approximate on-demand prices in eu-north-1, running 24/7 (December 2026; check the
[AWS Pricing Calculator](https://calculator.aws/) before relying on them):

| Item | Monthly |
|---|---|
| 3 × EC2 t3.medium ($0.0432/h each) | ~$95 |
| NAT gateway ($0.045/h + data) | ~$35 |
| RDS PostgreSQL db.t4g.micro Multi-AZ ($0.033/h) + 20 GB storage ×2 | ~$30 |
| Application Load Balancer (hourly + capacity units) | ~$22 |
| Public IPv4 addresses (ALB × 3, NAT × 1) | ~$15 |
| WAF (web ACL + 5 rules + requests) | ~$11 |
| Disks (3 × 30 GB gp3), backups, logs, KMS, Secrets Manager | ~$15 |
| **Total** | **~$220/month (~$7/day)** |

**Keeping it under control:**
- The budget (`monthly_budget_usd`, default $250) emails you at 50%, 80% and 100%, and
  as soon as the forecast for the month goes over.
- For a hard limit, set a **spend limit in AWS Settings → Billing** (project owners only).
- Not running it all month? Tear it down after demos and re-create it when needed:
  everything comes back from Git. Leaving it up for one week costs about $50.
- Cheaper options: `db_multi_az = false` (−$12), `enable_waf = false` (−$11),
  `node_instance_type = "t3.small"` (−$47, but too tight for the monitoring stack).

## Tear down

```bash
# 1. Allow the database to be deleted (a final snapshot is still kept)
terraform apply -var db_deletion_protection=false
# 2. Delete everything
terraform destroy
```

Kept after destroy (delete manually when no longer needed): the final database
snapshot, recovery points in the backup vault, and the etcd snapshot bucket if it
is not empty.

## Known limits

- **One NAT gateway** (saves ~$70/month): if its zone fails, the site keeps serving, but
  the servers cannot pull new images until the zone recovers.
- **Prometheus data** is stored on one server's disk; if that server is replaced, the
  metrics history restarts (the dashboards and alerts come back from Git).
- **etcd snapshots to S3** use the servers' IAM role. If your k3s version does not pick
  up the instance role, snapshots are still kept locally on each server and in the
  daily AWS Backup of the disks.
