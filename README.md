# 💰 Expense Tracker: DevOps Final Project

An expense-tracking web app, used as the base for a full CI/CD and cloud-infrastructure pipeline.

![CI](https://github.com/galzafrani-wq/expense-tracker/actions/workflows/ci.yml/badge.svg)

## Architecture

```
 Browser ──► Frontend (nginx :8080) ──/api──► Backend (FastAPI :8000) ──► PostgreSQL
                                                   │
                                                   └── /metrics ──► Prometheus ──► Grafana
                                                                        └──► Alertmanager
```

| Component | Tech |
|-----------|------|
| Backend   | Python 3.12, FastAPI, SQLAlchemy |
| Database  | PostgreSQL 16 |
| Frontend  | HTML + vanilla JS, served by nginx (non-root) |
| Containers| Docker (multi-stage builds), docker-compose |
| CI        | GitHub Actions: ruff lint → pytest → Helm lint → build → Trivy scan → push to GHCR |
| CD        | GitOps: CI bumps image tag in Git → ArgoCD syncs to k3s |
| IaC       | Terraform: single node (dev) and HA production (3 nodes, ALB, WAF, RDS Multi-AZ, AWS Backup) |
| Images    | Packer: VMware OVA (Ubuntu 24.04 + k3s), optional alternative to AWS |
| Monitoring| kube-prometheus-stack: Prometheus, Alertmanager, Grafana (deployed by ArgoCD) |

## Run locally

```bash
cp .env.example .env          # change the password
docker compose up --build
```

- App: http://localhost:8080
- API docs (Swagger): http://localhost:8000/docs
- Health: http://localhost:8000/health
- Metrics: http://localhost:8000/metrics

## Run tests without Docker

```bash
cd backend
python -m venv .venv && source .venv/bin/activate
pip install -r requirements-dev.txt
ruff check . && pytest -v
```

## API

| Method | Path | Description |
|--------|------|-------------|
| GET    | `/api/expenses?category=` | List expenses (optional filter) |
| POST   | `/api/expenses` | Create an expense |
| DELETE | `/api/expenses/{id}` | Delete an expense |
| GET    | `/api/summary` | Totals per category |
| GET    | `/health` | Liveness/readiness probe |
| GET    | `/metrics` | Prometheus metrics |

## CI/CD pipeline

On every pull request: lint + tests + image build + vulnerability scan.
On push to `main`, it also pushes images to GitHub Container Registry, tagged with the commit SHA and `latest`.

### AI auto-heal

When the `CI` workflow fails, `.github/workflows/ai-auto-heal.yml` wakes up:

```
CI fails -> download failed logs -> Gemini diagnoses root cause
         -> Claude proposes a fix -> PR from ai-heal/<run-id> for human review
```

The engine lives in `.ai-healer/` (`gemini_analyzer.py`, `claude_fixer.py`, `orchestrator.py`). Flaky or infrastructure failures are reported as `NOT_FIXABLE` and skipped, the healer never edits `.github/` or `.ai-healer/`, and `ai-heal/*` branches are ignored so it cannot loop. Requires the `GEMINI_API_KEY` and `ANTHROPIC_API_KEY` repository secrets.

**Demo (kept for learning):** PR #4 (`demo/break-ci`) added a deliberate unused import, so ruff failed. The healer then opened PR #8 (`ai-heal/52271665273`), where Gemini named the root cause and Claude removed the offending line. Both PRs were closed unmerged and their branches kept as a worked example.

## Cloud infrastructure (Terraform)

`infra/terraform` provisions a low-cost, single-node Kubernetes environment on AWS:

```
AWS (eu-north-1, the project Region)
└── VPC 10.0.0.0/16
    └── Public subnet 10.0.1.0/24 ── Internet Gateway
        └── EC2 t3.medium (Ubuntu 24.04) + Elastic IP
            ├── k3s (lightweight Kubernetes), installed by user_data
            ├── Security group: 80/443 public; 22 + 6443 admin IP only
            ├── IAM role for SSM Session Manager
            └── Encrypted gp3 disk, IMDSv2 enforced
```

**Why k3s on EC2 and not EKS?** EKS charges ~$73/month for the control plane alone.
k3s is a CNCF-certified Kubernetes distribution, so the same manifests, Helm charts and ArgoCD work unchanged,
and the project can be migrated to EKS later by swapping only this module.

### Deploy

Prerequisites: an AWS account, the AWS CLI configured (`aws configure`), Terraform ≥ 1.6, an SSH key.

```bash
cd infra/terraform
cp terraform.tfvars.example terraform.tfvars   # set admin_cidr to your IP
terraform init
terraform plan
terraform apply
```

After ~2–3 minutes k3s is ready:

```bash
mkdir -p ~/.kube
eval "$(terraform output -raw fetch_kubeconfig_command)"
export KUBECONFIG=~/.kube/expense-tracker.yaml
kubectl get nodes
```

### Tear down (do this whenever you're not using it!)

```bash
terraform destroy
```

Approximate cost while running: t3.medium ≈ $0.048/hour (~$35/month if left on 24/7) + 30 GB disk ≈ $3/month + public IPv4 ≈ $3.6/month.
Prices change, so check the [AWS pricing calculator](https://calculator.aws/).

### CI for infrastructure

`.github/workflows/terraform.yml` runs on every change under `infra/terraform`:
`terraform fmt` → `terraform validate` → Trivy IaC security scan.
Intentional exceptions are documented in `.trivyignore`.

## Kubernetes deployment (Helm + ArgoCD / GitOps)

```
 git push ──► GitHub Actions ──► build + scan + push images (ghcr.io, tagged with commit SHA)
                    │
                    └──► commit new tag to deploy/helm/expense-tracker/values.yaml
                                        │
                     ArgoCD (in cluster) ◄── watches Git ──┘
                                        │
                                        └──► helm upgrade → rolling update, zero downtime
```

**Helm chart** (`deploy/helm/expense-tracker`):
- Backend and frontend Deployments (2 replicas each) with readiness/liveness probes and resource limits
- PostgreSQL StatefulSet with a persistent volume
- Traefik Ingress (built into k3s): `/api` → backend, `/` → frontend
- Hardened pods: non-root, numeric UIDs, all Linux capabilities dropped, seccomp `RuntimeDefault`
- The DB password is never stored in Git; it comes from a Kubernetes Secret created at bootstrap

**ArgoCD** (`deploy/argocd`): an `Application` with automated sync, `prune` and `selfHeal`.
Git is the single source of truth, and any manual `kubectl` change is reverted automatically.

### First-time setup

1. The GitHub username (`galzafrani-wq`) is already set in `deploy/argocd/application.yaml` and `values.yaml`. If you fork the repo, replace it with yours.
2. The images in GHCR are public: packages that Actions publishes from a public repo inherit its visibility, so no extra step is needed.
3. With the cluster from the Terraform step:

```bash
export KUBECONFIG=~/.kube/expense-tracker.yaml
./deploy/argocd/bootstrap.sh
```

4. In `values.yaml`, set `ingress.host: "<public-ip>.nip.io"` and push. ArgoCD deploys it, and the app is available at `http://<public-ip>.nip.io`.

### Rollback

Either `git revert` the deploy commit (the GitOps way) or use **History and Rollback** in the ArgoCD UI.

## Monitoring and alerting

The monitoring stack (`deploy/argocd/monitoring.yaml`) is installed by ArgoCD from the
`kube-prometheus-stack` chart (pinned version), sized for a single t3.medium node.
The app chart adds three things to it (`templates/monitoring.yaml`):

| Resource | Purpose |
|----------|---------|
| `ServiceMonitor` | Prometheus scrapes `/metrics` on every backend pod every 30s |
| `PrometheusRule` | Five alerts (below) |
| `ConfigMap` with `grafana_dashboard: "1"` | Grafana loads the **Expense Tracker** dashboard automatically, as code |

**Metrics exposed by the backend**
- HTTP: request count by endpoint/method/status, latency histogram (`prometheus-fastapi-instrumentator`)
- Business: `expenses_created_total{category}`, `expenses_amount_total{category}`, `expenses_deleted_total`

Category is user input, so the number of label values is capped (20 per pod, the rest become `other`)
to prevent a *cardinality explosion* in Prometheus.

**Dashboard** (21 panels): business KPIs and spending by category; API golden signals
(traffic, errors, latency p50/p95/p99, slowest endpoints); CPU, memory, restarts and DB readiness.
Firing alerts appear as annotations on the graphs.

**Alerts**

| Alert | Condition | Severity |
|-------|-----------|----------|
| `ExpenseTrackerBackendDown` | no backend pod answers scrapes for 2m | critical |
| `ExpenseTrackerDatabaseNotReady` | PostgreSQL has no ready replica for 5m | critical |
| `ExpenseTrackerPodRestarting` | more than 3 restarts in 15m (crash loop) | warning |
| `ExpenseTrackerHighErrorRate` | more than 5% of API requests return 5xx for 5m | warning |
| `ExpenseTrackerHighLatency` | p95 latency above 500ms for 10m | warning |

Thresholds are configurable in `values.yaml` under `monitoring.alerts`.
The CI validates the rules with `promtool` and the dashboard JSON with `jq`.

### Open the UIs

`bootstrap.sh` prints the Grafana password. Then:

```bash
kubectl -n monitoring port-forward svc/monitoring-grafana 3000:80                        # http://localhost:3000
kubectl -n monitoring port-forward svc/monitoring-kube-prometheus-prometheus 9090:9090   # Prometheus
kubectl -n monitoring port-forward svc/monitoring-kube-prometheus-alertmanager 9093:9093 # Alertmanager
```

UIs are reached through port-forward rather than a public Ingress, so they are never exposed to the internet.

### Demo: trigger an alert

ArgoCD's `selfHeal` reverts manual changes within seconds, so pause auto-sync first:

```bash
# 1. Pause GitOps auto-sync for the app
kubectl -n argocd patch application expense-tracker --type merge -p '{"spec":{"syncPolicy":{"automated":null}}}'

# 2. Break it
kubectl -n expense-tracker scale deploy/expense-tracker-backend --replicas=0
```

After about 2 minutes `ExpenseTrackerBackendDown` fires in Alertmanager and appears on the dashboard.

```bash
# 3. Re-enable auto-sync: ArgoCD restores the 2 replicas from Git and the alert resolves
kubectl apply -f deploy/argocd/application.yaml
```

This single demo shows monitoring, alerting and GitOps self-healing working together.

**Possible next step:** route alerts to Slack or email by adding an Alertmanager receiver
(with the webhook URL kept in a Secret).

## Production on AWS: 3 servers, load balancer, DR, backups

`infra/aws-ha` runs the platform for real users, reachable from anywhere: **3 k3s servers in
3 Availability Zones behind an Application Load Balancer** with AWS WAF, **RDS PostgreSQL
Multi-AZ** as the database DR, **AWS Backup** plus point-in-time restore, encryption with a
customer-managed KMS key, no SSH (Systems Manager only), and **AWS Budgets** alerts.
See [infra/aws-ha/README.md](infra/aws-ha/README.md) for the architecture, security measures,
DR runbook and costs.

## Run on VMware (alternative to AWS)

The `vmware/` folder builds the whole platform as a local VMware VM instead of an AWS server:
a **Packer** template produces an `.ova` image (Ubuntu 24.04 + k3s) that sets up ArgoCD,
monitoring and the app by itself on first boot. A manual install script is included as well.
CI, GHCR and GitOps stay exactly the same. See [vmware/README.md](vmware/README.md).

## Roadmap

- [x] 1. App + Docker + docker-compose
- [x] 2. CI with GitHub Actions (lint, tests, Trivy, push)
- [x] 3. Terraform: cloud infrastructure (AWS VPC + EC2 + k3s)
- [x] 4. Helm chart
- [x] 5. ArgoCD (GitOps continuous delivery)
- [x] 6. Prometheus + Grafana monitoring and alerts
- [x] 7. Production: HA on AWS (3 nodes, load balancer, DR, backups, security, budget)
- [ ] 8. Demo video + screenshots
