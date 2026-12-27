#!/usr/bin/env bash
# Opens a private tunnel to the cluster's Kubernetes API through AWS Systems Manager
# (no SSH, no open ports, every session audited), and writes a kubeconfig for it.
#
# Requirements: AWS CLI signed in (aws login --profile expense-tracker),
#               the Session Manager plugin, terraform, jq.
# Usage (from infra/aws-ha, keep it running in its own terminal):
#   AWS_PROFILE=expense-tracker ./scripts/k8s-tunnel.sh
# Then, in another terminal:
#   export KUBECONFIG=~/.kube/expense-tracker-ha.yaml && kubectl get nodes
set -euo pipefail

cd "$(dirname "$0")/.."
REGION=$(terraform output -raw region)
LOCAL_PORT="${LOCAL_PORT:-6443}"
KUBECONFIG_OUT="${KUBECONFIG_OUT:-$HOME/.kube/expense-tracker-ha.yaml}"

# Use the first node that SSM reports as online (any node works: all run the API)
NODE=""
for id in $(terraform output -json node_instance_ids | jq -r '.[]'); do
  ping=$(aws ssm describe-instance-information --region "$REGION" \
    --filters "Key=InstanceIds,Values=$id" --query 'InstanceInformationList[0].PingStatus' --output text 2>/dev/null || true)
  if [[ "$ping" == "Online" ]]; then NODE="$id"; break; fi
done
[[ -n "$NODE" ]] || { echo "No node is online in Systems Manager yet. Wait a few minutes after 'terraform apply'." >&2; exit 1; }
echo "==> Using node $NODE"

echo "==> Fetching the kubeconfig through Systems Manager"
CMD_ID=$(aws ssm send-command --region "$REGION" --instance-ids "$NODE" \
  --document-name AWS-RunShellScript --comment "read k3s kubeconfig" \
  --parameters 'commands=["cat /etc/rancher/k3s/k3s.yaml"]' \
  --query Command.CommandId --output text)
for _ in $(seq 1 30); do
  STATUS=$(aws ssm get-command-invocation --region "$REGION" --command-id "$CMD_ID" \
    --instance-id "$NODE" --query Status --output text 2>/dev/null || echo Pending)
  [[ "$STATUS" == "Success" ]] && break
  [[ "$STATUS" == "Failed" || "$STATUS" == "Cancelled" ]] && { echo "Reading the kubeconfig failed ($STATUS)" >&2; exit 1; }
  sleep 2
done
mkdir -p "$(dirname "$KUBECONFIG_OUT")"
aws ssm get-command-invocation --region "$REGION" --command-id "$CMD_ID" --instance-id "$NODE" \
  --query StandardOutputContent --output text \
  | sed "s#https://127.0.0.1:6443#https://127.0.0.1:${LOCAL_PORT}#" > "$KUBECONFIG_OUT"
chmod 600 "$KUBECONFIG_OUT"
echo "==> Kubeconfig written to $KUBECONFIG_OUT"

echo "==> Opening the tunnel on localhost:$LOCAL_PORT (Ctrl+C to close)"
aws ssm start-session --region "$REGION" --target "$NODE" \
  --document-name AWS-StartPortForwardingSession \
  --parameters "portNumber=6443,localPortNumber=$LOCAL_PORT"
