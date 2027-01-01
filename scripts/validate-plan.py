#!/usr/bin/env python3
"""Check a private saved Terraform plan without emitting its contents."""

import json
import os
import sys
from collections import Counter
from pathlib import Path

PILOT_TYPES = {"digitalocean_droplet", "digitalocean_firewall", "digitalocean_tag", "digitalocean_vpc"}
PILOT_ADDRESSES = {f"{kind}.pilot" for kind in PILOT_TYPES}


def checked_resources(module, name):
    if module.get("child_modules"):
        raise ValueError("Nested modules are outside the approved pilot scope.")
    resources = module.get("resources", [])
    if any(
        item["address"] not in PILOT_ADDRESSES
        or item["address"] != f'{item["type"]}.pilot'
        or item["mode"] != "managed"
        or item["provider_name"] != "registry.terraform.io/digitalocean/digitalocean"
        or item["values"].get("name") != name
        for item in resources
    ):
        raise ValueError("State or proposed resources exceed the approved pilot scope.")
    return {item["address"]: item["values"] for item in resources}


def validate(plan, operation, name, public_ports=()):
    if operation not in {"plan", "apply", "destroy"}:
        raise ValueError("Unknown lifecycle operation.")
    if plan.get("errored") or plan.get("complete") is not True:
        raise ValueError("Terraform did not produce a complete plan.")
    prior = checked_resources(plan.get("prior_state", {}).get("values", {}).get("root_module", {}), name)
    planned = checked_resources(plan["planned_values"].get("root_module", {}), name)
    changes = plan.get("resource_changes", [])
    if operation != "destroy" and any(
        "delete" in drift["change"]["actions"] for drift in plan.get("resource_drift", [])
    ):
        raise ValueError("An existing resource disappeared outside Terraform. Review the drift before recreating it.")
    allowed_actions = {("no-op",), ("create",), ("update",)}
    seen = set()
    counts = Counter()

    for item in changes:
        address = item["address"]
        change = item["change"]
        action = tuple(change["actions"])
        if (
            address not in PILOT_ADDRESSES
            or address in seen
            or item["mode"] != "managed"
            or item["provider_name"] != "registry.terraform.io/digitalocean/digitalocean"
            or item.get("previous_address")
        ):
            raise ValueError("A proposed change is outside the approved pilot scope.")
        seen.add(address)
        if operation == "destroy":
            before = change.get("before") or {}
            if action != ("delete",) or address not in prior or not before.get("id") or before["id"] != prior[address].get("id"):
                raise ValueError("Destroy must only delete matching tracked pilot resource IDs.")
        elif action not in allowed_actions:
            raise ValueError("Normal plan or apply cannot delete, forget or replace resources.")
        counts.update(action)

    if operation == "destroy":
        if not prior or seen != set(prior) or planned:
            raise ValueError("Destroy must cover exactly the nonempty set of tracked pilot resources.")
    else:
        if set(planned) != PILOT_ADDRESSES or seen != PILOT_ADDRESSES:
            raise ValueError("Plan must cover exactly the four expected pilot resources.")
        droplet = planned["digitalocean_droplet.pilot"]
        rules = planned["digitalocean_firewall.pilot"].get("inbound_rule")
        if not isinstance(rules, list) or len(rules) != len(set(public_ports)) or any(
            rule.get("protocol") != "tcp"
            or rule.get("source_addresses") != ["0.0.0.0/0"]
            or any(rule.get(key) for key in ("source_droplet_ids", "source_tags", "source_load_balancer_uids", "source_kubernetes_ids"))
            for rule in rules
        ) or {rule.get("port_range") for rule in rules} != set(public_ports):
            raise ValueError("Plan ingress differs from the selected public sensor ports.")
        if not set(public_ports) <= {"22", "80", "1433", "3306", "3389", "6379"}:
            raise ValueError("Plan asks for unsupported public sensor ports.")
        if (
            droplet.get("size") != "s-1vcpu-2gb"
            or droplet.get("region") != "ams3"
            or any(droplet.get(flag) is not False for flag in ("backups", "ipv6", "monitoring"))
            or droplet.get("volume_ids")
        ):
            raise ValueError("Plan changes the approved AMD64 pilot sizing or region.")
    return counts


if __name__ == "__main__":
    try:
        counts = validate(json.loads(Path(sys.argv[2]).read_text()), sys.argv[1], "aethyrtrap-" + os.environ["TF_VAR_installation_id"], json.loads(os.environ.get("TF_VAR_public_sensor_ports", "[]")))
    except ValueError as error:
        # Never print parser or provider-supplied values from the private plan.
        if isinstance(error, json.JSONDecodeError):
            sys.exit("Terraform did not produce valid plan JSON.")
        sys.exit(str(error))
    except (KeyError, OSError, TypeError, IndexError, AttributeError):
        sys.exit("Terraform plan could not be validated.")
    print("Validated changes: " + ", ".join(f"{key}={counts[key]}" for key in ("create", "update", "delete", "no-op")))
