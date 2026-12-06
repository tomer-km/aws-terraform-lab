#!/usr/bin/env bash
# freelab deploy agent: a small pull-based deployer that runs on each EC2 instance.
#
# A systemd timer runs it every few minutes. Each run:
#   1. Reads s3://$BUCKET/releases/current.json, the release pointer that CI
#      writes last (after all binaries are uploaded).
#   2. If that version differs from the running one, downloads the binary for
#      this CPU architecture and verifies its SHA-256 checksum.
#   3. Switches the "current" symlink atomically and restarts the service.
#   4. Health-checks the new process and rolls back automatically if it fails.
#
# Why pull instead of push: CI never needs network access or SSH keys for the
# instances. The api instance sits in a private subnet with no inbound access
# from the internet and no NAT gateway; it reaches S3 through a free gateway
# endpoint. It's the GitOps pull model (Argo CD, Flux) applied to plain EC2.
set -euo pipefail
export PATH="${PATH:-}:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

: "${SERVICE:?SERVICE must be set (web or api)}"
: "${BUCKET:?BUCKET must be set}"
: "${AWS_REGION:?AWS_REGION must be set}"
: "${HEALTH_URL:?HEALTH_URL must be set}"
BASE_DIR="${BASE_DIR:-/opt/freelab/${SERVICE}}"
UNIT="${UNIT:-freelab-${SERVICE}.service}"
KEEP_RELEASES="${KEEP_RELEASES:-3}"
HEALTH_TIMEOUT="${HEALTH_TIMEOUT:-30}"
LOCK_FILE="${LOCK_FILE:-/run/lock/freelab-agent-${SERVICE}.lock}"

log() { printf '%s freelab-agent[%s]: %s\n' "$(date -u +%FT%TZ)" "$SERVICE" "$*"; }

case "$(uname -m)" in
  x86_64) ARCH=amd64 ;;
  aarch64 | arm64) ARCH=arm64 ;;
  *) log "unsupported architecture $(uname -m)"; exit 1 ;;
esac

# Never run two deploys at once.
exec 9>"$LOCK_FILE"
if ! flock -n 9; then
  log "another run is in progress; skipping"
  exit 0
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

# --region matters: without it the CLI may call the global S3 endpoint, and a
# private subnet can only reach the Regional one through the gateway endpoint.
s3_get() { aws s3 cp --region "$AWS_REGION" --only-show-errors "$1" "$2"; }

if ! s3_get "s3://${BUCKET}/releases/current.json" "$tmp/current.json" 2>"$tmp/err"; then
  log "no release published yet, or S3 is unreachable: $(tr '\n' ' ' <"$tmp/err")"
  exit 0
fi

want="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["version"])' "$tmp/current.json")"
if [[ ! "$want" =~ ^[A-Za-z0-9._-]+$ ]]; then
  log "refusing suspicious version string '$want'"
  exit 1
fi

have="$(cat "$BASE_DIR/current/VERSION" 2>/dev/null || echo none)"
[[ "$want" == "$have" ]] && exit 0

# A version that failed its health check isn't retried on every run.
if [[ "$(cat "$BASE_DIR/failed_version" 2>/dev/null || true)" == "$want" ]]; then
  exit 0
fi

log "deploying $want (running: $have)"
key="releases/${want}/${SERVICE}-linux-${ARCH}"
s3_get "s3://${BUCKET}/${key}" "$tmp/bin"
s3_get "s3://${BUCKET}/${key}.sha256" "$tmp/bin.sha256"

# Best practice: verify artifacts before running them.
expected="$(cut -d' ' -f1 "$tmp/bin.sha256")"
actual="$(sha256sum "$tmp/bin" | cut -d' ' -f1)"
if [[ "$expected" != "$actual" ]]; then
  log "checksum mismatch for $key (expected $expected, got $actual); refusing to deploy"
  exit 1
fi

release_dir="$BASE_DIR/releases/$want"
mkdir -p "$release_dir"
install -m 0755 "$tmp/bin" "$release_dir/$SERVICE"
echo "$want" >"$release_dir/VERSION"

previous="$(readlink -f "$BASE_DIR/current" 2>/dev/null || true)"

# rename(2) is atomic, so the service never sees a half-switched symlink.
switch_to() {
  ln -sfn "$1" "$BASE_DIR/current.tmp"
  mv -Tf "$BASE_DIR/current.tmp" "$BASE_DIR/current"
}

healthy() {
  local deadline=$((SECONDS + HEALTH_TIMEOUT))
  while ((SECONDS < deadline)); do
    if curl -fsS --max-time 2 "$HEALTH_URL" >/dev/null 2>&1; then
      return 0
    fi
    sleep 1
  done
  return 1
}

switch_to "$release_dir"
systemctl restart "$UNIT" 9>&-

if ! healthy; then
  log "health check failed for $want"
  echo "$want" >"$BASE_DIR/failed_version"
  if [[ -n "$previous" && -d "$previous" ]]; then
    switch_to "$previous"
    systemctl restart "$UNIT" 9>&-
    log "rolled back to $(cat "$previous/VERSION" 2>/dev/null || echo unknown)"
  fi
  exit 1
fi

rm -f "$BASE_DIR/failed_version"
log "deployed $want"

# Keep the newest releases on disk for quick manual rollbacks; never delete the current one.
current_target="$(readlink -f "$BASE_DIR/current")"
# shellcheck disable=SC2012 # release names are validated above, so ls output is safe to parse
ls -1dt "$BASE_DIR"/releases/*/ | tail -n +$((KEEP_RELEASES + 1)) | while read -r dir; do
  [[ "$(readlink -f "$dir")" == "$current_target" ]] && continue
  rm -rf -- "$dir"
done
