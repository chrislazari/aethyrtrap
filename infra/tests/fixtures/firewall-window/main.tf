terraform {
  required_providers {
    digitalocean = {
      source = "digitalocean/digitalocean"
    }
  }
}

# Synthetic prior state representing a rule added through the console.
resource "digitalocean_firewall" "pilot" {
  name = "aethyrtrap-fixture"

  inbound_rule {
    protocol         = "tcp"
    port_range       = "22222"
    source_addresses = ["192.0.2.10/32"]
  }
}
