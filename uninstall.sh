#!/usr/bin/env bash
# Remove the Remota agent. Keeps the device id under /var/lib/remota-agent by default.
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "run as root (sudo)" >&2; exit 1; }

PURGE=0
[[ "${1:-}" == "--purge" ]] && PURGE=1

systemctl disable --now remota-agent 2>/dev/null || true
rm -f /etc/systemd/system/remota-agent.service /etc/remota-agent.env /usr/local/bin/remota-agent
systemctl daemon-reload

if [[ $PURGE -eq 1 ]]; then
	rm -rf /var/lib/remota-agent
	userdel remota-agent 2>/dev/null || true
	echo "Removed remota-agent and its state (device id)."
else
	echo "Removed remota-agent. State kept at /var/lib/remota-agent (device id)."
	echo "Run with --purge to also delete the device id and the service user."
fi
