terraform {
  required_version = ">= 1.10, < 2.0"
  required_providers {
    digitalocean = {
      source  = "digitalocean/digitalocean"
      version = "2.111.0"
    }
  }
  backend "s3" {
    # The bucket and the installation-specific key come from -backend-config.
    region                      = "us-east-1"
    endpoints                   = { s3 = "https://ams3.digitaloceanspaces.com" }
    use_lockfile                = true
    skip_credentials_validation = true
    skip_requesting_account_id  = true
    skip_metadata_api_check     = true
    skip_region_validation      = true
    skip_s3_checksum            = true
  }
}

locals {
  name       = "aethyrtrap-${var.installation_id}"
  admin_port = 22222

  bootstrap_files = sort(tolist(setunion(
    fileset("${path.module}/..", "stack/**"),
    toset(["compose.yaml", "compose.sensor.yaml", "compose.spaces.yaml", "compose.gateway.yaml", "compose.remote-sensor.yaml", "scripts/bootstrap.sh", "scripts/pilot-guard.sh", "scripts/host-check.sh", "scripts/quarantine.sh", "scripts/synthetic-check.sh"])
  )))

  cloud_init = "#cloud-config\n${yamlencode({
    disable_root    = true
    ssh_pwauth      = false
    package_update  = true
    package_upgrade = true
    packages        = ["ufw", "python3"]
    users = [{
      name                = "honeypotadmin"
      groups              = ["sudo"]
      shell               = "/bin/bash"
      sudo                = ["ALL=(ALL) NOPASSWD:ALL"]
      lock_passwd         = true
      ssh_authorized_keys = var.owner_public_keys
    }]
    write_files = concat([{
      path        = "/etc/ssh/sshd_config.d/00-honeypot.conf"
      permissions = "0644"
      content     = "Port ${local.admin_port}\nAddressFamily inet\nPermitRootLogin no\nPubkeyAuthentication yes\nAuthenticationMethods publickey\nPasswordAuthentication no\nKbdInteractiveAuthentication no\nAllowUsers honeypotadmin\nAllowTcpForwarding local\nPermitOpen 127.0.0.1:3000\n"
      }], [
      for relative_path in local.bootstrap_files : {
        path        = "/opt/aethyrtrap/${relative_path}"
        permissions = startswith(relative_path, "scripts/") ? "0755" : "0644"
        # Compression keeps new Droplets below the provider's user-data limit.
        encoding = "gz+b64"
        content  = base64gzip(file("${path.module}/../${relative_path}"))
      }
    ])
    runcmd = [
      ["ufw", "default", "deny", "incoming"],
      # Match IPv4 only. Source admission is enforced by the attached cloud firewall.
      ["ufw", "allow", "in", "proto", "tcp", "from", "0.0.0.0/0", "to", "any", "port", tostring(local.admin_port)],
      ["ufw", "--force", "enable"],
      ["/usr/sbin/sshd", "-t"],
      ["systemctl", "disable", "--now", "ssh.socket"],
      ["systemctl", "enable", "--now", "ssh.service"],
      ["systemctl", "restart", "ssh.service"],
      ["/bin/bash", "/opt/aethyrtrap/scripts/bootstrap.sh", "--stage"]
    ]
  })}"
}

# DigitalOcean assigns a free range, so installations in one account do not collide.
resource "digitalocean_vpc" "pilot" {
  name   = local.name
  region = var.region
}

resource "digitalocean_tag" "pilot" {
  name = local.name
}

resource "digitalocean_firewall" "pilot" {
  name = local.name
  tags = [digitalocean_tag.pilot.id]

  # Terraform owns sensor ingress. Temporary management rules are console drift.
  dynamic "inbound_rule" {
    for_each = var.public_sensor_ports
    content {
      protocol         = "tcp"
      port_range       = inbound_rule.value
      source_addresses = ["0.0.0.0/0"]
    }
  }

  dynamic "outbound_rule" {
    for_each = {
      dns_udp = { protocol = "udp", port = "53" }
      dns_tcp = { protocol = "tcp", port = "53" }
      http    = { protocol = "tcp", port = "80" }
      https   = { protocol = "tcp", port = "443" }
      ntp     = { protocol = "udp", port = "123" }
    }
    content {
      protocol              = outbound_rule.value.protocol
      port_range            = outbound_rule.value.port
      destination_addresses = ["0.0.0.0/0"]
    }
  }
}

resource "digitalocean_droplet" "pilot" {
  name       = local.name
  region     = var.region
  size       = var.droplet_size
  image      = "ubuntu-24-04-x64"
  vpc_uuid   = digitalocean_vpc.pilot.id
  tags       = [digitalocean_tag.pilot.id]
  ipv6       = false
  backups    = false
  monitoring = false

  user_data = local.cloud_init

  lifecycle {
    # Install reviewed application updates in place. DigitalOcean treats a
    # user-data change as a replacement, and cloud-init runs on first boot.
    ignore_changes = [user_data]

    precondition {
      condition     = length(base64encode(local.cloud_init)) <= 87380
      error_message = "Closed pilot cloud-init exceeds the DigitalOcean 64 KiB user-data limit."
    }
    precondition {
      condition     = var.droplet_size == "s-1vcpu-2gb" || var.owner_approved_size == var.droplet_size
      error_message = "Record explicit owner approval for the exact non-default size before planning."
    }
  }

  depends_on = [digitalocean_firewall.pilot]
}

output "ipv4" {
  value = digitalocean_droplet.pilot.ipv4_address
}

output "admin_port" {
  value = local.admin_port
}
