#!/usr/bin/env python3
"""Keep the guides, workflow, scripts and examples consistent."""
import json
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
DOCS = {path.name: path.read_text() for path in ROOT.glob("*.md")}
GUIDE = DOCS["DEPLOYMENT.md"]
WORKFLOW = (ROOT / ".github/workflows/infrastructure.yml").read_text()


def anchors(text):
    text = re.sub(r"```.*?```", "", text, flags=re.S)
    return {re.sub(r"[^\w\- ]", "", title.lower()).replace(" ", "-") for title in re.findall(r"(?m)^#+ (.+)$", text)}


class Documentation(unittest.TestCase):
    def test_links(self):
        for name, text in DOCS.items():
            for target in re.findall(r"\]\((?!https?:)([^)]+)\)", text):
                file, _, anchor = target.partition("#")
                with self.subTest(document=name, target=target):
                    self.assertTrue((ROOT / (file or name)).is_file())
                    if anchor:
                        self.assertIn(anchor, anchors(DOCS[file or name]))

    def test_paths_exist(self):
        for name, text in DOCS.items():
            for path in re.findall(r"\b((?:scripts|stack)/[\w./-]+\.\w+|compose[\w.-]*\.yaml)", text):
                with self.subTest(document=name, path=path):
                    self.assertTrue((ROOT / path).is_file())

    def test_confirmations_and_operations(self):
        script = (ROOT / "scripts/pipeline-authorize.sh").read_text()
        operations = re.findall(r"(?m)^          - ([a-z-]+)$", WORKFLOW)
        self.assertEqual(set(operations), {"plan", "apply", "destroy", "enable-versioning"})
        for operation in operations:
            self.assertIn(f"`aethyrtrap-{operation}`", GUIDE)
            expected = re.search(rf"""(?m)^  {operation}\) expected=["'](.*)["'] ;;$""", script)[1]
            row = re.search(rf"(?m)^\| `{operation}` \| (.*?) \|", GUIDE)[1]
            self.assertEqual(row, f"`{expected.replace('$installation', 'aethyrtrap-mytrap')}`" if expected else "Leave blank")

    def test_settings_are_documented(self):
        for secret in set(re.findall(r"secrets\.(\w+)", WORKFLOW)):
            self.assertIn(f"`{secret}`", GUIDE)
        self.assertNotIn("vars.", WORKFLOW)
        for field in json.loads((ROOT / "operator.example.json").read_text()):
            self.assertIn(f"| `{field}` |", GUIDE)
        scripts = "".join(path.read_text() for path in (ROOT / "scripts").glob("*.sh"))
        for setting in ("PUBLIC_SENSORS_ENABLED", "REMOTE_SENSOR"):
            self.assertIn(f"{setting}=true", GUIDE)
            self.assertIn("${" + setting + ":-false}", scripts)

    def test_safe_defaults(self):
        self.assertIn("default: '[]'", WORKFLOW)
        validate = (ROOT / ".github/workflows/validate.yml").read_text()
        for forbidden in ("secrets.", "environment:", "pull_request_target", "write"):
            self.assertNotIn(forbidden, validate)
        self.assertNotIn("pull_request", WORKFLOW)


if __name__ == "__main__":
    unittest.main()
