#!/usr/bin/env bash
# Remota agent installer — run on the machine you want to reach remotely (behind NAT).
# Outbound-only: the agent dials your self-hosted relay over wss (443); no inbound ports.
#
#   sudo ./install.sh --relay wss://relay.example.com --token <ENROLLMENT_TOKEN> --name "Client X"
#
# Options:
#   --relay URL           relay base URL (required), e.g. wss://relay.example.com
#   --token TOKEN         the relay's REMOTA_ENROLL_TOKEN (required). The token ends up in a
#                         0600 file, never in the service's command line. To keep it out of
#                         *this* command line too, export REMOTA_TOKEN instead of passing it:
#                           sudo --preserve-env=REMOTA_TOKEN ./install.sh --relay ...
#   --name LABEL          label shown in the Remota app (default: the hostname)
#   --allow LIST          comma-separated host:port targets the agent may connect to on the
#                         operator's behalf (default: 127.0.0.1:22, this machine's SSH server).
#                         "*" stands for any host or any port. Examples:
#                           --allow 127.0.0.1:22,127.0.0.1:5900      SSH and a local VNC server
#                           --allow 192.168.1.20:3389                one LAN host
#   --capabilities LIST   advertised capabilities (default: cli)
#   --stage-dir DIR       write the files under DIR instead of /, and touch no user, no
#                         service and no running system (for packagers and for testing)
#
# Running it again over an existing installation upgrades it: the binary, the unit and the
# config are replaced, the service is restarted, and the device id and device key under
# /var/lib/remota-agent are kept.
set -euo pipefail

die() { echo "install.sh: $*" >&2; exit 1; }

