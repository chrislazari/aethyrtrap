# Deployment guide

This guide takes you from an empty repository to a closed, verified AethyrTrap server, and back to nothing. Follow sections 1 to 6 in order. Sections after that are for later use.

Replace values in capitals, such as `OWNER/REPOSITORY`. Examples assume the installation ID `mytrap`.

- [1. Copy the project](#1-copy-the-project)
- [2. Prepare DigitalOcean](#2-prepare-digitalocean)
- [3. Protect GitHub](#3-protect-github)
- [4. Install](#4-install)
- [5. Start the closed stack](#5-start-the-closed-stack)
- [6. Verify](#6-verify)
- [Routine operation](#routine-operation)
- [Recovery](#recovery)
- [Teardown](#teardown)
- [Optional features](#optional-features)
- [Operator checklist](#operator-checklist)

## Requirements

| Need | Details |
| --- | --- |
| DigitalOcean | An account with billing, permission to create API tokens, and Spaces Object Storage. |
| GitHub | A repository where you can manage environments. A private repository needs GitHub Pro or Team. On GitHub Free, environments work only in a public repository. |
| Your computer | Git, Python 3, OpenSSH and a browser. The [GitHub CLI](https://cli.github.com/) is used for two checks. |
| SSH key | An Ed25519 key with a passphrase. Create one with `ssh-keygen -t ed25519 -C aethyrtrap -f ~/.ssh/aethyrtrap`. |

**What gets created:** one `s-1vcpu-2gb` Droplet in `ams3`, one cloud firewall, one VPC and one tag. You create one private Spaces bucket yourself. Other regions, sizes and providers are not supported.

**What it costs:** the Droplet is billed until it is destroyed, even when powered off. Spaces has a monthly subscription, which you may already pay. Check current prices for [Droplets](https://www.digitalocean.com/pricing/droplets) and [Spaces](https://docs.digitalocean.com/products/spaces/details/pricing/) before you apply, and set a billing alert. Heavy outbound traffic and extra GitHub Actions minutes can add cost.

**Your responsibilities:** you own the server, its data and its costs. Read [SECURITY.md](SECURITY.md) first. The closed baseline collects nothing from the internet. Opening a sensor is a separate decision with [privacy](SECURITY.md#data-you-collect) and [hosting](SECURITY.md#hosting-terms) consequences.

Sections 1 to 3 are one-time setup.

## 1. Copy the project

1. Create an empty repository on GitHub, without a README or licence.
2. Put a clean copy in it. This leaves the original history behind.

   ```bash
   git clone --depth 1 https://github.com/chrislazari/aethyrtrap.git my-aethyrtrap
   cd my-aethyrtrap
   git rev-parse HEAD   # note the version you copied
   rm -rf .git
   git init -b main
   cp operator.example.json operator.json
   ```

3. Edit `operator.json`.

   | Field | Value |
   | --- | --- |
   | `repository` | Your repository as `OWNER/REPOSITORY`, with the exact capitalisation GitHub shows. |
   | `operator_id` | Your numeric GitHub user ID, in quotes. Open `https://api.github.com/users/YOUR_LOGIN` and copy `id`. |
   | `installation_id` | 3 to 20 lowercase letters and digits, such as `mytrap`. It must be unique in your DigitalOcean team. Do not change it while resources exist. |
   | `state_bucket` | `aethyrtrap-state-` plus a unique ending. Bucket names are shared by all DigitalOcean customers. |
   | `ssh_public_keys` | A list with the full line from `~/.ssh/aethyrtrap.pub`. Never use the private key file. |

   None of these values is a secret, but all are visible to anyone who can read the repository.

4. Check the file, then commit and push.

   ```bash
   python3 scripts/operator-config.py
   git add -A
   git commit -m "Set up my AethyrTrap installation"
   git remote add origin https://github.com/OWNER/REPOSITORY.git
   git push -u origin main
   ```

   **Expected:** the check prints `operator.json is valid`. On GitHub, **Actions → Validate AethyrTrap** finishes green. If it does not, stop and fix it first.

## 2. Prepare DigitalOcean

Keep each secret in a password manager until section 3, then store it only in GitHub.

1. **State bucket.** Create a Spaces bucket in **AMS3** named exactly as `state_bucket`. Use Standard storage, keep file listing private and leave the CDN off. Do not add a bucket policy or an expiry rule. This bucket records which resources belong to your installation, so keep it for this purpose only.
2. **Temporary Spaces key.** On **Spaces Object Storage → Access Keys**, create a key with **Full access**. It is used once, to turn on versioning.
3. **Routine Spaces key.** Create a second key with **Limited access**, select only the state bucket and choose **Read/Write/Delete**. See [managing Spaces access](https://docs.digitalocean.com/products/spaces/how-to/manage-access/).
4. **API tokens.** Under **API → Tokens**, generate three tokens with **Custom Scopes** and a short expiry. Keep any related read scopes that the page adds.

   | Token | Scopes |
   | --- | --- |
   | Plan | `droplet:read`, `firewall:read`, `tag:read`, `vpc:read` |
   | Apply | The plan scopes, plus `droplet:create`, `droplet:update`, `firewall:create`, `firewall:update`, `tag:create`, `vpc:create`, `vpc:update` |
   | Destroy | The plan scopes, plus `droplet:delete`, `firewall:delete`, `firewall:update`, `tag:delete`, `vpc:delete` |

   Tokens cover the whole DigitalOcean team. Use a separate team if the account holds anything else important.

## 3. Protect GitHub

1. Under **Settings → Rules → Rulesets**, protect `main`: block force pushes and deletion, and require a pull request with the **Validate AethyrTrap** checks. If you work alone, set required approvals to 0.
2. Under **Settings → Environments**, create the four environments below. In each one, set **Deployment branches and tags** to **Selected branches and tags** and add a branch rule for `main`. Create them before the first run, because GitHub can create a missing environment without protection.
3. Where GitHub offers **Required reviewers**, add yourself to `aethyrtrap-apply` and `aethyrtrap-destroy`. On Free, Pro and Team plans this option exists only for public repositories.
4. Add these **environment secrets**. Do not use repository secrets. There are no Actions variables to set; all other settings come from `operator.json`.

   | Environment | `SPACES_ACCESS_KEY_ID` and `SPACES_SECRET_ACCESS_KEY` | `DIGITALOCEAN_TOKEN` |
   | --- | --- | --- |
   | `aethyrtrap-enable-versioning` | Temporary key | None |
   | `aethyrtrap-plan` | Routine key | Plan token |
   | `aethyrtrap-apply` | Routine key | Apply token |
   | `aethyrtrap-destroy` | Routine key | Destroy token |

5. Check each environment from your computer. Repeat for all four names.

   ```bash
   gh api repos/OWNER/REPOSITORY/environments/aethyrtrap-plan/deployment-branch-policies --jq '.branch_policies[].name'
   gh secret list --repo OWNER/REPOSITORY --env aethyrtrap-plan
   ```

   **Expected:** the first command prints only `main`. The second lists the secret names from the table and no values.

## 4. Install

Start every run from **Actions → AethyrTrap infrastructure → Run workflow** on branch `main`. Leave `public_sensor_ports` as `[]`. The confirmation must match exactly and uses your installation ID.

| Operation | Confirmation for `mytrap` | Effect |
| --- | --- | --- |
| `enable-versioning` | `ENABLE VERSIONING aethyrtrap-mytrap` | Turns on version history for the state bucket. |
| `plan` | Leave blank | Checks credentials and shows a count of changes. Changes nothing. |
| `apply` | `APPLY aethyrtrap-mytrap s-1vcpu-2gb` | Creates or updates your four resources. Starts billing for the Droplet. |
| `destroy` | `DESTROY aethyrtrap-mytrap` | Deletes those four resources. |

1. Run **enable-versioning**. **Expected:** `State bucket versioning is enabled`. Then delete the temporary Spaces key in DigitalOcean and delete the `aethyrtrap-enable-versioning` environment.
2. In DigitalOcean, confirm that no Droplet, firewall, VPC or tag named `aethyrtrap-mytrap` exists.
3. Run **plan**. **Expected:** `Validated changes: create=4, update=0, delete=0, no-op=0`. Stop if the numbers differ.
4. Confirm the current price, then run **apply**. **Expected:** `Validated apply completed`.
5. In DigitalOcean, confirm there is one new Droplet and that its firewall has **no inbound rules**. Note the Droplet's public IPv4 address.

If a run fails, see [common failures](#common-failures). Start a new run rather than re-running an old one.

## 5. Start the closed stack

### Open a management window

1. Find your computer's public IPv4 address. In the DigitalOcean firewall `aethyrtrap-mytrap`, add one inbound rule: **Custom**, **TCP**, port **22222**, source `YOUR_IPV4/32` only.
2. Get the server's fingerprint from a trusted place. Open the Droplet's **Recovery Console** and look for the `SSH HOST KEY FINGERPRINTS` block printed at first boot. If it has scrolled away, use [console access](#locked-out) to log in and run `ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub`.
3. Connect, and accept the key only if the `SHA256:` value matches.

   ```bash
   export DROPLET_IPV4=SERVER_IPV4
   ssh -i ~/.ssh/aethyrtrap -p 22222 "honeypotadmin@$DROPLET_IPV4"
   ```

**Close the window whenever you finish.** Delete the rule, then confirm that a new SSH connection times out. Delete it before any **apply** too, because apply removes firewall rules it does not know.

### Start

Run these on the server.

1. Wait for first-boot setup. **Expected:** `status: done`.

   ```bash
   sudo cloud-init status --wait
   ```

2. Create the Grafana password on the server and save it in your password manager.

   ```bash
   sudo install -d -m 0700 /etc/aethyrtrap
   sudo sh -c 'umask 337; openssl rand -base64 24 >/etc/aethyrtrap/grafana-password'
   sudo cat /etc/aethyrtrap/grafana-password
   ```

3. Start the stack. The first start downloads the images.

   ```bash
   sudo bash /opt/aethyrtrap/scripts/bootstrap.sh
   ```

## 6. Verify

Run steps 1 to 3 on the server.

1. Check the services. **Expected:** `alloy`, `cowrie`, `grafana` and `loki` are running, and both units are active.

   ```bash
   cd /opt/aethyrtrap && sudo docker compose ps
   systemctl is-active aethyrtrap.service aethyrtrap-check.timer
   ```

2. Check that it is closed. **Expected:** only SSH on `22222` listens on all addresses, and Grafana listens on `127.0.0.1:3000`. Local name-service entries on `127.0.0.x:53` are normal. Cowrie's network mode is `none`.

   ```bash
   sudo ss -ltn
   cd /opt/aethyrtrap && sudo docker inspect -f '{{.HostConfig.NetworkMode}}' "$(sudo docker compose ps -q cowrie)"
   ```

3. Send harmless synthetic events. **Expected:** two lines, the first starting with `PASS`. Copy the session ID from the second.

   ```bash
   sudo bash /opt/aethyrtrap/scripts/synthetic-check.sh
   ```

   The check confirms that the simulated SSH service answers, sends six events through redaction into Loki, and confirms that the test password was removed. The events use the documentation address `192.0.2.10` and expire after 30 days.

4. Open a tunnel from your own computer and leave it running.

   ```bash
   ssh -N -o ExitOnForwardFailure=yes -i ~/.ssh/aethyrtrap -p 22222 \
     -L 127.0.0.1:3000:127.0.0.1:3000 "honeypotadmin@$DROPLET_IPV4"
   ```

5. Open <http://127.0.0.1:3000> and sign in as `admin`. Set the range to **Last 1 hour**.

   | Dashboard | Expected |
   | --- | --- |
   | Honeypot Pilot Operations | At least one connection, one login attempt and one session with commands. Cowrie shows as running and disk use has a value. |
   | Honeypot Intelligence | The username `synthetic-user` and client `SSH-2.0-synthetic-check`. OpenCanary and captured-file panels are empty. |
   | Cowrie Session Commands | With your session ID, one command whose token reads `[REDACTED]`. |
   | Honeypot Sensors | Events for `cowrie` and disk use. Container metrics are empty in the closed baseline. |

6. Reboot with `sudo reboot`, reconnect, and repeat steps 1 and 2.
7. Close the tunnel and the management window.

You now have a working closed installation. You can stop here.

## Routine operation

About once a week, open a management window, look at disk use and failures on the dashboards, and check your DigitalOcean usage. Ubuntu installs security updates itself. Reboot when `/var/run/reboot-required` exists.

Renew tokens before they expire and replace the matching environment secret.

### Emergency shutdown

1. In the DigitalOcean firewall, delete every inbound rule. This cuts off outside access at once.
2. To stop the stack and keep it stopped across reboots, open a management window and run:

   ```bash
   sudo rm -f /var/lib/aethyrtrap/guard.armed
   sudo sync -f /var/lib/aethyrtrap
   sudo systemctl stop aethyrtrap.service
   ```

If you cannot log in, power off the Droplet in DigitalOcean. To start again later, follow [the guard has stopped the stack](#the-guard-has-stopped-the-stack). If you had opened public ports, also run **apply** with `[]` so that the recorded configuration is closed.

### Update the application

Updates happen on the server. The address, settings, password and stored events stay in place, with a short gap in collection.

1. In your repository, bring in the new version on a branch. Keep your `operator.json`, review the full difference, and merge it after the checks pass. Read the changes for anything that affects stored data.
2. Open a management window. From an up-to-date checkout of your `main`, with `DROPLET_IPV4` set as before:

   ```bash
   git fetch origin main
   git archive --format=tar.gz -o aethyrtrap-release.tar.gz origin/main
   scp -i ~/.ssh/aethyrtrap -P 22222 aethyrtrap-release.tar.gz "honeypotadmin@$DROPLET_IPV4:"
   ```

3. On the server, save the current version and install the new one.

   ```bash
   sudo sh -c 'cd /opt/aethyrtrap && tar -czf /root/aethyrtrap-previous.tar.gz compose*.yaml stack scripts'
   release_dir=$(mktemp -d)
   tar -xzf ~/aethyrtrap-release.tar.gz -C "$release_dir"
   sudo bash "$release_dir/scripts/bootstrap.sh"
   ```

4. Repeat [section 6](#6-verify).

To roll back:

```bash
sudo systemctl stop aethyrtrap.service
sudo tar -C /opt/aethyrtrap -xzf /root/aethyrtrap-previous.tar.gz
sudo bash /opt/aethyrtrap/scripts/bootstrap.sh
```

An older Loki or Grafana may not read data written by a newer one. If so, the only way back is a rebuild, which loses stored events. For changes under `infra/`, run **plan** and then **apply**. A change that would replace the server is refused.

## Recovery

### Common failures

| Message or symptom | What to do |
| --- | --- |
| The `lifecycle` job is skipped | The run was not a first attempt on `main`. Start a new run from `main`. |
| `operator.json is missing` or `invalid` | Correct the file on `main`. Run `python3 scripts/operator-config.py` to check it. |
| `Dispatch is restricted to the operator` | Your numeric ID or repository name differs from `operator.json`, or the run was not started on `main`. |
| `Confirmation does not match` | Copy the exact text from [the table](#4-install), with your installation ID. |
| `Dispatch is stale` | `main` changed after you started. Review the change and start again. |
| `Missing Spaces access key` or `Missing DigitalOcean lifecycle credential` | Add the secret to the environment for that operation. |
| `could not initialise the Spaces backend` | Check the bucket name, its AMS3 region and the routine key. `SignatureDoesNotMatch` usually means a mistyped key pair. |
| `could not generate a fresh plan` | Check that the token is valid and has every listed scope. |
| `did not complete successfully` | Look at what exists in DigitalOcean, then run **plan**. A partial install can be completed with **apply** or removed with **destroy**. |
| `An existing resource disappeared outside Terraform` | Something was deleted by hand. To start over, run **destroy**, then **apply**. |
| A state lock error | See [stale lock](#stale-lock-or-lost-state). |
| A dashboard is empty | On the server, run `sudo journalctl -u aethyrtrap-check.service -n 50` and `cd /opt/aethyrtrap && sudo docker compose logs --tail 50 alloy loki grafana`. |

### The guard has stopped the stack

1. Read the reason: `sudo cat /var/lib/aethyrtrap/shutdown.latch`. Also check `df -h`, `df -i` and the timer's journal.
2. Fix the cause. Never delete Loki's data files by hand.
3. Reset, then start. The reset is refused until disk and inode use are below 70% with more than 10 GiB free.

   ```bash
   sudo /opt/aethyrtrap/scripts/pilot-guard.sh reset RESET
   sudo systemctl restart aethyrtrap.service
   ```

### Locked out

1. Check that the firewall rule has your current IPv4 address and port 22222.
2. Open the Droplet's **Recovery Console**, which works with the firewall closed. The similarly named Droplet Console needs network access.
3. If you need a login, use **Reset root password** in DigitalOcean. Root can then log in at the console only; SSH still refuses it.
4. Inspect `cloud-init status --long`, `ufw status` and `sshd -t`, and repair the cause. Do not enable password or root SSH.
5. Lock root again with `passwd -l root` before you log out.

### Stale lock or lost state

The state file is `INSTALLATION_ID/terraform.tfstate` in your state bucket. It tells the workflow which resources are yours.

- **Stale lock.** Confirm that no run is active or queued. Then delete only `INSTALLATION_ID/terraform.tfstate.tflock` in the bucket and start a new run. Never delete a lock while a run is active.
- **Lost or damaged state.** Stop all runs. Set the routine key as `AWS_ACCESS_KEY_ID` and `AWS_SECRET_ACCESS_KEY` in your shell, list the versions, and copy the last good one over the current file. State contains private details, so keep it out of logs and chats.

  ```bash
  export AWS_REQUEST_CHECKSUM_CALCULATION=when_required AWS_RESPONSE_CHECKSUM_VALIDATION=when_required
  SPACES="aws s3api --endpoint-url https://ams3.digitaloceanspaces.com --region us-east-1"
  $SPACES list-object-versions --bucket STATE_BUCKET --prefix INSTALLATION_ID/terraform.tfstate
  $SPACES copy-object --bucket STATE_BUCKET --key INSTALLATION_ID/terraform.tfstate \
    --copy-source "STATE_BUCKET/INSTALLATION_ID/terraform.tfstate?versionId=VERSION_ID"
  ```

  Run **plan** and compare the counts with what exists before any **apply**. This recovery has not been tested against a live bucket.

## Teardown

Destroying the server permanently deletes its events, dashboard settings and quarantine. Nothing is backed up.

1. Delete all manual firewall rules. If you can, stop the stack with `sudo systemctl stop aethyrtrap-check.timer aethyrtrap.service`.
2. Run **destroy** with its confirmation. **Expected:** `Validated destroy completed`. If the VPC is still in use for a moment after the Droplet goes, wait a few minutes and start a new **destroy**.
3. In DigitalOcean, confirm that the Droplet, firewall, VPC and tag named `aethyrtrap-mytrap` are gone. Check for snapshots, volumes, reserved addresses or backups that you added by hand.

What remains until you remove it:

| Item | Contains | To remove |
| --- | --- | --- |
| State bucket | Records of the destroyed resources, including old versions | Delete the bucket after step 3. Do not delete it while resources exist. |
| Telemetry bucket, if you used one | Redacted events | Delete the bucket. |
| API tokens and Spaces keys | Access to your account | Delete all of them in DigitalOcean. |
| GitHub environments | Secrets | Delete the environments. |
| Spaces subscription | Nothing | Cancel it if nothing else uses it. Deleting buckets may not end the charge. |
| Your computer | SSH key, release archives, saved password | Delete what you no longer need. |

4. Check the billing page a day later, and the next invoice, for unexpected charges.

## Optional features

Finish sections 1 to 6 first. Each feature adds risk and is off by default.

### Public sensors

**Before you start:** read [privacy duties](SECURITY.md#data-you-collect) and [hosting terms](SECURITY.md#hosting-terms) and record your decisions.

**Enable the sensors with the firewall still closed**

1. Open a management window. Run `sudoedit /opt/aethyrtrap/.env` and add:

   ```dotenv
   PUBLIC_SENSORS_ENABLED=true
   COMPOSE_FILE=compose.yaml:compose.sensor.yaml
   COMPOSE_PROFILES=ssh
   ```

   Leave out `COMPOSE_PROFILES=ssh` to run without Cowrie.

2. Run `sudo bash /opt/aethyrtrap/scripts/bootstrap.sh`. **Expected:** `opencanary` joins the running services. The ports are now published by the server and only the cloud firewall keeps them closed. The synthetic check refuses to run in this mode.

**Test from your own address**

3. In the cloud firewall, add TCP rules for the ports you plan to open, with only `YOUR_IPV4/32` as the source.
4. Connect to each service. For SSH, use a made-up password and type a harmless command such as `pwd`. Never use real credentials.
5. In **Honeypot Sensors**, confirm that your real public address appears and your test password does not.
6. Check that sensors cannot connect out. **Expected:** both commands report an error.

   ```bash
   cd /opt/aethyrtrap
   sudo docker compose exec -T opencanary python -c 'import socket; socket.create_connection(("1.1.1.1", 443), 5)'
   sudo docker compose exec -T opencanary python -c 'import socket; socket.getaddrinfo("example.com", 443)'
   sudo nft list table inet honeypot_edge
   ```

7. Rehearse the [emergency shutdown](#emergency-shutdown), recover, and reboot once. Then delete all temporary rules.

**Open to the internet**

8. Run **plan**, then **apply**, with `public_sensor_ports` set to a JSON list such as `["22","80"]`. Supported ports are 22, 80, 1433, 3306, 3389 and 6379. Use the same list for every later apply, because the default `[]` closes them.
9. Confirm that the cloud firewall shows exactly those ports. Watch traffic, disk use and cost closely for the first days.

To turn off one OpenCanary service, set its `.enabled` value to `false` in `/var/lib/aethyrtrap/opencanary.conf` and restart `aethyrtrap.service`. To go back to the closed baseline, run **apply** with `[]`, remove the lines from step 1, and run the bootstrap again. Then run `sudo docker rm -f aethyrtrap-opencanary-1` to remove the leftover container.

### Event storage in Spaces

Stores Loki data in a bucket instead of only on the server. It may add storage cost.

1. Create a second private AMS3 bucket for telemetry, separate from the state bucket. Keep versioning off so that the 30-day deletion works.
2. Create a **Limited access** key with **Read/Write/Delete** on that bucket only.
3. On the server, run `sudo install -m 0600 /dev/null /etc/aethyrtrap/loki-spaces.env`, then `sudoedit /etc/aethyrtrap/loki-spaces.env`:

   ```dotenv
   LOKI_SPACES_ENDPOINT=https://ams3.digitaloceanspaces.com
   LOKI_SPACES_BUCKET=TELEMETRY_BUCKET
   LOKI_SPACES_FROM=YYYY-MM-DD
   AWS_ACCESS_KEY_ID=KEY_ID
   AWS_SECRET_ACCESS_KEY=SECRET_KEY
   ```

   Set `LOKI_SPACES_FROM` to tomorrow's UTC date and never change it. Earlier events stay readable from the server's disk.

4. In `/opt/aethyrtrap/.env`, add `compose.spaces.yaml` to the end of `COMPOSE_FILE`. For a closed server, use `COMPOSE_FILE=compose.yaml:compose.spaces.yaml`.
5. Run the bootstrap. After the start date, confirm that objects appear in the bucket and that dashboards still load.

Recent events and indexes still live on the server, so the bucket is not a complete backup. Automated tests check this configuration file but not a real bucket.

### Remote sensor

Lets a second server send redacted events to this one. This is an advanced feature without an end-to-end test. The infrastructure workflow creates only one server per repository, so you must provide and secure the second one.

**On the main server**

1. Get a hostname and TLS certificate. Put `tls.crt`, `tls.key` and `users.caddy` in `/etc/aethyrtrap/gateway`. The gateway runs as user and group 997 and needs to read them; nobody else does.
2. Create one password per sensor. Hash it with the `caddy hash-password` command, and add a line with the username and hash to `users.caddy`.
3. Add `compose.gateway.yaml` to `COMPOSE_FILE` and run the bootstrap.
4. In the cloud firewall, allow TCP 443 from the remote sensor's address only. Each **apply** removes this rule, so add it again afterwards.
5. Check that a request without a password gets HTTP 401 on the push path, and that any other path gets 404.

**On the remote sensor**

1. Use Ubuntu 24.04 on amd64 with a firewall that is closed by default. Install the same release with `bootstrap.sh --stage`.
2. Put the sensor's password in `/etc/aethyrtrap/ingest-password`, readable only by user 473.
3. Add these lines to `/opt/aethyrtrap/.env`, replacing the existing `SENSOR_ID` and `SENSOR_REGION`, and run the bootstrap.

   ```dotenv
   PUBLIC_SENSORS_ENABLED=true
   REMOTE_SENSOR=true
   COMPOSE_FILE=compose.yaml:compose.sensor.yaml:compose.remote-sensor.yaml
   COMPOSE_PROFILES=ssh
   SENSOR_ID=sensor-2
   SENSOR_REGION=REGION
   LOKI_PUSH_URL=https://GATEWAY_HOSTNAME/loki/api/v1/push
   LOKI_PUSH_USERNAME=sensor-2
   ```

The gateway checks the password but not the sensor name in each event, so a compromised sensor could send false events under another name.

## Operator checklist

**Before apply**

- [ ] I read [SECURITY.md](SECURITY.md) and checked current prices.
- [ ] `operator.json` is valid and names me and my repository.
- [ ] All environments allow only `main`, and secrets are stored per environment.
- [ ] The state bucket is private and versioned, and the temporary key is deleted.
- [ ] **plan** showed exactly four creations.

**After installation**

- [ ] The firewall has no inbound rules after I closed the management window.
- [ ] The synthetic check passed and I saw the events in Grafana.
- [ ] The stack came back after a reboot.
- [ ] I know how to do an [emergency shutdown](#emergency-shutdown).

**Before opening a sensor**

- [ ] I recorded my privacy and hosting decisions.
- [ ] I tested from my own address, including blocked outbound access.

**After teardown**

- [ ] All four resources, both keys, all tokens and unused buckets are gone.
- [ ] The next invoice shows no unexpected charge.
