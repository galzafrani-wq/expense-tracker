#!/usr/bin/env bash
# One-time setup on a fresh cluster: installs ArgoCD, creates the secrets that must
# never live in Git, and registers the monitoring stack and the expense-tracker app.
# Usage: KUBECONFIG=~/.kube/expense-tracker.yaml ./deploy/argocd/bootstrap.sh
set -euo pipefail

ARGOCD_VERSION="${ARGOCD_VERSION:-stable}"
APP_NS="expense-tracker"
MON_NS="monitoring"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

random_password() { openssl rand -base64 24 | tr -d '/+='; }

echo "==> Installing ArgoCD (${ARGOCD_VERSION})"
kubectl create namespace argocd --dry-run=client -o yaml | kubectl apply -f -
kubectl apply -n argocd --server-side \
  -f "https://raw.githubusercontent.com/argoproj/argo-cd/${ARGOCD_VERSION}/manifests/install.yaml"
kubectl -n argocd rollout status deploy/argocd-server --timeout=300s

echo "==> Creating secrets (only if missing)"
kubectl create namespace "$APP_NS" --dry-run=client -o yaml | kubectl apply -f -
kubectl create namespace "$MON_NS" --dry-run=client -o yaml | kubectl apply -f -

if ! kubectl -n "$APP_NS" get secret expense-tracker-db >/dev/null 2>&1; then
  kubectl -n "$APP_NS" create secret generic expense-tracker-db \
    --from-literal=password="$(random_password)"
fi

if ! kubectl -n "$MON_NS" get secret grafana-admin >/dev/null 2>&1; then
  kubectl -n "$MON_NS" create secret generic grafana-admin \
    --from-literal=admin-user=admin \
    --from-literal=admin-password="$(random_password)"
fi

echo "==> Registering the monitoring stack"
kubectl apply -f "$SCRIPT_DIR/monitoring.yaml"

echo "==> Waiting for the Prometheus Operator CRDs (the app chart uses them)"
until kubectl get crd servicemonitors.monitoring.coreos.com prometheusrules.monitoring.coreos.com >/dev/null 2>&1; do
  sleep 5
done

echo "==> Registering the application"
kubectl apply -f "$SCRIPT_DIR/application.yaml"

echo
echo "ArgoCD   - user: admin, password:"
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d
echo
echo "Grafana  - user: admin, password:"
kubectl -n "$MON_NS" get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d
echo
echo
echo "ArgoCD UI:      kubectl -n argocd port-forward svc/argocd-server 8443:443        -> https://localhost:8443"
echo "Grafana:        kubectl -n monitoring port-forward svc/monitoring-grafana 3000:80 -> http://localhost:3000"
echo "Prometheus:     kubectl -n monitoring port-forward svc/monitoring-kube-prometheus-prometheus 9090:9090"
echo "Alertmanager:   kubectl -n monitoring port-forward svc/monitoring-kube-prometheus-alertmanager 9093:9093"
