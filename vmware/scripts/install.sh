#!/usr/bin/env bash
# Manual alternative to the Packer image: run on a fresh Ubuntu Server 24.04 VM
# that you installed yourself in VMware.
#
#   git clone https://github.com/galzafrani-wq/expense-tracker.git
#   cd expense-tracker
#   sudo ./vmware/scripts/install.sh
#
# It provisions the machine and then runs the same first-boot setup as the image.
set -euo pipefail

[[ $EUID -eq 0 ]] || { echo "Run with sudo: sudo $0" >&2; exit 1; }

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_SRC="$(cd "$SCRIPT_DIR/../.." && pwd)"
ADMIN_USER="${SUDO_USER:-$(logname 2>/dev/null || echo root)}"

PROJECT_SRC="$PROJECT_SRC" ADMIN_USER="$ADMIN_USER" "$SCRIPT_DIR/provision.sh" manual

echo
echo "==> Starting the platform setup (about 10-15 minutes)..."
ADMIN_USER="$ADMIN_USER" /opt/expense-tracker/vmware/scripts/firstboot.sh
