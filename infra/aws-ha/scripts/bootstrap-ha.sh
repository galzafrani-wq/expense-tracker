#!/usr/bin/env bash
# One-time platform setup on the HA cluster: puts the RDS password into Kubernetes,
# installs ArgoCD + monitoring (deploy/argocd/bootstrap.sh), then points the app at
# RDS with 3 replicas spread over the 3 nodes.
#
# Run from infra/aws-ha while scripts/k8s-tunnel.sh is running in another terminal:
#   export KUBECONFIG=~/.kube/expense-tracker-ha.yaml
#   AWS_PROFILE=expense-tracker ./scripts/bootstrap-ha.sh
set -euo pipefail

cd "$(dirname "$0")/.."
REPO_ROOT="$(cd ../.. && pwd)"
REGION=$(terraform output -raw region)
DB_HOST=$(terraform output -raw db_endpoint)
DB_SECRET_ARN=$(terraform output -raw db_secret_arn)
NS=expense-tracker

kubectl get nodes >/dev/null || { echo "kubectl cannot reach the cluster. Is k8s-tunnel.sh running?" >&2; exit 1; }
READY=$(kubectl get nodes --no-headers | grep -c " Ready" || true)
echo "==> $READY node(s) Ready"

echo "==> Copying the RDS password from Secrets Manager into Kubernetes"
DB_PASSWORD=$(aws secretsmanager get-secret-value --region "$REGION" --secret-id "$DB_SECRET_ARN" \
  --query SecretString --output text | jq -r .password)
kubectl create namespace "$NS" --dry-run=client -o yaml | kubectl apply -f -
kubectl -n "$NS" create secret generic expense-tracker-db \
  --from-literal=password="$DB_PASSWORD" --dry-run=client -o yaml | kubectl apply -f -
unset DB_PASSWORD

echo "==> Installing ArgoCD, monitoring and the app"
"$REPO_ROOT/deploy/argocd/bootstrap.sh"

echo "==> Switching the app to RDS, 3 replicas each, spread over the nodes"
PATCH=$(jq -n --arg host "$DB_HOST" '{spec:{source:{helm:{valuesObject:{
  database:{external:{enabled:true, host:$host}},
  backend:{replicas:3},
  frontend:{replicas:3},
  ingress:{host:""}
}}}}}')
kubectl -n argocd patch application expense-tracker --type merge -p "$PATCH"

echo
echo "Done. ArgoCD is rolling out the app; follow it with:"
echo "  kubectl -n $NS get pods -o wide -w"
echo "App URL: $(terraform output -raw app_url)"
