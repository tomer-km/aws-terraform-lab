#!/usr/bin/env bash
# shellcheck disable=SC2015 # "check && pass || fail" is safe here: pass always succeeds
# Tests freelab-agent.sh locally with fake "aws" and "systemctl" commands.
# CI runs it on every change; run it yourself with: bash deploy/agent_test.sh
#
# Scenarios: no release yet, first deploy, no-op when up to date, checksum
# mismatch, automatic rollback of a broken release, and no retry loop after a
# failed release.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/.." && pwd)"
work="$(mktemp -d)"
trap 'pkill -f "$work/opt" 2>/dev/null || true; rm -rf "$work"' EXIT

arch=amd64
[[ "$(uname -m)" == aarch64 || "$(uname -m)" == arm64 ]] && arch=arm64
port=18981

mkdir -p "$work/bin" "$work/s3" "$work/opt"

# Fake "aws s3 cp [flags] s3://bucket/key <dest>": copies from $work/s3/<key>.
cat >"$work/bin/aws" <<EOF
#!/usr/bin/env bash
src="\${@: -2:1}"; dst="\${@: -1}"
key="\${src#s3://*/}"
[[ -f "$work/s3/\$key" ]] || { echo "fatal error: An error occurred (404) when calling the HeadObject operation: Not Found" >&2; exit 1; }
cp "$work/s3/\$key" "\$dst"
EOF

# Fake "systemctl restart <unit>": restarts the binary behind the current symlink.
cat >"$work/bin/systemctl" <<EOF
#!/usr/bin/env bash
pidfile="$work/service.pid"
[[ -f "\$pidfile" ]] && kill "\$(cat "\$pidfile")" 2>/dev/null && sleep 0.3
PORT=$port INSTANCE_ID=i-test nohup "$work/opt/api/current/api" >>"$work/service.log" 2>&1 9>&- &
echo \$! >"\$pidfile"
EOF
chmod +x "$work/bin/aws" "$work/bin/systemctl"

build() { # build <version> -> uploads a release to the fake bucket
  local v="$1" dir="$work/s3/releases/$1"
  mkdir -p "$dir"
  (cd "$root/app" && CGO_ENABLED=0 go build -ldflags "-X freelab/internal/buildinfo.Version=$v" \
    -o "$dir/api-linux-$arch" ./cmd/api)
  (cd "$dir" && sha256sum "api-linux-$arch" >"api-linux-$arch.sha256")
}
publish() { printf '{"version":"%s"}\n' "$1" >"$work/s3/releases/current.json"; }
running_version() { curl -fsS "http://127.0.0.1:$port/version" | python3 -c 'import json,sys; print(json.load(sys.stdin)["version"])'; }

run_agent() {
  PATH="$work/bin:$PATH" SERVICE=api BUCKET=test-bucket AWS_REGION=eu-test-1 \
    HEALTH_URL="http://127.0.0.1:$port/healthz" BASE_DIR="$work/opt/api" \
    LOCK_FILE="$work/agent.lock" HEALTH_TIMEOUT=5 bash "$here/freelab-agent.sh"
}

pass() { echo "PASS: $*"; }
fail() { echo "FAIL: $*"; exit 1; }

# 1. Nothing published yet: exit cleanly.
run_agent >/dev/null && pass "no release yet exits 0" || fail "no release yet"

# 2. First deploy.
build r1-aaa && publish r1-aaa
run_agent >/dev/null || fail "first deploy"
[[ "$(running_version)" == r1-aaa ]] && pass "first deploy runs r1-aaa" || fail "r1-aaa not running"

# 3. Up to date: nothing happens.
out="$(run_agent)"
[[ -z "$out" ]] && pass "no-op when up to date" || fail "expected no output, got: $out"

# 4. Corrupted artifact: refused, old version keeps running.
build r2-bbb && echo "0000  api-linux-$arch" >"$work/s3/releases/r2-bbb/api-linux-$arch.sha256" && publish r2-bbb
if run_agent >/dev/null; then fail "checksum mismatch should fail"; fi
[[ "$(running_version)" == r1-aaa ]] && pass "checksum mismatch refused, r1-aaa still running" || fail "checksum"

# 5. Broken release (exits at once): rolled back automatically.
mkdir -p "$work/s3/releases/r3-ccc"
printf '#!/bin/sh\nexit 1\n' >"$work/s3/releases/r3-ccc/api-linux-$arch"
(cd "$work/s3/releases/r3-ccc" && sha256sum "api-linux-$arch" >"api-linux-$arch.sha256")
publish r3-ccc
if run_agent >/dev/null; then fail "broken release should fail"; fi
sleep 0.5
[[ "$(running_version)" == r1-aaa ]] && pass "broken release rolled back to r1-aaa" || fail "rollback"

# 6. The failed version isn't retried on the next run.
out="$(run_agent)"
[[ -z "$out" ]] && pass "failed version not retried" || fail "retried a failed version: $out"

# 7. A fixed release deploys normally afterwards.
build r4-ddd && publish r4-ddd
run_agent >/dev/null || fail "r4 deploy"
[[ "$(running_version)" == r4-ddd ]] && pass "next good release deploys" || fail "r4-ddd not running"

echo "all agent tests passed"
