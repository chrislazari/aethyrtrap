mock_provider "digitalocean" {}

variables {
  installation_id   = "fixture"
  owner_public_keys = ["ssh-ed25519 AAAA fixture-only"]
}

run "default_pilot_is_closed" {
  command = plan

  assert {
    condition     = digitalocean_droplet.pilot.size == "s-1vcpu-2gb" && digitalocean_droplet.pilot.region == "ams3"
    error_message = "Default tier or region changed."
  }

  assert {
    condition     = !digitalocean_droplet.pilot.backups && !digitalocean_droplet.pilot.ipv6 && !digitalocean_droplet.pilot.monitoring
    error_message = "Unexpected pilot option enabled."
  }

  assert {
    condition     = length(digitalocean_firewall.pilot.inbound_rule) == 0
    error_message = "Terraform must leave the cloud firewall with zero inbound rules."
  }

  assert {
    condition = alltrue([for entry in [
      "Port 22222",
      "AddressFamily inet",
      "PermitRootLogin no",
      "PubkeyAuthentication yes",
      "AuthenticationMethods publickey",
      "PasswordAuthentication no",
      "KbdInteractiveAuthentication no",
      "AllowUsers honeypotadmin",
      "AllowTcpForwarding local",
      "PermitOpen 127.0.0.1:3000"
    ] : contains(split("\n", yamldecode(digitalocean_droplet.pilot.user_data).write_files[0].content), entry)])
    error_message = "SSH must be IPv4 key-only on 22222 with only local Grafana forwarding."
  }

  assert {
    condition = [
      for command in yamldecode(digitalocean_droplet.pilot.user_data).runcmd :
      join(" ", command) if command[0] == "ufw"
      ] == [
      "ufw default deny incoming",
      "ufw allow in proto tcp from 0.0.0.0/0 to any port 22222",
      "ufw --force enable"
    ]
    error_message = "Host UFW must admit only the IPv4 management port during bootstrap and deny other incoming ports."
  }

  assert {
    condition = (
      anytrue([for command in yamldecode(digitalocean_droplet.pilot.user_data).runcmd :
        join(" ", command) == "/bin/bash /opt/aethyrtrap/scripts/bootstrap.sh --stage"
      ]) &&
      contains([for staged in yamldecode(digitalocean_droplet.pilot.user_data).write_files : staged.path], "/opt/aethyrtrap/compose.yaml") &&
      !contains([for staged in yamldecode(digitalocean_droplet.pilot.user_data).write_files : staged.path], "/etc/aethyrtrap/grafana-password")
    )
    error_message = "Cloud-init must stage the closed release without a Grafana password."
  }
}

run "resources_carry_the_installation_name" {
  command = plan
  variables {
    installation_id = "second"
  }

  assert {
    condition = toset([
      digitalocean_droplet.pilot.name, digitalocean_firewall.pilot.name,
      digitalocean_tag.pilot.name, digitalocean_vpc.pilot.name
    ]) == toset(["aethyrtrap-second"])
    error_message = "Every resource name must contain the installation ID."
  }
}

run "reject_invalid_installation_id" {
  command = plan
  variables {
    installation_id = "Not-Valid"
  }
  expect_failures = [var.installation_id]
}

run "reject_unapproved_resize" {
  command = plan
  variables {
    droplet_size = "s-2vcpu-4gb"
  }
  expect_failures = [digitalocean_droplet.pilot]
}

run "reject_password_as_admin_key" {
  command = plan
  variables {
    owner_public_keys = ["fixture-only-password"]
  }
  expect_failures = [var.owner_public_keys]
}

run "seed_temporary_console_rule_in_mock_state" {
  command   = apply
  state_key = "temporary-console-rule"

  module {
    source = "./tests/fixtures/firewall-window"
  }

  assert {
    condition     = length(digitalocean_firewall.pilot.inbound_rule) == 1
    error_message = "The mock fixture must represent a firewall with an existing temporary rule."
  }
}

run "reconcile_temporary_console_rule_to_closed" {
  command   = plan
  state_key = "temporary-console-rule"

  assert {
    condition     = length(digitalocean_firewall.pilot.inbound_rule) == 0
    error_message = "A normal Terraform plan must remove the temporary rule from prior state."
  }
}

run "selected_public_tcp_services" {
  command = plan
  variables {
    public_sensor_ports = ["22", "80", "1433", "3306", "3389", "6379"]
  }

  assert {
    condition = (
      toset([for rule in digitalocean_firewall.pilot.inbound_rule : rule.port_range]) == var.public_sensor_ports &&
      alltrue([for rule in digitalocean_firewall.pilot.inbound_rule : rule.protocol == "tcp" && toset(rule.source_addresses) == toset(["0.0.0.0/0"])])
    )
    error_message = "Expose exactly the selected IPv4 TCP sensors."
  }
}

run "reject_public_management" {
  command = plan
  variables {
    public_sensor_ports = ["22222"]
  }
  expect_failures = [var.public_sensor_ports]
}
