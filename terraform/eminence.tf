variable "eminence" {
  description = "Optional dedicated Malcolm VM. Management uses DHCP, and the capture bridge is isolated."
  type = object({
    vm_id          = number
    capture_bridge = string
  })
  default = null

  validation {
    condition = var.eminence == null ? true : (
      var.eminence.vm_id >= 100 && var.eminence.vm_id <= 999999999 &&
      floor(var.eminence.vm_id) == var.eminence.vm_id &&
      trimspace(var.eminence.capture_bridge) != ""
    )
    error_message = "Reserve a free Proxmox VM ID and specify a dedicated capture bridge."
  }
}

resource "proxmox_vm_qemu" "eminence" {
  count = var.eminence == null ? 0 : 1

  name        = join("-", compact([var.name_prefix, "kali-eminence"]))
  description = "Malcolm network traffic analysis for the isolated Kali Purple lab"
  vmid        = var.eminence.vm_id
  target_node = var.proxmox_node
  pool        = var.proxmox_pool
  clone       = var.vm_template
  full_clone  = true

  force_create           = false
  define_connection_info = false
  agent                  = 1
  power_state            = "running"
  start_at_node_boot     = true
  skip_ipv6              = true
  bios                   = "seabios"
  scsihw                 = "virtio-scsi-single"
  boot                   = "order=scsi0"
  memory                 = 32768

  startup_shutdown {
    order            = -1
    shutdown_timeout = -1
    startup_delay    = -1
  }

  cpu {
    cores = 8
  }

  disks {
    scsi {
      scsi0 {
        disk {
          size    = "160G"
          storage = var.proxmox_storage
        }
      }
    }
    ide {
      ide2 {
        cloudinit {
          storage = var.proxmox_storage
        }
      }
    }
  }

  serial {
    id   = 0
    type = "socket"
  }

  vga {
    type = "serial0"
  }

  network {
    id       = 0
    model    = "virtio"
    bridge   = var.management_bridge
    firewall = true
  }

  network {
    id     = 1
    model  = "virtio"
    bridge = var.eminence.capture_bridge
  }

  os_type   = "cloud-init"
  ciuser    = var.vm_user
  sshkeys   = trimspace(var.vm_ssh_public_key)
  ipconfig0 = "ip=dhcp"

  lifecycle {
    precondition {
      condition     = var.opnsense != null
      error_message = "Enable the routed OPNsense lab before adding Eminence."
    }

    precondition {
      condition     = var.opnsense == null ? true : !contains([var.soc_vm_id, var.client_vm_id, var.opnsense.vm_id], var.eminence.vm_id)
      error_message = "Reserve an Eminence VM ID separate from the routed lab VMs."
    }

    precondition {
      condition     = var.opnsense == null ? true : !contains([var.management_bridge, var.lab_bridge, var.opnsense.soc_bridge], var.eminence.capture_bridge)
      error_message = "Use a capture bridge separate from management and both telemetry bridges."
    }
  }
}

output "eminence_capture" {
  description = "Proxmox attachment details for the isolated client-side capture."
  value = var.eminence == null ? null : {
    vmid           = proxmox_vm_qemu.eminence[0].vmid
    source_vm_id   = var.opnsense.vm_id
    source_nic     = 0
    capture_bridge = var.eminence.capture_bridge
    capture_nic    = 1
  }
}
