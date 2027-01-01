#!/usr/bin/env bash
# Pull-only deployment of reviewed main. Install this script outside the checkout.
set -Eeuo pipefail
umask 077

: "${AW_DEPLOY_REPO:?Set AW_DEPLOY_REPO to the trusted GitHub HTTPS clone URL}"
: "${AW_DEPLOY_SERVICE:?Set AW_DEPLOY_SERVICE to the existing gateway service unit}"
: "${AW_DEPLOY_BUNDLE:?Set AW_DEPLOY_BUNDLE to the existing MCP bundle path}"
: "${AW_DEPLOY_GATEWAY_KEY_FILE:?Set AW_DEPLOY_GATEWAY_KEY_FILE to the existing gateway key file}"
AW_DEPLOY_SCOPE="${AW_DEPLOY_SCOPE:-user}"
AW_DEPLOY_HEALTH_URL="${AW_DEPLOY_HEALTH_URL:-http://127.0.0.1:8000/mcp}"
state="${AW_DEPLOY_STATE_DIR:-$HOME/.local/state/awardwallet-deploy}"
[[ "$AW_DEPLOY_REPO" =~ ^https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+\.git$ ]] || { echo "Expected a GitHub HTTPS clone URL" >&2; exit 1; }
[[ "$AW_DEPLOY_HEALTH_URL" =~ ^http://127\.0\.0\.1:[0-9]+/mcp$ ]] || { echo "Health URL must be a loopback MCP endpoint" >&2; exit 1; }
[[ "$AW_DEPLOY_SERVICE" =~ ^[A-Za-z0-9_.@-]+\.service$ ]] || { echo "Expected an exact systemd service name" >&2; exit 1; }
[[ "$AW_DEPLOY_BUNDLE" = /* && -f "$AW_DEPLOY_BUNDLE" && ! -L "$AW_DEPLOY_BUNDLE" && -w "$(dirname "$AW_DEPLOY_BUNDLE")" ]] || { echo "Existing bundle must be a regular file in a writable directory" >&2; exit 1; }
[[ -r "$AW_DEPLOY_GATEWAY_KEY_FILE" ]] || { echo "Gateway key file is not readable" >&2; exit 1; }
for cmd in git node npm curl python3 flock systemctl; do command -v "$cmd" >/dev/null || { echo "Missing $cmd" >&2; exit 1; }; done

case "$AW_DEPLOY_SCOPE" in
  user) svc=(systemctl --user) ;;
  system) svc=(sudo -n systemctl) ;;
  *) echo "Service scope must be user or system" >&2; exit 1 ;;
esac

mkdir -p "$state"
exec 9>"$state/update.lock"
flock -n 9 || exit 0
sha=$(git ls-remote "$AW_DEPLOY_REPO" refs/heads/main | awk 'NR==1 {print $1}')
[[ "$sha" =~ ^[a-f0-9]{40}$ ]] || { echo "Could not resolve main" >&2; exit 1; }
if [[ -f "$state/deployed-sha" && "$(cat "$state/deployed-sha")" == "$sha" ]]; then exit 0; fi
if [[ -f "$state/failed-sha" && "$(cat "$state/failed-sha")" == "$sha" ]]; then
  echo "Commit previously failed deployment; review journal and remove failed-sha to retry."
  exit 0
fi
echo "Preparing reviewed main commit $sha"
work=$(mktemp -d "$state/stage.XXXXXXXX")
pending=0
backup="$work/previous.mjs"
replacement=""
cleanup() {
  code=$?
  trap - EXIT
  if (( pending )); then
    echo "Deployment failed; restoring previous bundle" >&2
    if install -m 755 "$backup" "$replacement" && mv -f -- "$replacement" "$AW_DEPLOY_BUNDLE"; then
      "${svc[@]}" restart "$AW_DEPLOY_SERVICE" || echo "CRITICAL: rollback restart failed" >&2
      if ! wait_health; then echo "CRITICAL: previous version did not pass health check" >&2; fi
    else
      echo "CRITICAL: rollback copy failed; backup retained at $backup" >&2
      echo "$sha" > "$state/failed-sha"
      exit 1
    fi
    echo "$sha" > "$state/failed-sha"
    code=1
  fi
  [[ -z "$replacement" ]] || rm -f -- "$replacement"
  rm -rf -- "$work"
  exit "$code"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# Header file is private; never put the gateway token on a process command line.
key=$(tr -d '\r\n' < "$AW_DEPLOY_GATEWAY_KEY_FILE")
[[ -n "$key" ]] || { echo "Gateway key file is empty" >&2; exit 1; }
printf 'Authorization: Bearer %s\n' "$key" > "$work/auth-header"
unset key
health() {
  local status=0
  : > "$work/health-body"
  : > "$work/health-headers"
  curl --noproxy 127.0.0.1 --silent --show-error --max-time 10 --output "$work/health-body" \
    --dump-header "$work/health-headers" --header "@$work/auth-header" \
    --header 'Content-Type: application/json' --header 'Accept: application/json, text/event-stream' \
    --data '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"local-deployment-check","version":"1"}}}' \
    "$AW_DEPLOY_HEALTH_URL" || status=$?
  # A valid SSE response may have been returned before curl times out.
  [[ "$status" == 0 || "$status" == 28 ]] || return 1
  python3 - "$work/health-body" "$work/health-headers" <<'PY'
import json, sys
from pathlib import Path
headers = Path(sys.argv[2]).read_text(errors="replace").splitlines()
statuses = [line.split()[1] for line in headers if line.startswith("HTTP/") and len(line.split()) > 1]
if not statuses or statuses[-1] != "200":
    sys.exit(1)
body = Path(sys.argv[1]).read_text(errors="replace")
candidates = [body] + [line[5:].strip() for line in body.splitlines() if line.startswith("data:")]
for candidate in candidates:
    try:
        obj = json.loads(candidate)
        result = obj.get("result", {})
        if obj.get("id") == 1 and result.get("protocolVersion") and result.get("serverInfo", {}).get("name") == "awardwallet":
            sys.exit(0)
    except (ValueError, AttributeError):
        continue
sys.exit(1)
PY
}
wait_health() {
  local i
  for i in 1 2 3 4 5; do
    if health; then return 0; fi
    sleep 2
  done
  return 1
}

# All builds are separate from the running checkout and use the exact tested SHA.
git clone --quiet --depth 1 --branch main "$AW_DEPLOY_REPO" "$work/source"
[[ "$(git -C "$work/source" rev-parse HEAD)" == "$sha" ]] || { echo "main moved during fetch; retry later" >&2; exit 1; }
(
  cd "$work/source"
  npm ci --no-audit --no-fund
  npm run typecheck
  npm test
  npm run build
  node dist/awardwallet-mcp.mjs --version
)
[[ -s "$work/source/dist/awardwallet-mcp.mjs" ]] || { echo "Build output missing" >&2; exit 1; }

# Refuse to replace a working deployment unless baseline health and service control are verified.
"${svc[@]}" is-active --quiet "$AW_DEPLOY_SERVICE"
wait_health || { echo "Existing MCP endpoint failed baseline health; not deploying" >&2; exit 1; }
cp -p -- "$AW_DEPLOY_BUNDLE" "$backup"
replacement=$(mktemp "$(dirname "$AW_DEPLOY_BUNDLE")/.awardwallet-mcp.XXXXXXXX")
install -m 755 "$work/source/dist/awardwallet-mcp.mjs" "$replacement"
pending=1
mv -f -- "$replacement" "$AW_DEPLOY_BUNDLE"
"${svc[@]}" restart "$AW_DEPLOY_SERVICE"
"${svc[@]}" is-active --quiet "$AW_DEPLOY_SERVICE"
wait_health || { echo "New MCP endpoint failed health check" >&2; exit 1; }

# Only mark success after restart and protocol health check.
printf '%s\n' "$sha" > "$state/.deployed-sha.tmp"
mv -f -- "$state/.deployed-sha.tmp" "$state/deployed-sha"
pending=0
rm -f -- "$state/failed-sha"
echo "Deployed $sha successfully"
