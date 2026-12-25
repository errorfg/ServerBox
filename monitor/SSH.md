# Monitor over SSH

Run a single copy of `server_box_monitor` on a Unix collector that can already reach the SSH targets. The collector runs ServerBox's status and extended status probes over OpenSSH, with a persistent control socket per host. It uses Monitor's platform parser, metric conversion, SQLite history and HTTP protocol. A local host uses Monitor's native sampler. No service or script is installed on the remote hosts.

## Configure a collector

Use a private directory readable only by the service account. Supply a known-hosts file with host keys already verified for the target IP addresses and ports. Paths are relative to the configuration file unless absolute. The example uses documentation addresses and placeholders.

```json
{
  "listen": "127.0.0.1:19000",
  "stateDir": "state",
  "knownHosts": "known_hosts",
  "intervalSeconds": 10,
  "timeoutSeconds": 15,
  "hosts": [
    {
      "id": "web-1",
      "name": "Web",
      "platform": "linux",
      "address": "192.0.2.10:22",
      "user": "observer",
      "keyFile": "observer.key",
      "passwordHash": "<bcrypt hash for this host's Monitor password>"
    }
  ]
}
```

Use a unique ID per host (1–64 ASCII letters, digits, hyphens or underscores). IDs identify both URLs and history directories. Keep each ID attached to its original machine. Choose `linux`, `bsd`, `macos`, `windows` or `local`. Omit SSH fields for `local`. The remote account needs a working shell and permission to read the metrics. A target without a key file uses OpenSSH's default identities. The collector ignores SSH configuration files and refuses unknown host keys.

Generate a separate password for each Monitor endpoint in your password manager. To obtain its bcrypt hash interactively, run `htpasswd -nBC 10 monitor` and copy the text after `monitor:` to `passwordHash`. Keep passwords, identities, state and configuration outside the source tree.

```sh
server_box_monitor ssh --config monitor.json --check
server_box_monitor ssh --config monitor.json
```

The check samples each host twice and opens no listener. The service binds only to loopback. Expose that listener through a private HTTPS reverse proxy that preserves the path and Authorization header. Restrict access to intended devices. Each host has its own login, signing secret and database. The service uses the existing cleanup scheduler with a one-day retention target and a 64 MiB size target per host.

## Use one card per host

Add a direct Monitor route to the **existing** server, with a base URL such as `https://monitor.example.org/ssh-monitor/hosts/web-1` and its corresponding Monitor password. Keep the existing SSH route and hops enabled. The reserved path selects Monitor for status and history, even when SSH appears first. In this fork, loss of the collector does not start SSH polling from the client. Terminal, file and forwarding operations keep using SSH.

The app provisions scoped widget credentials on each device. The widget's own process must be able to reach the HTTPS address. Supported endpoints under each base are health, login, capabilities, status, current metrics, history and widget/watch credential issuance and revocation. This mode does not expose command, file, relay, administrative or web panel endpoints. The regular single-host Monitor mode is unchanged.
