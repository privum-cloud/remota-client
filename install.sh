#!/usr/bin/env bash
# Remota agent installer — run on the machine you want to reach remotely (behind NAT).
# Outbound-only: the agent dials your self-hosted relay over wss (443); no inbound ports.
#
#   sudo ./install.sh --relay wss://relay.privum.cloud --token <ENROLLMENT_TOKEN> --name "Cliente X"
#
# The token is the relay's REMOTA_ENROLL_TOKEN (ask your Remota admin).
set -euo pipefail

RELAY=""; TOKEN=""; NAME="$(hostname)"; CAPS="cli"
while [[ $# -gt 0 ]]; do
	case "$1" in
		--relay) RELAY="${2:-}"; shift 2;;
		--token) TOKEN="${2:-}"; shift 2;;
		--name)  NAME="${2:-}"; shift 2;;
		--capabilities) CAPS="${2:-}"; shift 2;;
		-h|--help) grep '^#' "$0" | sed 's/^# \{0,1\}//'; exit 0;;
		*) echo "unknown arg: $1" >&2; exit 1;;
	esac
done

[[ -n "$RELAY" && -n "$TOKEN" ]] || {
	echo "usage: sudo ./install.sh --relay wss://relay.privum.cloud --token <TOKEN> [--name <label>]" >&2
	exit 1
}
[[ $EUID -eq 0 ]] || { echo "run as root (sudo)" >&2; exit 1; }

HERE="$(cd "$(dirname "$0")" && pwd)"
ARCH="$(uname -m)"
BIN="$HERE/bin/remota-agent-linux-$ARCH"
[[ -x "$BIN" ]] || { echo "no agent binary for arch '$ARCH' at $BIN" >&2; exit 1; }

# Unprivileged service user + state dir (persists the random device id).
id remota-agent &>/dev/null || useradd --system --no-create-home --shell /usr/sbin/nologin remota-agent
install -Dm755 "$BIN" /usr/local/bin/remota-agent
install -d -o remota-agent -g remota-agent -m 750 /var/lib/remota-agent

# Config (token kept out of the unit; 600 root).
umask 077
cat >/etc/remota-agent.env <<EOF
REMOTA_RELAY=$RELAY
REMOTA_TOKEN=$TOKEN
REMOTA_NAME=$NAME
REMOTA_CAPS=$CAPS
EOF
chmod 600 /etc/remota-agent.env

cat >/etc/systemd/system/remota-agent.service <<'EOF'
[Unit]
Description=Remota agent (self-hosted remote support)
After=network-online.target
Wants=network-online.target

[Service]
User=remota-agent
EnvironmentFile=/etc/remota-agent.env
ExecStart=/usr/local/bin/remota-agent --relay ${REMOTA_RELAY} --token ${REMOTA_TOKEN} --name ${REMOTA_NAME} --capabilities ${REMOTA_CAPS} --state-dir /var/lib/remota-agent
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

systemctl daemon-reload
systemctl enable --now remota-agent

# Give it a moment to generate/persist the device id and register.
for _ in 1 2 3 4 5 6 7 8 9 10; do [[ -s /var/lib/remota-agent/agent-id ]] && break; sleep 0.5; done

echo
echo "==============================================================="
echo " Remota agent installed and running (systemd: remota-agent)."
echo " Device ID:  $(cat /var/lib/remota-agent/agent-id 2>/dev/null || echo '(starting…)')"
echo " Name:       $NAME"
echo " Relay:      $RELAY"
echo "==============================================================="
echo " Give the Device ID to the operator — they connect from the Remota app."
echo " Logs: journalctl -u remota-agent -f"
