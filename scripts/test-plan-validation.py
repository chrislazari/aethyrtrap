#!/usr/bin/env python3
"""Exercise gates with fixtures only, including hostile or malformed plans."""

import copy
import unittest

import runpy
from pathlib import Path

validate = runpy.run_path(str(Path(__file__).with_name("validate-plan.py")))["validate"]
KINDS = ("digitalocean_droplet", "digitalocean_firewall", "digitalocean_tag", "digitalocean_vpc")
NAME = "aethyrtrap-fixture"
PROVIDER = "registry.terraform.io/digitalocean/digitalocean"


def make_plan(destroy=False):
    resources, changes = [], []
    for kind in KINDS:
        values = {"name": NAME, "id": f"fixture-{kind}"}
        if kind == "digitalocean_droplet":
            values.update(size="s-1vcpu-2gb", region="ams3", backups=False, monitoring=False, ipv6=False)
        if kind == "digitalocean_firewall":
            values["inbound_rule"] = []
        envelope = {"address": f"{kind}.pilot", "type": kind, "mode": "managed", "provider_name": PROVIDER}
        resources.append(dict(envelope, values=values))
        changes.append(dict(envelope, change={
            "actions": ["delete"] if destroy else ["create"],
            "before": values.copy() if destroy else None,
            "after": None if destroy else values.copy(),
        }))
    return {
        "complete": True,
        "planned_values": {"root_module": {"resources": [] if destroy else resources}},
        "prior_state": {"values": {"root_module": {"resources": resources if destroy else []}}},
        "resource_changes": changes,
    }


class PlanPolicies(unittest.TestCase):
    def test_normal_apply_and_destroy(self):
        self.assertEqual(validate(make_plan(), "apply", NAME)["create"], 4)
        self.assertEqual(validate(make_plan(), "plan", NAME)["create"], 4)
        self.assertEqual(validate(make_plan(True), "destroy", NAME)["delete"], 4)

    def test_replacements_deletes_and_forgets(self):
        for actions in (["delete"], ["delete", "create"], ["create", "delete"], ["forget"]):
            with self.subTest(actions=actions), self.assertRaises(ValueError):
                plan = make_plan()
                plan["resource_changes"][0]["change"]["actions"] = actions
                validate(plan, "apply", NAME)

    def test_refuse_recreation_after_external_delete(self):
        plan = make_plan()
        plan["resource_drift"] = [{"change": {"actions": ["delete"]}}]
        with self.assertRaises(ValueError):
            validate(plan, "apply", NAME)

    def test_reject_foreign_and_inbound_changes(self):
        for field, value in (("size", "s-2vcpu-4gb"), ("backups", True), ("volume_ids", ["extra"])):
            with self.subTest(field=field), self.assertRaises(ValueError):
                plan = make_plan()
                plan["planned_values"]["root_module"]["resources"][0]["values"][field] = value
                validate(plan, "apply", NAME)
        plan = make_plan()
        plan["planned_values"]["root_module"]["resources"][1]["values"]["inbound_rule"] = [{"port_range": "22222"}]
        with self.assertRaises(ValueError):
            validate(plan, "apply", NAME)

    def test_selected_ingress(self):
        plan = make_plan()
        firewall = plan["planned_values"]["root_module"]["resources"][1]["values"]
        firewall["inbound_rule"] = [{"port_range": "22", "protocol": "tcp", "source_addresses": ["0.0.0.0/0"]}]
        self.assertEqual(validate(plan, "apply", NAME, ["22"])["create"], 4)
        with self.assertRaises(ValueError):
            validate(plan, "apply", NAME)
        with self.assertRaises(ValueError):
            validate(plan, "apply", NAME, ["22", "80"])
        firewall["inbound_rule"][0]["source_tags"] = ["unexpected"]
        with self.assertRaises(ValueError):
            validate(plan, "apply", NAME, ["22"])

    def test_destroy_scope_and_ids(self):
        baseline = make_plan(True)
        for scenario in ("bucket", "foreign", "installation", "id", "missing", "no-op"):
            with self.subTest(scenario=scenario), self.assertRaises(ValueError):
                plan = copy.deepcopy(baseline)
                prior = plan["prior_state"]["values"]["root_module"]["resources"]
                if scenario == "bucket":
                    prior[0]["address"] = "digitalocean_spaces_bucket.state"
                if scenario == "foreign":
                    prior[0]["values"]["name"] = "another-project"
                if scenario == "installation":
                    prior[0]["values"]["name"] = "aethyrtrap-other"
                if scenario == "id":
                    plan["resource_changes"][0]["change"]["before"]["id"] = "unrelated-id"
                if scenario == "missing":
                    plan["resource_changes"].pop()
                if scenario == "no-op":
                    plan["resource_changes"][0]["change"]["actions"] = ["no-op"]
                validate(plan, "destroy", NAME)

    def test_backend_properties(self):
        hcl = (Path(__file__).resolve().parents[1] / "infra/main.tf").read_text()
        self.assertIn('backend "s3"', hcl)
        self.assertNotIn('backend "local"', hcl)
        self.assertIn('https://ams3.digitaloceanspaces.com', hcl)
        self.assertNotIn("use_path_style", hcl)
        self.assertRegex(hcl, r'skip_s3_checksum\s*=\s*true')
        self.assertRegex(hcl, r'region\s*=\s*"us-east-1"')
        self.assertRegex(hcl, r'use_lockfile\s*=\s*true')
        # The pipeline supplies a per-installation key. A default could be shared by accident.
        self.assertNotRegex(hcl, r'(?m)^\s*(key|bucket)\s*=')
        self.assertNotIn('resource "digitalocean_spaces_bucket"', hcl)


if __name__ == "__main__":
    unittest.main()
