# Architecture

## Components

```text
closed baseline (one server)

 Cowrie ──► memory spool ──► Alloy ──► Loki ──► Grafana ──► 127.0.0.1:3000
 no network    32 MiB       redacts   30 days              SSH tunnel only
    │
    └──► quarantine (256 MiB, noexec, 7 days)
```

| Part | Role |
| --- | --- |
| `infra/` | One Droplet, cloud firewall, VPC and tag, all named `aethyrtrap-<installation_id>` |
| `compose.yaml` | Closed baseline: Cowrie, Alloy, Loki and Grafana |
| `compose.sensor.yaml` | Optional published sensors, including OpenCanary |
| `compose.spaces.yaml` | Optional Loki storage in a private Spaces bucket |
| `compose.gateway.yaml`, `compose.remote-sensor.yaml` | Optional HTTPS ingestion from a second server |
| `scripts/pilot-guard.sh` | Starts, checks, latches and resets the stack |
| `scripts/bootstrap.sh` | Installs or updates the application on the server |
| `scripts/synthetic-check.sh` | Sends harmless events through the running closed stack |

Terraform creates the server, and cloud-init copies the reviewed application files to `/opt/aethyrtrap`. Terraform ignores later application changes, so an update never replaces the server. All images are pinned by digest.

## Guard and startup

Containers start only while a temporary permit directory exists under `/run/aethyrtrap`. The guard creates it after its checks pass. A reboot or a shutdown removes it, so neither Docker nor a manual `docker start` can bring a container back. Docker restarts a failed container at most five times.

A timer runs the guard every minute. It warns at 70% disk or inode use, or 10 GiB free. It stops the stack at 80%, or 6 GiB free, and records the reason in `/var/lib/aethyrtrap/shutdown.latch`. Only an explicit reset clears the latch.

## Event fields

Alloy drops any event that does not match this contract. Times are UTC.

| Source | Events | Fields |
| --- | --- | --- |
| Both | All | `src_ip`, `event_type`, `honeypot_type`, `protocol`, `schema_version` |
| Cowrie | All | `event_timestamp`, `session`, `hosting_provider` |
| Cowrie | `session.connect` | `src_port`, `dst_port` |
| Cowrie | `client.version`, `client.kex` | `client_version`, `hassh` |
| Cowrie | `login.success`, `login.failed` | `username` |
| Cowrie | `command.input` | `command`, redacted and capped at 4,096 bytes |
| Cowrie | `session.file_upload`, `session.file_download` | `sha256`, `filename` |
| Cowrie | `session.file_download.failed` | `url`, redacted and defanged |
| OpenCanary | All | `src_port`, `dst_port` and, where supplied, `username` |
| OpenCanary | HTTP, Redis | `path`, `user_agent`, `redis_command` |

Stream labels are limited to `job`, `protocol`, `environment`, `sensor_id` and `region`. Source addresses, usernames and sessions stay in the event body.

## Dashboards

| Dashboard | Use |
| --- | --- |
| Honeypot Pilot Operations | SSH connections, login attempts, sessions, heartbeat and disk use |
| Honeypot Sensors | Activity by sensor and protocol, container state and ingestion failures |
| Honeypot Intelligence | SSH fingerprints, usernames, paths, commands, captured file metadata and quarantine use |
| Cowrie Session Commands | One session's commands in entry order |

- Counts describe accepted events. OpenCanary can log several events for one connection.
- A source address or shared fingerprint does not identify a person.
- Routine views cover up to 7 days. Ranges up to 30 days work but load a small server heavily.
- Explore returns at most 5,000 rows. Exactly 5,000 rows means the result is incomplete.

## Limits

- The supported target is one `s-1vcpu-2gb` Droplet in `ams3` running Ubuntu 24.04 on amd64. The plan check rejects anything else.
- The containers' memory ceilings add up to most of the server's 2 GiB. It suits low traffic and one dashboard user.
- Loki accepts less than 128 MiB of events a day. Higher volumes are dropped and counted.
- The memory spool is truncated about every 30 minutes. A few events can be lost around that moment.
- Sensors, storage and dashboards share one server, so one failure affects all of them. There is no backup.
