#!/usr/bin/env bash
# Prepares an Ubuntu 24.04 machine to run the Expense Tracker platform.
#
#   provision.sh image   - called by Packer while building the VMware image.
#                          Ends by generalizing the VM (new machine-id, SSH host
#                          keys and admin password change on the first boot).
#   provision.sh manual  - called by install.sh on a VM you installed yourself.
#
# Expects the project files in $PROJECT_SRC (default /tmp/expense-tracker).
# Needs internet access. Must run as root.
set -euo pipefail

MODE="${1:-manual}"
PROJECT_SRC="${PROJECT_SRC:-/tmp/expense-tracker}"
PROJECT_DIR=/opt/expense-tracker
ADMIN_USER="${ADMIN_USER:-devops}"
K3S_CHANNEL="${K3S_CHANNEL:-stable}"
ARGOCD_VERSION="${ARGOCD_VERSION:-}" # empty = current stable release

log() { echo "==> $*"; }
die() { echo "ERROR: $*" >&2; exit 1; }

[[ $EUID -eq 0 ]] || die "run as root (sudo)"
[[ "$MODE" == "image" || "$MODE" == "manual" ]] || die "usage: provision.sh image|manual"
[[ -f "$PROJECT_SRC/deploy/argocd/application.yaml" ]] || die "project files not found in $PROJECT_SRC"

# The GitOps repo URL must point at the user's GitHub repo, or ArgoCD has nothing to sync
if grep -rq "<your-user>" "$PROJECT_SRC/deploy"; then
  die "'<your-user>' is still in deploy/. Replace it with your GitHub username first (guide, chapter 3)."
fi

export DEBIAN_FRONTEND=noninteractive

# ---------------------------------------------------------------- OS packages
log "Updating the OS and installing base packages"
apt-get update -y
apt-get -y -o Dpkg::Options::="--force-confold" upgrade
apt-get install -y --no-install-recommends \
  curl ca-certificates openssl jq git zstd open-vm-tools bash-completion

# ---------------------------------------------------------------- k3s (binary + images)
# Install k3s now but do NOT start it: the cluster must be created on the first
# boot, with the VM's real IP (it differs on every machine the OVA is imported to).
log "Resolving k3s version from the '$K3S_CHANNEL' channel"
K3S_VERSION=$(curl -sfL -o /dev/null -w '%{url_effective}' \
  "https://update.k3s.io/v1-release/channels/$K3S_CHANNEL" | sed 's#.*/##')
[[ "$K3S_VERSION" == v* ]] || die "could not resolve the k3s version"
log "Installing k3s $K3S_VERSION (not started)"
curl -sfL https://get.k3s.io | \
  INSTALL_K3S_VERSION="$K3S_VERSION" INSTALL_K3S_SKIP_ENABLE=true INSTALL_K3S_SKIP_START=true sh -

# Pre-load k3s's own system images so the first boot is faster
log "Downloading k3s air-gap images"
mkdir -p /var/lib/rancher/k3s/agent/images
curl -sfL -o /var/lib/rancher/k3s/agent/images/k3s-airgap-images-amd64.tar.zst \
  "https://github.com/k3s-io/k3s/releases/download/${K3S_VERSION//+/%2B}/k3s-airgap-images-amd64.tar.zst"

# ---------------------------------------------------------------- project files
mkdir -p "$PROJECT_DIR"
if [[ "$(realpath "$PROJECT_SRC")" != "$(realpath "$PROJECT_DIR")" ]]; then
  log "Copying the project to $PROJECT_DIR"
  cp -a "$PROJECT_SRC"/. "$PROJECT_DIR"/
