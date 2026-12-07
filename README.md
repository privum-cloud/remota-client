# Remota agent (client)

The **Remota agent** runs on a Linux machine you want to reach for remote support, and dials
**out** to your self-hosted **Remota relay** over `wss` (443). No public IP, no inbound ports —
the machine becomes reachable from the Remota app even behind NAT. Self-hosted alternative to
remote.it / AnyDesk / RustDesk.

```
 Remota app  ──wss/443──►  relay.privum.cloud  ◄──wss/443──  this agent  ──►  local sshd / service
 (operator)                (your relay)                       (behind NAT)
```

## Install (on the target machine)

Copy this folder to the machine (or `git clone`), then:

```bash
sudo ./install.sh \
  --relay wss://relay.example.com \
  --token <ENROLLMENT_TOKEN> \
  --name "Client X"
```

- `--token` is the relay's enrollment secret (ask your Remota admin).
- `--name` is a human label shown in the app (optional; defaults to the hostname). Spaces and
  quotes are fine.
- `--allow` is the list of targets the agent may reach (see below; optional).

The installer verifies the binary, then sets up a hardened `systemd` service (`remota-agent`)
running as an unprivileged user, and prints the **Device ID** — a random, persisted address
(AnyDesk-style, e.g. `1994-6028-2938`) — and the targets the agent can reach. Give the ID to the
operator; they connect from the Remota app.

```
journalctl -u remota-agent -f      # logs
sudo ./uninstall.sh                # remove (keeps the device id and device key)
sudo ./uninstall.sh --purge        # remove everything, including the id, the key and the service user
```

### What the agent may connect to: `--allow`

The relay tells the agent which `host:port` to open, and the relay's brokering endpoint is gated
only by source IP. So the machine's owner, not the caller, decides what is reachable: the agent
connects **only** to the targets on its `--allow` list and refuses everything else, whatever the
relay asks (it logs `refused host:port — not in --allow`).

The default is `127.0.0.1:22` — this machine's own SSH server. Widen it deliberately, with a
comma-separated list; `*` stands for any host or any port:

```bash
# SSH plus a VNC server on this machine (VNC on 5900)
sudo ./install.sh --relay wss://relay.example.com --token <TOKEN> \
  --allow 127.0.0.1:22,127.0.0.1:5900

# one more host on the machine's LAN (e.g. a Windows box for RDP)
sudo ./install.sh --relay wss://relay.example.com --token <TOKEN> \
  --allow 127.0.0.1:22,192.168.1.20:3389
```

`*:*` makes the machine a jump point into its whole network; do that only if you mean it. The
list lives in `/etc/remota-agent.env` as `REMOTA_ALLOW`; change it by re-running the installer.
Note that the agent only *permits* a target — a VNC or RDP service still has to be running there.

### The token no longer appears in `ps`

The enrollment token is stored in `/etc/remota-agent.env` (mode 0600, root) and the service reads it
from its environment (`REMOTA_TOKEN`); it is not on the agent's command line, where every local
user could read it with `ps`. To keep it out of the *installer's* command line too, export it
instead of passing `--token`:

```bash
export REMOTA_TOKEN=<ENROLLMENT_TOKEN>
sudo --preserve-env=REMOTA_TOKEN ./install.sh --relay wss://relay.example.com --name "Client X"
```

### Device key

On first run the agent generates a random secret, `/var/lib/remota-agent/device-key` (mode 0600,
owned by the service user), and presents it with its device id when it registers. The relay binds
the id to that key and from then on refuses any other key for the same id, and refuses to register
an id that is already online. What this protects: another machine that holds the shared enrollment
token cannot register under this machine's id and receive the sessions meant for it.

Limits, honestly: the relay keeps the bindings in memory, so a relay restart forgets them until the
agent reconnects; and agents built before device keys existed present none, so they are not
protected. Keep the key with the id: `--purge` deletes both.

### Verifying the binary

