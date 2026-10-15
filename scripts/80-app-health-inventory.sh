#!/usr/bin/env bash
# Read-only hub/CRD/fleet/device inventory for rollout-app-health investigation.
set -euo pipefail

# shellcheck disable=SC1091
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

SSH_KEY_PATH="${HOME}/.ssh/rhem-os-rollout-lab"

oc_bearer_token() {
  local token pwfile api
  token="$(oc whoami -t 2>/dev/null || true)"
  if [[ -n "$token" ]] && oc whoami >/dev/null 2>&1; then
    echo "$token"
    return 0
  fi
  pwfile="$(dirname "${KUBECONFIG}")/kubeadmin-password"
  [[ -f "$pwfile" ]] || return 1
  api="$(oc whoami --show-server 2>/dev/null || true)"
  [[ -n "$api" ]] || return 1
  oc login "$api" -u kubeadmin -p "$(<"$pwfile")" --insecure-skip-tls-verify >/dev/null 2>&1 || return 1
  oc whoami -t 2>/dev/null || true
}

flightctl_login() {
  local token
  token="$(oc_bearer_token || true)"
  [[ -n "$token" ]] || die "no OpenShift bearer token (oc login or kubeadmin-password beside KUBECONFIG)"
  flightctl login "$FLIGHTCTL_API" --token "$token" --insecure-skip-tls-verify >/dev/null
}

write_meta() {
  mkdir -p "$OUT"
  {
    echo "collected_at_utc=$(ts)"
    echo "FLEET_NAME=${FLEET_NAME:-}"
    echo "DEVICE_NAME=${DEVICE_NAME:-}"
    echo "FLIGHTCTL_API=$FLIGHTCTL_API"
    echo "DEVICE_SSH_SET=$([[ -n "${DEVICE_SSH:-}" && "${DEVICE_SSH:-}" != *REPLACE_ME* ]] && echo yes || echo no)"
  } >"$OUT/meta.env"
}

collect_hub_versions() {
  local hub="$OUT/hub"
  mkdir -p "$hub"

  helm list -n flightctl >"$hub/helm-list.txt" 2>&1 || true
  oc get csv -n flightctl >"$hub/csv-list.txt" 2>&1 || true
  flightctl version >"$hub/flightctl-version.txt" 2>&1 || true
  oc get deploy -n flightctl -o wide >"$hub/deployments-wide.txt" 2>&1 || true
}

collect_crds() {
  local crd="$OUT/crd"
  mkdir -p "$crd"

  oc get crd fleets.flightctl.io -o yaml >"$crd/fleets.flightctl.io.yaml" 2>"$crd/fleets.flightctl.io.err" || true
  oc get crd devices.flightctl.io -o yaml >"$crd/devices.flightctl.io.yaml" 2>"$crd/devices.flightctl.io.err" || true

  {
    [[ -f "$crd/fleets.flightctl.io.err" ]] && cat "$crd/fleets.flightctl.io.err"
    [[ -f "$crd/devices.flightctl.io.err" ]] && cat "$crd/devices.flightctl.io.err"
  } >"$crd/crd-fetch-notes.txt" 2>/dev/null || true

  if [[ ! -s "$crd/fleets.flightctl.io.yaml" ]]; then
    echo "fleets.flightctl.io CRD not found on hub Kubernetes API (see crd-fetch-notes.txt)" \
      >"$crd/README.txt"
  fi
}

collect_flightctl_resources() {
  local fc="$OUT/flightctl"
  mkdir -p "$fc"

  local fleet="${FLEET_NAME:-os-rollout-test}"
  flightctl get "fleet/${fleet}" -o yaml >"$fc/fleet-${fleet}.yaml" 2>"$fc/fleet-${fleet}.err" || true
  flightctl get "fleet/${fleet}" -o json >"$fc/fleet-${fleet}.json" 2>>"$fc/fleet-${fleet}.err" || true
  flightctl get devices -o json >"$fc/devices.json" 2>"$fc/devices.err" || true

  if [[ -n "${DEVICE_NAME:-}" ]]; then
    flightctl get "device/${DEVICE_NAME}" -o yaml >"$fc/device-${DEVICE_NAME}.yaml" 2>"$fc/device-${DEVICE_NAME}.err" || true
    flightctl get "device/${DEVICE_NAME}" -o json >"$fc/device-${DEVICE_NAME}.json" 2>>"$fc/device-${DEVICE_NAME}.err" || true
  fi

  python3 - "$fc" >"$fc/api-object-paths.txt" 2>"$fc/api-object-paths.err" <<'PY' || true
import json, sys
from pathlib import Path

def walk(o, p=""):
    if isinstance(o, dict):
        for k, v in o.items():
            np = f"{p}.{k}" if p else k
            yield np
            yield from walk(v, np)
    elif isinstance(o, list) and o and isinstance(o[0], (dict, list)):
        yield from walk(o[0], f"{p}[]")

fc = Path(sys.argv[1])
lines = []
for name in sorted(fc.glob("*.json")):
    if name.name == "devices.json":
        try:
            data = json.loads(name.read_text())
        except Exception as e:
            lines.append(f"# {name.name}: parse error: {e}")
            continue
        lines.append(f"## {name.name} (first item)")
        items = (data.get("items") or [])[:1]
        for path in sorted(set(walk(items[0] if items else {}))):
            lines.append(path)
        lines.append("")
        continue
    try:
        data = json.loads(name.read_text())
    except Exception as e:
        lines.append(f"# {name.name}: parse error: {e}")
        continue
    lines.append(f"## {name.name}")
    for path in sorted(set(walk(data))):
        lines.append(path)
    lines.append("")
print("\n".join(lines))
PY
}

