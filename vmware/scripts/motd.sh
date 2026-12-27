#!/bin/sh
# Shown on every SSH / console login (installed to /etc/update-motd.d/90-expense-tracker)
IP=$(hostname -I 2>/dev/null | awk '{print $1}')
STATUS=$(cat /var/lib/expense-tracker/status 2>/dev/null || echo "not started")

echo
echo "  Expense Tracker DevOps VM"
echo "  -------------------------"
if [ "$STATUS" = "ready" ]; then
  echo "  Status:        ready"
  echo "  App:           http://$IP/"
  echo "  ArgoCD:        https://$IP:30443   (user: admin)"
  echo "  Grafana:       http://$IP:30300    (user: admin)"
  echo "  Prometheus:    http://$IP:30090"
  echo "  Alertmanager:  http://$IP:30903"
  echo "  Passwords:     cat ~/credentials.txt"
else
  echo "  Status:        first-boot setup in progress - $STATUS"
  echo "  Follow it:     sudo journalctl -u expense-tracker-firstboot -f"
fi
echo
