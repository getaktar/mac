#!/bin/bash
# Runs the FTP integration tests (FTPIntegrationTests) against throwaway
# `rclone serve ftp` servers: plain FTP, and implicit FTPS with a
# self-signed certificate made here (the trust on first use path; rclone
# refuses PROT P, so the transfers themselves are plain FTP's), on one
# folder, with `rclone serve http` serving it for the public links.
# Everything is stopped and deleted afterwards.
#
# One-time setup: brew install rclone
#
# Usage: scripts/test-ftp.sh [--all] [extra xcodebuild arguments]
#   --all  run the whole AktarTests suite with the servers up
set -euo pipefail
cd "$(dirname "$0")/.."

ONLY_TESTING=(-only-testing:AktarTests/FTPIntegrationTests)
if [[ "${1:-}" == "--all" ]]; then
  ONLY_TESTING=()
  shift
fi

RCLONE="${RCLONE:-$(command -v rclone || true)}"
if [[ -z "$RCLONE" ]]; then
  echo "rclone isn't installed. Install it with: brew install rclone" >&2
  exit 1
fi

free_port() {
  python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()'
}

FTP_PORT="$(free_port)"
FTPS_PORT="$(free_port)"
HTTP_PORT="$(free_port)"
USER_NAME="aktar-test"
PASSWORD="aktar-test-$(uuidgen | tr -d - | head -c 16)"
DATA_DIR="$(mktemp -d -t aktar-ftp)"
CERTS="$(mktemp -d -t aktar-ftp-certs)"
CONFIG="$(mktemp -t aktar-rclone-conf)"
LOG="$(mktemp -t aktar-rclone-log)"

cleanup() {
  for pid in "${FTP_PID:-}" "${FTPS_PID:-}" "${HTTP_PID:-}"; do
    if [[ -n "$pid" ]]; then
      kill "$pid" 2>/dev/null || true
      wait "$pid" 2>/dev/null || true
    fi
  done
  rm -rf "$DATA_DIR" "$CERTS"
  rm -f "$CONFIG" "$LOG"
}
trap cleanup EXIT

openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj "/CN=127.0.0.1" -addext "subjectAltName=IP:127.0.0.1" \
  -keyout "$CERTS/key.pem" -out "$CERTS/cert.pem" >/dev/null 2>&1

mkdir -p "$DATA_DIR/aktar"
"$RCLONE" --config "$CONFIG" serve ftp "$DATA_DIR/aktar" --addr "127.0.0.1:$FTP_PORT" \
  --user "$USER_NAME" --pass "$PASSWORD" --passive-port 30000-30100 --dir-cache-time 100ms >>"$LOG" 2>&1 &
FTP_PID=$!
"$RCLONE" --config "$CONFIG" serve ftp "$DATA_DIR/aktar" --addr "127.0.0.1:$FTPS_PORT" \
  --user "$USER_NAME" --pass "$PASSWORD" --passive-port 30101-30200 --dir-cache-time 100ms \
  --cert "$CERTS/cert.pem" --key "$CERTS/key.pem" >>"$LOG" 2>&1 &
FTPS_PID=$!
"$RCLONE" --config "$CONFIG" serve http "$DATA_DIR/aktar" --addr "127.0.0.1:$HTTP_PORT" --dir-cache-time 0s >>"$LOG" 2>&1 &
HTTP_PID=$!

PUBLIC="http://127.0.0.1:$HTTP_PORT"
listening() {
  python3 -c 'import socket, sys; s = socket.create_connection(("127.0.0.1", int(sys.argv[1])), 1); s.close()' "$1" 2>/dev/null
}
for _ in $(seq 1 60); do
  if listening "$FTP_PORT" && listening "$FTPS_PORT" && curl -fs -o /dev/null "$PUBLIC/"; then
    break
  fi
  for pid in "$FTP_PID" "$FTPS_PID" "$HTTP_PID"; do
    if ! kill -0 "$pid" 2>/dev/null; then
      echo "The servers didn't start:" >&2
      cat "$LOG" >&2
      exit 1
    fi
  done
  sleep 0.5
done
listening "$FTP_PORT" || { echo "Nothing answered on 127.0.0.1:$FTP_PORT" >&2; cat "$LOG" >&2; exit 1; }
echo "$("$RCLONE" version | head -1): FTP on 127.0.0.1:$FTP_PORT, FTPS on 127.0.0.1:$FTPS_PORT, public links on $PUBLIC"

# Picks up test files added since the project was last generated.
xcodegen generate --quiet

TEST_RUNNER_AKTAR_TEST_FTP_ENDPOINT="127.0.0.1:$FTP_PORT" \
TEST_RUNNER_AKTAR_TEST_FTPS_ENDPOINT="127.0.0.1:$FTPS_PORT" \
TEST_RUNNER_AKTAR_TEST_FTP_USER="$USER_NAME" \
TEST_RUNNER_AKTAR_TEST_FTP_PASSWORD="$PASSWORD" \
TEST_RUNNER_AKTAR_TEST_FTP_PUBLIC_URL="$PUBLIC" \
  xcodebuild test \
    -project Aktar.xcodeproj \
    -scheme Aktar \
    -destination 'platform=macOS' \
    -disableAutomaticPackageResolution -skipPackageUpdates \
    ${ONLY_TESTING[@]+"${ONLY_TESTING[@]}"} \
    CODE_SIGNING_ALLOWED=NO \
    CODE_SIGNING_REQUIRED=NO \
    "$@"