fi
chmod +x "$PROJECT_DIR"/vmware/scripts/*.sh "$PROJECT_DIR"/deploy/argocd/*.sh 2>/dev/null || true

# Cache a pinned ArgoCD manifest, so every VM from this image runs the same version
if [[ -z "$ARGOCD_VERSION" ]]; then
  ARGOCD_VERSION="v$(curl -sfL https://raw.githubusercontent.com/argoproj/argo-cd/stable/VERSION | tr -d '[:space:]')"
fi
log "Caching the ArgoCD $ARGOCD_VERSION install manifest"
mkdir -p "$PROJECT_DIR/vendor"
curl -sfL -o "$PROJECT_DIR/vendor/argocd-install.yaml" \
  "https://raw.githubusercontent.com/argoproj/argo-cd/$ARGOCD_VERSION/manifests/install.yaml"
grep -q "kind: Deployment" "$PROJECT_DIR/vendor/argocd-install.yaml" || die "ArgoCD manifest download failed"

cat > "$PROJECT_DIR/vendor/VERSIONS" <<EOF
k3s     $K3S_VERSION
argocd  $ARGOCD_VERSION
built   $(date -u '+%Y-%m-%d %H:%M UTC')
EOF

# ---------------------------------------------------------------- first-boot service
log "Installing the first-boot service"
cat > /etc/systemd/system/expense-tracker-firstboot.service <<EOF
[Unit]
Description=Expense Tracker - one-time platform setup (k3s, ArgoCD, monitoring, app)
Wants=network-online.target
After=network-online.target
ConditionPathExists=!/var/lib/expense-tracker/firstboot.done
# Keep retrying (e.g. until the VM gets internet access)
StartLimitIntervalSec=0

[Service]
Type=oneshot
Environment=ADMIN_USER=$ADMIN_USER
ExecStart=$PROJECT_DIR/vmware/scripts/firstboot.sh
Restart=on-failure
RestartSec=30
TimeoutStartSec=0

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable expense-tracker-firstboot.service

# ---------------------------------------------------------------- login screen + MOTD
log "Installing the login banner"
install -m 755 "$PROJECT_DIR/vmware/scripts/motd.sh" /etc/update-motd.d/90-expense-tracker
cat > /etc/issue <<'EOF'
Expense Tracker DevOps VM - Ubuntu 24.04 (\l)

  VM IP:         \4
  App:           http://\4/
  ArgoCD:        https://\4:30443
  Grafana:       http://\4:30300

  First boot sets everything up (about 10-15 min, needs internet).
  Progress:      sudo journalctl -u expense-tracker-firstboot -f
  Passwords:     ~/credentials.txt (after setup finishes)

EOF

# Convenience for the admin user: kubectl completion and alias
cat > /etc/profile.d/expense-tracker.sh <<'EOF'
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml
alias k=kubectl
source <(kubectl completion bash 2>/dev/null) 2>/dev/null || true
complete -o default -F __start_kubectl k 2>/dev/null || true
EOF

# ---------------------------------------------------------------- generalize (image only)
if [[ "$MODE" == "image" ]]; then
  log "Generalizing the image"

  # Network: DHCP on any wired NIC. The installer's config is tied to the NIC name
  # seen at build time (e.g. ens33), which can differ after import (e.g. ens192 on ESXi).
  rm -f /etc/netplan/*.yaml
  cat > /etc/netplan/01-dhcp.yaml <<'EOF'
network:
  version: 2
  ethernets:
    wired:
      match:
        name: "en*"
      dhcp4: true
EOF
  chmod 600 /etc/netplan/01-dhcp.yaml
  # The OS is already configured; stop cloud-init from re-running the installer's config
  touch /etc/cloud/cloud-init.disabled

  # On the first boot of each VM made from the image: new SSH host keys, and the
  # admin must choose a new password at first login. (Doing the password expiry
  # now would break Packer's own sudo shutdown at the end of the build.)
  touch /var/lib/expense-tracker-generalize
  cat > /etc/systemd/system/expense-tracker-generalize.service <<EOF
[Unit]
Description=Per-VM identity: new SSH host keys, expire the default admin password
Before=ssh.service ssh.socket
ConditionPathExists=/var/lib/expense-tracker-generalize

[Service]
Type=oneshot
ExecStart=/usr/bin/ssh-keygen -A
ExecStart=/usr/bin/passwd --expire $ADMIN_USER
ExecStart=/usr/bin/rm -f /var/lib/expense-tracker-generalize

[Install]
WantedBy=multi-user.target
EOF
  systemctl enable expense-tracker-generalize.service
  rm -f /etc/ssh/ssh_host_*

  # Drop the build-time passwordless sudo (Packer's shutdown uses sudo -S with the password)
  rm -f "/etc/sudoers.d/$ADMIN_USER"

  # Clean caches, logs and identity so each clone is unique
  apt-get -y autoremove --purge
  apt-get clean
  rm -rf /var/lib/apt/lists/* "$PROJECT_SRC"
  cloud-init clean --logs 2>/dev/null || true
  journalctl --rotate >/dev/null 2>&1 || true
  journalctl --vacuum-time=1s >/dev/null 2>&1 || true
  truncate -s 0 /etc/machine-id
  rm -f /var/lib/dbus/machine-id && ln -s /etc/machine-id /var/lib/dbus/machine-id
  # Zero free space so the exported disk compresses well
  dd if=/dev/zero of=/zero.fill bs=1M status=none 2>/dev/null || true
  rm -f /zero.fill
  sync
fi

log "Provisioning finished ($MODE)."
cat "$PROJECT_DIR/vendor/VERSIONS"
