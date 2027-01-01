# AethyrTrap

AethyrTrap is a self-hosted defensive honeypot that you run on one DigitalOcean server in your own account. It starts closed: nothing on the internet can reach it until you deliberately open it.

- **Sensors.** Cowrie simulates SSH. An optional overlay adds OpenCanary, which imitates HTTP, MySQL, MSSQL, Redis and RDP.
- **Redaction.** Alloy rebuilds each event from an allowlist and removes passwords and recognisable secrets before storage.
- **Dashboards.** Loki stores 30 days of events. Four Grafana dashboards are reachable only through an SSH tunnel.
- **Safeguards.** A guard stops the stack when disk runs low and keeps it stopped until you reset it. Files left by attackers go to a size-limited, non-executable quarantine for at most seven days.
- **Lifecycle.** GitHub Actions creates, updates and destroys the server. Only the operator you name can start a run, and each change needs a typed confirmation.

## Quick start

You need a DigitalOcean account with Spaces Object Storage, a GitHub repository that supports [environments](DEPLOYMENT.md#requirements), and an Ed25519 SSH key.

1. Copy this project into a repository you own.
2. Commit an `operator.json` that names you, your repository and your installation.
3. Create a state bucket, scoped credentials and four protected GitHub environments.
4. Run **plan**, then **apply**.
5. Open a temporary SSH window, start the stack, and run the synthetic check.

Follow [DEPLOYMENT.md](DEPLOYMENT.md) for the full steps, including teardown. To try the stack without a cloud account, run `bash scripts/smoke.sh` on a disposable amd64 Linux machine with Docker, Python 3 and sudo.

## Documents

| Document | Contents |
| --- | --- |
| [DEPLOYMENT.md](DEPLOYMENT.md) | Installation, verification, updates, recovery, teardown and optional features |
| [ARCHITECTURE.md](ARCHITECTURE.md) | Components, event fields, dashboards and limits |
| [SECURITY.md](SECURITY.md) | Trust model, containment, privacy duties and vulnerability reporting |

## What is tested

Automated tests cover the closed stack, the optional sensor overlay, redaction, the disk safeguard, every dashboard query, the Terraform configuration and the authorisation rules. They use synthetic data and mocked cloud calls. They do not prove that a deployment in your account works, so complete the live checks in the deployment guide. The remote sensor and gateway overlays have no automated end-to-end test.

## Licence

No licence has been chosen yet. Until a `LICENSE` file is added, the usual copyright rules apply and no permission to reuse is granted beyond GitHub's terms.

The project downloads these third-party components at run time and does not include their code. Each keeps its own licence.

| Component | Licence |
| --- | --- |
| [Cowrie](https://github.com/cowrie/cowrie), [OpenCanary](https://github.com/thinkst/opencanary) | BSD 3-Clause |
| [Grafana](https://github.com/grafana/grafana), [Loki](https://github.com/grafana/loki) | AGPL 3.0 |
| [Alloy](https://github.com/grafana/alloy), [Caddy](https://github.com/caddyserver/caddy) | Apache 2.0 |
| [Terraform](https://github.com/hashicorp/terraform) | Business Source License 1.1 |
| [DigitalOcean provider](https://github.com/digitalocean/terraform-provider-digitalocean) | MPL 2.0 |
