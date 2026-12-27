# Builds a VMware image (OVA) of the Expense Tracker DevOps platform:
# Ubuntu Server 24.04 + k3s + the project, set up automatically on first boot.
#
# Requirements on the build machine:
#   - VMware Workstation Pro (free for personal use) or Fusion, with OVF Tool
#   - Packer >= 1.10
#
# Build (from this folder):
#   packer init .
#   packer build .
#
# Output: ./output/expense-tracker.ova

packer {
  required_version = ">= 1.10.0"
  required_plugins {
    vmware = {
      source  = "github.com/hashicorp/vmware"
      version = "~> 2.1"
    }
  }
}

# ------------------------------------------------------------------ variables

variable "vm_name" {
  type    = string
  default = "expense-tracker"
}

variable "cpus" {
  type    = number
  default = 4
}

variable "memory_mb" {
  description = "RAM for the VM. 8 GB recommended (k3s + ArgoCD + Prometheus/Grafana + app); 6 GB minimum."
  type        = number
  default     = 8192
}

variable "disk_size_mb" {
  type    = number
  default = 40960
}

variable "iso_url" {
  description = "Ubuntu Server 24.04 live ISO"
  type        = string
  default     = "https://releases.ubuntu.com/24.04/ubuntu-24.04.5-live-server-amd64.iso"
}

variable "iso_checksum" {
  description = "Checked against Ubuntu's published SHA256SUMS file"
  type        = string
  default     = "file:https://releases.ubuntu.com/24.04/SHA256SUMS"
}

variable "hardware_version" {
  description = "VMware virtual hardware version. 19 = Workstation 16.2+ / ESXi 7.0 U2+"
  type        = number
  default     = 19
}

variable "headless" {
  description = "Set to true to hide the VM console window during the build"
  type        = bool
  default     = false
}

variable "k3s_channel" {
  type    = string
  default = "stable"
}

locals {
  project_root = abspath("${path.root}/../..")
  build_user   = "devops"
  build_pass   = "devops" # forced to change at first login of every VM
}

# ------------------------------------------------------------------ source

source "vmware-iso" "expense_tracker" {
  vm_name              = var.vm_name
  guest_os_type        = "ubuntu-64"
  version              = var.hardware_version
  firmware             = "bios"
  cpus                 = var.cpus
  memory               = var.memory_mb
  disk_size            = var.disk_size_mb
  disk_type_id         = "0" # growable single file
  disk_adapter_type    = "pvscsi"
  network              = "nat"
  network_adapter_type = "vmxnet3"
  headless             = var.headless

  iso_url      = var.iso_url
  iso_checksum = var.iso_checksum

  # Serve the autoinstall config (http/user-data) to the installer
  http_directory = "${path.root}/http"
  boot_wait      = "5s"
  boot_command = [
    "<wait3s>c<wait3s>",
    "linux /casper/vmlinuz --- autoinstall ds=\"nocloud-net;seedfrom=http://{{ .HTTPIP }}:{{ .HTTPPort }}/\"",
    "<enter><wait>",
    "initrd /casper/initrd",
    "<enter><wait>",
    "boot",
    "<enter>"
  ]

  ssh_username           = local.build_user
  ssh_password           = local.build_pass
  ssh_timeout            = "60m"
  ssh_handshake_attempts = 100

  shutdown_command = "echo '${local.build_pass}' | sudo -S shutdown -P now"
  shutdown_timeout = "15m"

  output_directory = "${path.root}/output"
  format           = "ova"
  vmx_data = {
    "annotation" = "Expense Tracker DevOps platform: Ubuntu 24.04, k3s, ArgoCD, Prometheus, Grafana. First boot sets everything up (needs internet). Login: devops / devops (change forced)."
  }
}

# ------------------------------------------------------------------ build

build {
  name    = "expense-tracker"
  sources = ["source.vmware-iso.expense_tracker"]

  provisioner "shell" {
    inline = ["mkdir -p /tmp/expense-tracker"]
  }

  # Only what the VM needs: not .git, not Packer's ISO cache or build output
  provisioner "file" {
    sources = [
      "${local.project_root}/backend",
      "${local.project_root}/frontend",
      "${local.project_root}/deploy",
      "${local.project_root}/infra",
      "${local.project_root}/docker-compose.yml",
      "${local.project_root}/README.md",
    ]
    destination = "/tmp/expense-tracker/"
  }

  provisioner "shell" {
    inline = ["mkdir -p /tmp/expense-tracker/vmware"]
  }

  provisioner "file" {
    sources     = ["${local.project_root}/vmware/scripts", "${local.project_root}/vmware/README.md"]
    destination = "/tmp/expense-tracker/vmware/"
  }

  provisioner "shell" {
    execute_command = "echo '${local.build_pass}' | sudo -S env {{ .Vars }} bash '{{ .Path }}'"
    environment_vars = [
      "PROJECT_SRC=/tmp/expense-tracker",
      "ADMIN_USER=${local.build_user}",
      "K3S_CHANNEL=${var.k3s_channel}",
    ]
    inline = [
      "sed -i 's/\\r$//' /tmp/expense-tracker/vmware/scripts/*.sh", # in case Git on Windows added CRLF
      "bash /tmp/expense-tracker/vmware/scripts/provision.sh image",
    ]
  }
}
