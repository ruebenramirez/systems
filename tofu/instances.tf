resource "incus_instance" "vm" {
  for_each = local.vms

  name     = each.key
  type     = "virtual-machine"
  image    = incus_image.vm[each.key].fingerprint
  profiles = [incus_profile.vm_base.name]
  running  = true

  config = {
    "limits.cpu"    = tostring(each.value.vcpus)
    "limits.memory" = each.value.memory
  }

  # Root disk size must be declared per-VM: the provider replaces the
  # instance's device set on update, so an undeclared root drops any
  # out-of-band `incus config device override` size. Never set size on the
  # vm-base profile — it would resize every VM.
  device {
    name = "root"
    type = "disk"

    properties = {
      pool = local.pool
      path = "/"
      size = each.value.disk_size
    }
  }

  device {
    name = "eth0"
    type = "nic"

    properties = {
      nictype = "bridged"
      parent  = local.bridge
      hwaddr  = each.value.mac
    }
  }

  # Guard against accidental replacement from image/config churn.
  lifecycle {
    prevent_destroy = true
  }

  depends_on = [incus_storage_pool.local, incus_profile.vm_base]
}