`bin/SHA256SUMS` lists the checksum of the shipped binary, and `install.sh` runs `sha256sum --check`
on it before installing anything. If the file is missing, has no entry for your architecture, or
does not match, the installer stops with an error. To check by hand: `cd bin && sha256sum -c SHA256SUMS`.

This catches a damaged or half-copied download, and a binary swapped without the sums file. It
does **not** prove the repository itself is trustworthy — the sums come from the same place as the
binary. For that, rebuild it from source (below) and compare.

### Upgrading an existing installation

Get the new version of this repository and run the installer again with the same options:

```bash
git pull
sudo ./install.sh --relay wss://relay.example.com --token <TOKEN> --name "Client X"
```

It replaces the binary, the unit and `/etc/remota-agent.env`, reloads systemd and **restarts** the
service so the new binary takes effect. The device id and the device key in
`/var/lib/remota-agent` are kept, so the machine keeps its identity. You must pass the options
again (including `--allow`, or the default `127.0.0.1:22` applies): the installer rewrites the
config from them and does not read the old file.

Upgrading from a version that predates `--allow`: that agent connected to whatever the relay asked
for. After the upgrade it reaches only `127.0.0.1:22` unless you pass `--allow`, so add the
targets you rely on (for example `127.0.0.1:5900`).

Agent and relay can be upgraded independently. A new agent against an older relay works (the relay
ignores the extra `device_key` field, so there is just no binding), and an older agent against a
newer relay works too (it presents no key and registers as before). The device-key binding only
takes effect when both are new, so upgrade the relay as well.

## What it is / isn't

- **Encryption:** the tunnel is TLS (`wss`) end to the relay; the relay bridges raw bytes to the
  agent over a second TLS leg. Traffic is encrypted in transit.
- **Device ID:** a routing address (not the encryption). It's random and persisted in
  `/var/lib/remota-agent/agent-id` so it's stable across restarts.
- **Authorization today:** enrollment token (agent→relay) + a relay-side IP gate on session
  brokering + single-use per-session tokens + the agent's own `--allow` list. A per-device
  password / accept-prompt (so knowing the ID isn't enough) is on the roadmap.

## Capabilities

`--capabilities cli` (default) advertises command-line (SSH) access. Screen (VNC) capability is
on the roadmap (the agent will tunnel to a local `x11vnc`); until then, tunnelling to a VNC
server is a matter of adding its port to `--allow`.

## Build from source (and check the shipped binary)

The agent source lives in the Remota monorepo (`server/agent`). The binary in `bin/` was built
from monorepo commit

```
fbb840bf37db3f260a271dfe4a2e56f765c48724
```

(`github.com/privum-cloud/remota`), with a static musl build. The `--remap-path-prefix` flags keep
the builder's home directory and checkout path out of the binary:

```bash
sudo apt install -y musl-tools
rustup target add x86_64-unknown-linux-musl
git clone https://github.com/privum-cloud/remota && cd remota
git checkout fbb840bf37db3f260a271dfe4a2e56f765c48724
cd server
RUSTFLAGS="--remap-path-prefix=$HOME/.cargo=/cargo --remap-path-prefix=$HOME/.rustup=/rustup --remap-path-prefix=$(cd .. && pwd)=/src" \
CC_x86_64_unknown_linux_musl=musl-gcc \
  cargo build --release --locked --target x86_64-unknown-linux-musl -p remota-agent
# -> target/x86_64-unknown-linux-musl/release/remota-agent
sha256sum target/x86_64-unknown-linux-musl/release/remota-agent
```

Compare that hash with `bin/SHA256SUMS`. The shipped binary was built with rustc 1.96.0 and
`musl-gcc` from Ubuntu 24.04; rebuilding from two different checkout paths on that setup gave the
same hash. Another toolchain or linker version may well produce a different one, which is a reason
to look, not proof of tampering. The repository pins no toolchain, only `Cargo.lock` (hence
`--locked`).

## License

AGPL-3.0-only. See [LICENSE](LICENSE).
