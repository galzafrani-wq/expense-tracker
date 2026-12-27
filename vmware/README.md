# Run the platform on VMware

An alternative to the AWS + Terraform environment: the whole platform runs in a single
local VM (Ubuntu 24.04 + k3s). **Only the server changes.** CI stays on GitHub Actions,
images stay on GHCR, and ArgoCD still deploys from your GitHub repo (GitOps).
The VM therefore needs internet access.

```
GitHub (code + values.yaml) ──► GitHub Actions ──► GHCR (images)
        ▲                                              │
        │ ArgoCD syncs                                 │ pulled by k3s
        │                                              ▼
┌───────┴──────── VMware VM (Ubuntu 24.04) ───────────────────────┐
│ k3s · ArgoCD · Prometheus · Grafana · Alertmanager · the app     │
│ App :80 · ArgoCD :30443 · Grafana :30300 · Prom :30090 · AM :30903│
└──────────────────────────────────────────────────────────────────┘
```

Two ways to get the VM:

| | **A. Build an OVA with Packer** (recommended) | **B. Manual install** |
|---|---|---|
| What you do | Run `packer build` once | Install Ubuntu yourself, run one script |
| Result | A reusable `expense-tracker.ova` you can import anywhere | One configured VM |
| Shows in the project | *Image as code* (Packer) | Simple scripted setup |

## Before you start (both paths)

1. Your repo is on GitHub, `<your-user>` is replaced everywhere (`grep -r "<your-user>" .` returns nothing), and the CI is green.
2. The two GHCR packages (`backend`, `frontend`) are **public**.
3. Host machine: 4 free CPU cores, 8 GB RAM for the VM (6 GB minimum), ~50 GB free disk, internet.

## A. Build the OVA with Packer

### Install the tools (Windows, PowerShell)

1. **VMware Workstation Pro** (free for personal use, download from the Broadcom support portal).
2. **Packer**: `winget install Hashicorp.Packer`
3. **OVF Tool on the PATH.** It ships with Workstation in its install folder, usually
   `C:\Program Files (x86)\VMware\VMware Workstation\OVFTool` (newer versions may use
   `C:\Program Files\VMware\...`). Add that folder to the PATH, open a new terminal, and check:
   `ovftool --version`

On macOS use VMware Fusion, `brew install packer`, and add Fusion's `ovftool` folder to the PATH.

### Build

```powershell
cd expense-tracker\vmware\packer
packer init .
packer build .
```

What happens (about 30–60 minutes, mostly downloads):

1. Packer downloads the Ubuntu 24.04.5 ISO (~3.8 GB, cached for next time) and verifies its checksum.
2. It creates a VM, types the boot command, and Ubuntu installs itself unattended from `http/user-data`.
3. It uploads the project and runs `scripts/provision.sh image`: OS updates, k3s (installed, not started),
   k3s system images, a pinned ArgoCD manifest, the first-boot service, and the login banner.
4. It generalizes the VM (new SSH keys and machine-id per clone) and exports
   **`vmware/packer/output/expense-tracker.ova`**.

> **Windows Firewall:** when Packer starts, allow it on *private networks*. The installer
> fetches its config from a small web server that Packer runs on your machine.

Options (pass with `-var`, e.g. `packer build -var memory_mb=6144 .`):
`cpus` (4), `memory_mb` (8192), `disk_size_mb` (40960), `headless` (false),
`hardware_version` (19 = Workstation 16.2+ / ESXi 7.0 U2+), `k3s_channel` (stable).

### Import and run

- **Workstation / Player:** *File → Open* → `expense-tracker.ova` → Import.
- **ESXi / vSphere:** *Create / Register VM → Deploy a virtual machine from an OVF or OVA file*.
- Network: **NAT** (only your computer can reach the VM) or **Bridged** (others on your LAN can too).
  Don't put the VM on a public network: the UIs are exposed on NodePorts for lab convenience.

### First boot

1. Power on. The console login screen shows the VM's IP and URLs.
2. Log in as `devops` / `devops`. You must choose a new password right away.
3. Setup runs automatically (**10–15 minutes**): k3s, ArgoCD, monitoring, then the app. Follow it with:
   ```bash
   sudo journalctl -u expense-tracker-firstboot -f
   ```
4. When it finishes, log in again (or run `cat ~/credentials.txt`) to see every URL and password.

## B. Manual install

1. Create a VM in VMware (4 CPU, 8 GB RAM, 40 GB disk) and install **Ubuntu Server 24.04**
   from the ISO. Tick *Install OpenSSH server*.
2. On the VM:
   ```bash
   git clone https://github.com/galzafrani-wq/expense-tracker.git
   cd expense-tracker
   sudo ./vmware/scripts/install.sh
   ```
   It runs the same provisioning and first-boot setup as the image, and prints the URLs and passwords at the end.

## Using the VM

| What | Where |
|------|-------|
| App | `http://<VM-IP>/` |
| ArgoCD | `https://<VM-IP>:30443` (self-signed certificate, so accept the warning). User `admin` |
| Grafana | `http://<VM-IP>:30300`. User `admin`, dashboard **Expense Tracker** |
| Prometheus | `http://<VM-IP>:30090` |
| Alertmanager | `http://<VM-IP>:30903` |
| Passwords | `~/credentials.txt` on the VM |
| kubectl | Works on the VM directly (`k` is an alias) |

**Differences from the AWS setup** (both are VMware-only overrides applied by `firstboot.sh`,
not changes in Git):
- The Ingress has no host, so the app answers on the VM's IP whatever `ingress.host` is in `values.yaml`.
- The UIs use NodePorts instead of `kubectl port-forward`.

Everything else, including the GitOps flow (push → CI → ArgoCD sync) and the alert demo,
works exactly as in the main guide. Run the demo commands on the VM, from `/opt/expense-tracker`.

## Troubleshooting

| Symptom | Fix |
|---------|-----|
| Packer stuck on *Waiting for SSH* for more than 30 minutes | Look at the VM console. If the Ubuntu installer is asking questions, it never got the autoinstall config: allow Packer through the firewall and rebuild. |
| `ovftool not found` at the end of the build | Add the OVFTool folder to the PATH (see above), open a new terminal and rebuild. |
| Build fails: `'<your-user>' is still in deploy/` | Replace it with your GitHub username (main guide, chapter 3). |
| First boot loops on *no internet access yet* | Check the VM's network adapter (NAT/Bridged, connected). Setup continues by itself once it is online. |
| Pods stuck in `ImagePullBackOff` | The GHCR packages are still private. |
| The VM's IP changed | The app, ArgoCD and Grafana keep working on the new IP (`hostname -I`). Only remote `kubectl` from your computer needs the new IP in its kubeconfig. |
| Not enough memory, pods `Pending` / `OOMKilled` | Give the VM 8 GB RAM. |
| Re-run the setup from scratch | `sudo /usr/local/bin/k3s-uninstall.sh; sudo rm -f /var/lib/expense-tracker/firstboot.done; sudo /opt/expense-tracker/vmware/scripts/install.sh` |

Logs: `/var/log/expense-tracker-firstboot.log`. Versions baked into the image: `/opt/expense-tracker/vendor/VERSIONS`.