RELAY=""; TOKEN="${REMOTA_TOKEN:-}"; NAME="$(hostname)"; CAPS="cli"; ALLOW="127.0.0.1:22"; STAGE=""
while [[ $# -gt 0 ]]; do
	case "$1" in
		--relay)        [[ $# -ge 2 ]] || die "--relay needs a value"; RELAY="$2"; shift 2;;
		--token)        [[ $# -ge 2 ]] || die "--token needs a value"; TOKEN="$2"; shift 2;;
		--name)         [[ $# -ge 2 ]] || die "--name needs a value"; NAME="$2"; shift 2;;
		--allow)        [[ $# -ge 2 ]] || die "--allow needs a value"; ALLOW="$2"; shift 2;;
		--capabilities) [[ $# -ge 2 ]] || die "--capabilities needs a value"; CAPS="$2"; shift 2;;
		--stage-dir)    [[ $# -ge 2 ]] || die "--stage-dir needs a value"; STAGE="${2%/}"; shift 2;;
		-h|--help)      sed -n '2,/^set -euo/{/^set -euo/d;s/^# \{0,1\}//;p}' "$0"; exit 0;;
		*) die "unknown argument: $1";;
	esac
done

[[ -n "$RELAY" && -n "$TOKEN" ]] || die "usage: sudo ./install.sh --relay wss://relay.example.com --token <TOKEN> [--name <label>] [--allow host:port,...]"
[[ -n "$ALLOW" ]] || die "--allow must not be empty (use the default 127.0.0.1:22, or list the targets)"
[[ -n "$STAGE" || $EUID -eq 0 ]] || die "run as root (sudo)"

# Values are written into a systemd EnvironmentFile: a line break would start a new variable.
for v in "$RELAY" "$TOKEN" "$NAME" "$ALLOW" "$CAPS"; do
	[[ "$v" != *[$'\n\r']* ]] || die "values must not contain line breaks"
done

HERE="$(cd "$(dirname "$0")" && pwd)"
ARCH="$(uname -m)"
BIN_NAME="remota-agent-linux-$ARCH"
BIN="$HERE/bin/$BIN_NAME"
[[ -f "$BIN" ]] || die "no agent binary for arch '$ARCH' at $BIN"

BIN_DST="$STAGE/usr/local/bin/remota-agent"
ENV_DST="$STAGE/etc/remota-agent.env"
UNIT_DST="$STAGE/etc/systemd/system/remota-agent.service"
STATE_DIR="/var/lib/remota-agent"

# Verify the binary against bin/SHA256SUMS before installing it. Work on a private copy so the
# file that was checked is the file that gets installed.
SCRATCH="$(mktemp -d)"
trap 'rm -rf "$SCRATCH"' EXIT
command -v sha256sum >/dev/null || die "sha256sum not found; cannot verify the agent binary"
[[ -f "$HERE/bin/SHA256SUMS" ]] || die "bin/SHA256SUMS is missing; refusing to install an unverified binary"
SUM_LINE="$(grep -F -- "  $BIN_NAME" "$HERE/bin/SHA256SUMS" || true)"
[[ -n "$SUM_LINE" ]] || die "bin/SHA256SUMS has no entry for $BIN_NAME; refusing to install an unverified binary"
cp -- "$BIN" "$SCRATCH/$BIN_NAME"
(cd "$SCRATCH" && printf '%s\n' "$SUM_LINE" | sha256sum --check --status -) \
	|| die "checksum mismatch for $BIN_NAME: the binary does not match bin/SHA256SUMS; refusing to install it"
echo "Binary checksum OK ($BIN_NAME)."

# systemd EnvironmentFile value: double-quoted, so spaces, '#', quotes and leading or trailing
# blanks survive; backslash and double quote are escaped.
envq() {
	local v="$1"
	v="${v//\\/\\\\}"
	v="${v//\"/\\\"}"
	printf '"%s"' "$v"
}

if [[ -z "$STAGE" ]]; then
	# Unprivileged service user + state dir (persists the device id and the device key).
	id remota-agent &>/dev/null || useradd --system --no-create-home --shell /usr/sbin/nologin remota-agent
	install -d -o remota-agent -g remota-agent -m 750 "$STATE_DIR"
else
	install -d -m 750 "$STAGE$STATE_DIR"
fi

# install(1) replaces the destination file instead of writing into it, so this is fine while
# the old agent is still running.
install -Dm755 "$SCRATCH/$BIN_NAME" "$BIN_DST"

# Config: the token lives here (0600, root) and is read by the agent from its environment.
install -d "$(dirname "$ENV_DST")"
(
	umask 077
	cat >"$ENV_DST.new" <<EOF
REMOTA_RELAY=$(envq "$RELAY")
REMOTA_TOKEN=$(envq "$TOKEN")
REMOTA_NAME=$(envq "$NAME")
REMOTA_CAPS=$(envq "$CAPS")
REMOTA_ALLOW=$(envq "$ALLOW")
EOF
)
chmod 600 "$ENV_DST.new"
mv -f "$ENV_DST.new" "$ENV_DST"

# No --token here: the agent reads REMOTA_TOKEN (and REMOTA_ALLOW) from the environment that
# EnvironmentFile= provides, so neither shows up in `ps`. ${VAR} is not word-split by systemd,
# so a name with spaces stays one argument; --name=... also keeps a name starting with '-' safe.
install -d "$(dirname "$UNIT_DST")"
cat >"$UNIT_DST" <<'EOF'
[Unit]
Description=Remota agent (self-hosted remote support)
After=network-online.target
Wants=network-online.target

[Service]
User=remota-agent
EnvironmentFile=/etc/remota-agent.env
ExecStart=/usr/local/bin/remota-agent --relay=${REMOTA_RELAY} --name=${REMOTA_NAME} --capabilities=${REMOTA_CAPS} --state-dir=/var/lib/remota-agent
Restart=always
RestartSec=3
# hardening
NoNewPrivileges=true
ProtectSystem=strict
ReadWritePaths=/var/lib/remota-agent
ProtectHome=true
PrivateTmp=true
RestrictAddressFamilies=AF_INET AF_INET6
LockPersonality=true
RestrictRealtime=true

[Install]
WantedBy=multi-user.target
EOF

chmod 644 "$UNIT_DST"

if [[ -n "$STAGE" ]]; then
	echo "Staged under $STAGE (no user created, no service touched)."
	exit 0
fi

systemctl daemon-reload
systemctl enable remota-agent
# restart, not just --now: on an upgrade the service is already running the old binary.
systemctl restart remota-agent

# Give it a moment to generate/persist the device id and register.
for _ in 1 2 3 4 5 6 7 8 9 10; do
	[[ -s "$STATE_DIR/agent-id" && -s "$STATE_DIR/device-key" ]] && break
	sleep 0.5
done

echo
echo "==============================================================="
echo " Remota agent installed and running (systemd: remota-agent)."
echo " Device ID:  $(cat "$STATE_DIR/agent-id" 2>/dev/null || echo '(starting…)')"
echo " Name:       $NAME"
echo " Relay:      $RELAY"
echo " Reachable:  $ALLOW"
echo "==============================================================="
echo " Give the Device ID to the operator — they connect from the Remota app."
echo " The agent connects only to the targets listed under 'Reachable'; anything else is"
echo " refused, whatever the relay asks. Change them with --allow and re-run this script."
echo " Logs: journalctl -u remota-agent -f"