collect_device_ssh() {
  local dev="$OUT/device-ssh"
  mkdir -p "$dev"

  if [[ -z "${DEVICE_SSH:-}" ]] || [[ "$DEVICE_SSH" == *REPLACE_ME* ]]; then
    echo "DEVICE_SSH unset or placeholder — SSH skipped (A3 PENDING)" >"$dev/README-skipped.txt"
    return 0
  fi

  if [[ ! -f "$SSH_KEY_PATH" ]]; then
    echo "SSH key missing at $SSH_KEY_PATH — SSH skipped (A3 PENDING); no Podman/Quadlet data collected" \
      >"$dev/README-skipped.txt"
    return 0
  fi

  local ssh_opts=(-i "$SSH_KEY_PATH" -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=15)
  if ! ssh "${ssh_opts[@]}" "$DEVICE_SSH" true 2>"$dev/ssh-connect.err"; then
    echo "SSH to device failed — A3 PENDING; see ssh-connect.err" >"$dev/README-skipped.txt"
    return 0
  fi

  ssh "${ssh_opts[@]}" "$DEVICE_SSH" 'rpm -q flightctl-agent podman util-linux systemd 2>/dev/null || true' \
    >"$dev/rpm-versions.txt" 2>&1 || true
  ssh "${ssh_opts[@]}" "$DEVICE_SSH" 'command -v podman' >"$dev/podman-path.txt" 2>&1 || true
  ssh "${ssh_opts[@]}" "$DEVICE_SSH" 'podman version' >"$dev/podman-version.txt" 2>&1 || true
  ssh "${ssh_opts[@]}" "$DEVICE_SSH" 'ls /usr/lib/systemd/system-generators 2>/dev/null | grep -i podman || true' \
    >"$dev/system-generators-podman.txt" 2>&1 || true
  ssh "${ssh_opts[@]}" "$DEVICE_SSH" 'systemctl is-enabled podman.socket 2>/dev/null || true' \
    >"$dev/podman-socket-enabled.txt" 2>&1 || true
}

device_count() {
  local json="$OUT/flightctl/devices.json"
  [[ -f "$json" ]] || echo "?"
  python3 - "$json" <<'PY' 2>/dev/null || echo "?"
import json, sys
path = sys.argv[1]
with open(path) as f:
    data = json.load(f)
items = data.get("items") or []
print(len(items))
PY
}

write_summary() {
  local fleet="${FLEET_NAME:-os-rollout-test}"
  local summary="$OUT/summary.txt"
  local ssh_status="skipped"
  local dev_dir="$OUT/device-ssh"

  if [[ -f "$dev_dir/rpm-versions.txt" ]]; then
    ssh_status="ok"
  elif [[ -f "$dev_dir/README-skipped.txt" ]]; then
    ssh_status="$(head -1 "$dev_dir/README-skipped.txt")"
  fi

  {
    echo "=== rollout-app-health inventory ==="
    echo "collected_at_utc: $(ts)"
    echo "output_dir: $OUT"
    echo ""
    echo "--- Hub versions ---"
    echo "helm list -n flightctl:"
    sed 's/^/  /' "$OUT/hub/helm-list.txt" 2>/dev/null || echo "  (missing)"
    echo ""
    echo "flightctl version:"
    sed 's/^/  /' "$OUT/hub/flightctl-version.txt" 2>/dev/null || echo "  (missing)"
    echo ""
    echo "oc get csv -n flightctl:"
    sed 's/^/  /' "$OUT/hub/csv-list.txt" 2>/dev/null || echo "  (missing)"
    echo ""
    echo "--- Fleet / devices ---"
    echo "fleet: $fleet"
    echo "device_count: $(device_count)"
    echo "DEVICE_NAME (config): ${DEVICE_NAME:-unset}"
    echo ""
    echo "--- CRD dumps ---"
    echo "  $OUT/crd/fleets.flightctl.io.yaml"
    echo "  $OUT/crd/devices.flightctl.io.yaml"
    echo "  $OUT/crd/crd-fetch-notes.txt"
    echo "  $OUT/flightctl/api-object-paths.txt (paths from live Fleet/Device JSON)"
    echo ""
    echo "--- Device SSH (Podman/Quadlet) ---"
    echo "status: $ssh_status"
    if [[ -f "$dev_dir/podman-version.txt" ]]; then
      echo "podman version (first lines):"
      head -5 "$dev_dir/podman-version.txt" | sed 's/^/  /'
    fi
    echo ""
    echo "See docs/investigations/rollout-app-health/inventory-notes.md for field paths."
  } | tee "$summary"
}

main() {
  load_env
  require_env KUBECONFIG FLIGHTCTL_API
  require_cmd flightctl oc helm

  OUT="$ROOT/results/app-health-inventory-$(ts)"
  write_meta
  flightctl_login

  collect_hub_versions
  collect_crds
  collect_flightctl_resources
  collect_device_ssh
  write_summary

  echo ""
  echo "Evidence directory: $OUT"
}

main "$@"
