#!/usr/bin/env python3
"""Validate operator.json, the reviewed trust record for one installation, and print one field.

The file is absent from the public project, so a new copy cannot deploy until its
operator commits one. A fork of a configured repository fails the repository check.
"""
import json
import re
import sys
from pathlib import Path

PATTERNS = {
    "repository": r"[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9._-]+",
    "operator_id": r"[1-9][0-9]*",
    "installation_id": r"[a-z][a-z0-9]{2,19}",
    "state_bucket": r"aethyrtrap-state-[a-z0-9][a-z0-9-]{0,35}[a-z0-9]",
}
KEY_PATTERN = r"ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAA[A-Za-z0-9+/]{44}( [ -~]*)?"


def load(path):
    try:
        config = json.loads(path.read_text())
    except OSError:
        raise ValueError("operator.json is missing. Create it from operator.example.json.") from None
    except ValueError:
        raise ValueError("operator.json is not valid JSON.") from None
    if not isinstance(config, dict) or set(config) != set(PATTERNS) | {"ssh_public_keys"}:
        raise ValueError("operator.json must contain exactly the fields in operator.example.json.")
    for field, pattern in PATTERNS.items():
        if not isinstance(config[field], str) or not re.fullmatch(pattern, config[field]):
            raise ValueError(f"operator.json has an invalid or placeholder value for {field}.")
    if config["repository"] == "OWNER/REPOSITORY":
        raise ValueError("operator.json has an invalid or placeholder value for repository.")
    keys = config["ssh_public_keys"]
    if not isinstance(keys, list) or not keys or not all(isinstance(k, str) and re.fullmatch(KEY_PATTERN, k) for k in keys):
        raise ValueError("operator.json needs at least one single-line Ed25519 public key in ssh_public_keys.")
    return config


if __name__ == "__main__":
    try:
        loaded = load(Path(__file__).resolve().parents[1] / "operator.json")
    except ValueError as error:
        sys.exit(str(error))
    if len(sys.argv) == 1:
        print("operator.json is valid. Resources will be named aethyrtrap-" + loaded["installation_id"] + ".")
    elif len(sys.argv) == 2 and sys.argv[1] in loaded:
        value = loaded[sys.argv[1]]
        print(value if isinstance(value, str) else json.dumps(value))
    else:
        sys.exit("Unknown operator.json field.")
