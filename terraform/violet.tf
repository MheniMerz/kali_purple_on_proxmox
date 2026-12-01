variable "opencti" {
  description = "Optional dedicated Kali Violet VM for OpenCTI. Its management NIC uses DHCP."
  type        = object({ vm_id = number })
  default     = null

  validation {
    condition     = var.opencti == null ? true : var.opencti.vm_id >= 100 && var.opencti.vm_id <= 999999999 && floor(var.opencti.vm_id) == var.opencti.vm_id
    error_message = "Use a free integer Proxmox VM ID for OpenCTI."
  }
}

variable "greenbone" {
  description = "Optional dedicated Kali Violet VM for Greenbone. Attach its discovery NIC to an isolated bridge."
  type = object({
    vm_id            = number
    discovery_bridge = string
    discovery_cidr   = string
  })
  default = null

  validation {
    condition = var.greenbone == null ? true : (
      var.greenbone.vm_id >= 100 && var.greenbone.vm_id <= 999999999 &&
      floor(var.greenbone.vm_id) == var.greenbone.vm_id &&
      trimspace(var.greenbone.discovery_bridge) != "" &&
      can(cidrnetmask(var.greenbone.discovery_cidr))
    )
    error_message = "Use a free integer Proxmox VM ID, an isolated bridge, and an IPv4 host CIDR for Greenbone."
  }
}

locals {
  violet_guests = merge(
    var.opencti == null ? {} : {
      opencti = {
        id               = var.opencti.vm_id
        cores            = 8
        memory_mb        = 24576
        disk             = "120G"
        discovery_bridge = null
        discovery_cidr   = null
      }
    },
    var.greenbone == null ? {} : {
      greenbone = {
        id               = var.greenbone.vm_id
        cores            = 4
        memory_mb        = 8192
        disk             = "80G"
        discovery_bridge = var.greenbone.discovery_bridge
        discovery_cidr   = var.greenbone.discovery_cidr
      }
    }
  )

  violet_ids = concat(
    [var.soc_vm_id, var.client_vm_id],
    var.opnsense == null ? [] : [var.opnsense.vm_id],
    var.eminence == null ? [] : [var.eminence.vm_id],
    [for guest in values(local.violet_guests) : guest.id],
  )
}

resource "proxmox_vm_qemu" "violet" {
  for_each = local.violet_guests

  name                   = join("-", compact([var.name_prefix, "kali-violet-${each.key}"]))
  description            = "Kali Purple lab managed ${each.key} service"
  vmid                   = each.value.id
  target_node            = var.proxmox_node
  pool                   = var.proxmox_pool
  clone                  = var.vm_template
  full_clone             = true
  force_create           = false
  define_connection_info = false
  agent                  = 1
  power_state            = "running"
  start_at_node_boot     = true
  skip_ipv6              = true
  bios                   = "seabios"
  scsihw                 = "virtio-scsi-single"
  boot                   = "order=scsi0"
  memory                 = each.value.memory_mb

  startup_shutdown {
    order            = -1
    shutdown_timeout = -1
    startup_delay    = -1
  }

  cpu {
    cores = each.value.cores
  }

  disks {
    scsi {
      scsi0 {
        disk {
          size    = each.value.disk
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

  dynamic "network" {
    for_each = each.value.discovery_bridge == null ? [] : [each.value.discovery_bridge]
    content {
      id       = 1
      model    = "virtio"
      bridge   = network.value
      firewall = true
    }
  }

  os_type   = "cloud-init"
  ciuser    = var.vm_user
  sshkeys   = trimspace(var.vm_ssh_public_key)
  ipconfig0 = "ip=dhcp"
  ipconfig1 = each.value.discovery_cidr == null ? null : "ip=${each.value.discovery_cidr}"

  lifecycle {
    precondition {
      condition     = length(distinct(local.violet_ids)) == length(local.violet_ids)
      error_message = "Each Kali Violet service needs a VM ID distinct from the other lab guests."
    }

    precondition {
      condition = each.value.discovery_bridge == null ? true : (
        each.value.discovery_bridge != var.management_bridge &&
        (var.eminence == null ? true : each.value.discovery_bridge != var.eminence.capture_bridge)
      )
      error_message = "Greenbone discovery must use an isolated lab bridge distinct from management and the capture mirror."
    }

    precondition {
      condition = each.value.discovery_cidr == null ? true : (
        !contains([cidrhost(each.value.discovery_cidr, 0), cidrhost(each.value.discovery_cidr, -1)], split("/", each.value.discovery_cidr)[0]) &&
        cidrhost("${cidrhost(each.value.discovery_cidr, 0)}/${local.management_prefix}", 0) != local.management_network &&
        cidrhost("${local.management_network}/${split("/", each.value.discovery_cidr)[1]}", 0) != cidrhost(each.value.discovery_cidr, 0)
      )
      error_message = "Greenbone discovery requires a usable address in a subnet separate from management."
    }
  }
}

output "violet_guests" {
  description = "Proxmox IDs and managed SSH user for the independently selectable Kali Violet guests."
  value = {
    for service, vm in proxmox_vm_qemu.violet : service => {
      name           = vm.name
      vmid           = vm.vmid
      node           = var.proxmox_node
      ssh_user       = var.vm_user
      discovery_cidr = local.violet_guests[service].discovery_cidr
    }
  }
}
