#!/usr/bin/env bash
# Runs once, on the first boot of a VM created from the image (systemd unit:
# expense-tracker-firstboot.service). It is idempotent: if anything fails
# (for example no internet yet), systemd retries it every 30 seconds.
#
# What it does:
#   1. waits for internet access (GitHub hosts the GitOps repo and the images)
#   2. starts k3s with a certificate that is valid for this VM's IP
#   3. installs ArgoCD, creates the secrets, registers monitoring + the app
#   4. exposes the UIs on NodePorts (the VM lives on a private VMware network)
#   5. writes the credentials and marks itself as done
set -euo pipefail

PROJECT_DIR=/opt/expense-tracker
STATE_DIR=/var/lib/expense-tracker
LOG=/var/log/expense-tracker-firstboot.log
DONE_MARKER="$STATE_DIR/firstboot.done"
ADMIN_USER="${ADMIN_USER:-devops}"
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml
export PATH="/usr/local/bin:$PATH"

# NodePorts for the web UIs (range 30000-32767)
ARGOCD_PORT=30443
GRAFANA_PORT=30300
PROMETHEUS_PORT=30090
ALERTMANAGER_PORT=30903

mkdir -p "$STATE_DIR"
exec > >(tee -a "$LOG") 2>&1

status() { echo "$*" > "$STATE_DIR/status"; echo "==> [$(date '+%H:%M:%S')] $*"; }
random_password() { openssl rand -base64 24 | tr -d '/+='; }

if [[ -f "$DONE_MARKER" ]]; then
  echo "First boot already completed. Nothing to do."
  exit 0
fi

# ---------------------------------------------------------------- 1. network
status "waiting for an IP address and internet access"
until IP=$(hostname -I 2>/dev/null | awk '{print $1}') && [[ -n "$IP" ]]; do sleep 3; done
until curl -sfI --max-time 10 https://github.com >/dev/null; do
  echo "    no internet access yet (VM IP: $IP), retrying in 10s..."
  sleep 10
done
echo "    VM IP: $IP"

# ---------------------------------------------------------------- 2. k3s
status "starting k3s"
mkdir -p /etc/rancher/k3s
cat > /etc/rancher/k3s/config.yaml <<EOF
# Written by firstboot.sh. tls-san makes the API certificate valid for this VM's IP,
# so kubectl can be used from the host machine as well.
write-kubeconfig-mode: "0644"
tls-san:
  - "$IP"
  - "$(hostname)"
EOF
systemctl enable --now k3s

until grep -q " Ready" <<<"$(kubectl get nodes 2>/dev/null)"; do sleep 5; done
kubectl wait --for=condition=Available deployment/coredns -n kube-system --timeout=300s

# ---------------------------------------------------------------- 3. ArgoCD
status "installing ArgoCD"
kubectl create namespace argocd --dry-run=client -o yaml | kubectl apply -f -
kubectl apply -n argocd --server-side --force-conflicts -f "$PROJECT_DIR/vendor/argocd-install.yaml"
kubectl -n argocd rollout status deploy/argocd-server --timeout=600s

# Reach the ArgoCD UI from the host: https://<VM-IP>:30443
kubectl -n argocd patch svc argocd-server \
  -p "{\"spec\":{\"type\":\"NodePort\",\"ports\":[{\"port\":443,\"nodePort\":$ARGOCD_PORT}]}}"

# ---------------------------------------------------------------- secrets
status "creating secrets"
for ns in expense-tracker monitoring; do
  kubectl create namespace "$ns" --dry-run=client -o yaml | kubectl apply -f -
done
kubectl -n expense-tracker get secret expense-tracker-db >/dev/null 2>&1 ||
  kubectl -n expense-tracker create secret generic expense-tracker-db \
    --from-literal=password="$(random_password)"
kubectl -n monitoring get secret grafana-admin >/dev/null 2>&1 ||
  kubectl -n monitoring create secret generic grafana-admin \
    --from-literal=admin-user=admin --from-literal=admin-password="$(random_password)"

# ---------------------------------------------------------------- monitoring
status "registering the monitoring stack"
kubectl apply -f "$PROJECT_DIR/deploy/argocd/monitoring.yaml"
# VMware-only override: expose the UIs on NodePorts instead of port-forward.
# Merge-patching the Application (not the Service) keeps ArgoCD's selfHeal happy.
kubectl -n argocd patch application monitoring --type merge -p "$(cat <<EOF
{"spec":{"source":{"helm":{"valuesObject":{
  "grafana":      {"service": {"type": "NodePort", "nodePort": $GRAFANA_PORT}},
  "prometheus":   {"service": {"type": "NodePort", "nodePort": $PROMETHEUS_PORT}},
  "alertmanager": {"service": {"type": "NodePort", "nodePort": $ALERTMANAGER_PORT}}
}}}}}
EOF
)"

status "waiting for the Prometheus Operator CRDs"
until kubectl get crd servicemonitors.monitoring.coreos.com prometheusrules.monitoring.coreos.com >/dev/null 2>&1; do
  sleep 5
done

# ---------------------------------------------------------------- application
status "registering the application"
kubectl apply -f "$PROJECT_DIR/deploy/argocd/application.yaml"
# VMware-only override: no host on the Ingress, so the app answers on http://<VM-IP>/
# whatever ingress.host is set to in Git (e.g. an AWS nip.io name).
kubectl -n argocd patch application expense-tracker --type merge \
  -p '{"spec":{"source":{"helm":{"valuesObject":{"ingress":{"host":""}}}}}}'

status "waiting for the application to become healthy (pulling images can take a few minutes)"
for _ in $(seq 1 120); do
  health=$(kubectl -n argocd get application expense-tracker -o jsonpath='{.status.health.status}' 2>/dev/null || true)
  [[ "$health" == "Healthy" ]] && break
  sleep 10
done
echo "    expense-tracker health: ${health:-unknown}"

# ---------------------------------------------------------------- credentials
status "writing credentials"
ARGOCD_PASS=$(kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d)
GRAFANA_PASS=$(kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d)

CREDS=/root/expense-tracker-credentials.txt
cat > "$CREDS" <<EOF
Expense Tracker VM - generated on $(date '+%Y-%m-%d %H:%M')
(The URLs use the IP at first boot. If the IP changes, run: hostname -I)

App           http://$IP/
ArgoCD        https://$IP:$ARGOCD_PORT      user: admin   password: $ARGOCD_PASS
Grafana       http://$IP:$GRAFANA_PORT       user: admin   password: $GRAFANA_PASS
Prometheus    http://$IP:$PROMETHEUS_PORT
Alertmanager  http://$IP:$ALERTMANAGER_PORT

kubectl on the VM works out of the box. To use it from your own computer:
  scp $ADMIN_USER@$IP:/etc/rancher/k3s/k3s.yaml ~/.kube/expense-tracker-vm.yaml
  sed -i 's/127.0.0.1/$IP/' ~/.kube/expense-tracker-vm.yaml
  export KUBECONFIG=~/.kube/expense-tracker-vm.yaml
EOF
chmod 600 "$CREDS"
if id "$ADMIN_USER" >/dev/null 2>&1; then
  install -m 600 -o "$ADMIN_USER" -g "$ADMIN_USER" "$CREDS" "/home/$ADMIN_USER/credentials.txt"
fi

touch "$DONE_MARKER"
status "ready"
cat "$CREDS"
systemctl disable expense-tracker-firstboot.service >/dev/null 2>&1 || true
