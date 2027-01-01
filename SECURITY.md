# Security and privacy

## Report a vulnerability

Use **Security → Report a vulnerability** on this repository if GitHub shows that option. Otherwise open an issue that says only that you need a private contact. Do not put vulnerability details, credentials, addresses or telemetry in a public issue.

Report problems in your own installation to yourself: this project has no access to your server or data.

## Who can change your installation

`operator.json` on your `main` branch is the trust record. The workflow refuses to run unless all of these hold:

- The run was started by hand on `main`, in the repository named in the file.
- The person who started it has the numeric GitHub user ID in the file.
- It is the first attempt. Re-running an old run is refused.
- The typed confirmation matches the operation and installation.
- `main` has not moved since the run started. This is checked again just before a change.

The public project ships without `operator.json`, so a new copy cannot deploy. A fork of your repository inherits the file but has a different name, so it is refused too.

Anyone who can push to your `main` branch can change these rules. Protect `main` and the environments, and give write access only to people you trust with your DigitalOcean account. Pull request checks run with read-only permissions and no deployment credentials.

Each apply or destroy makes a fresh plan, checks it and runs exactly that plan. Apply rejects deletions, replacements, paid options, other sizes and any open port you did not select. Destroy accepts only the four resources tracked for your installation. Plans, state and raw tool output stay out of the logs.

## Containment

- **Closed baseline.** Cowrie has no network, so nothing can reach it or be reached from it. Grafana listens on `127.0.0.1` only. Loki and Alloy publish no ports.
- **Cloud firewall.** It has no inbound rules by default. You add a rule for your own address while you need SSH, then delete it.
- **Server login.** SSH uses port 22222 with keys only. Root and password logins are off.
- **Containers.** They run without root, privileges or Linux capabilities, on read-only filesystems with memory, CPU and process limits. None can use the Docker socket.
- **Published sensors.** When you enable them, packet filter rules let the sensors only answer inbound connections. They cannot open connections to the internet, the server or the dashboards.

The server itself can reach the internet for DNS, time and HTTP(S), which updates and image downloads need.

A container escape would expose the server and its stored data. Keep the server dedicated to this project, with no shared credentials or private network links. If you suspect an escape, [close everything](DEPLOYMENT.md#emergency-shutdown), replace the credentials and rebuild.

## Quarantine

Files that attackers upload are kept in a 256 MiB store that is mounted so nothing in it can run. Each transfer is limited to 10 MiB. Files are deleted after 7 days, or earlier when the store is nearly full. Dashboards show hashes and names only. Attempted downloads fail because sensors have no outbound access.

Never run, copy or share these files. AethyrTrap does not fetch, analyse or submit samples.

## Data you collect

Passwords, Redis arguments and file contents are never sent to Loki. Recognisable tokens, keys and credentials in commands and links are redacted, but unusual or disguised secrets can survive. Usernames sometimes contain a password typed by mistake. Treat everything stored as sensitive and as untrusted text: never run a captured command or open a captured link.

IP addresses, usernames and commands can be personal data. Before you open a sensor, decide and record why you collect them, your lawful basis, how long you keep them and how you will handle requests and incidents. Hosting in the EU does not settle this. If you need certainty, get legal advice.

Events are kept for 30 days. AethyrTrap sends no telemetry to this project or to analytics services.

## Hosting terms

Read the [DigitalOcean Acceptable Use Policy](https://www.digitalocean.com/legal/acceptable-use-policy) before you open a sensor. It does not clearly say whether public honeypots, or keeping files left by attackers, are allowed. This project has no confirmation from DigitalOcean. Ask them if you need certainty, keep your abuse contact current, and close the sensor if they object.
