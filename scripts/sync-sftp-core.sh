#!/bin/bash
# Copies the Rust cores from the desktop repo (getaktar/desktop: the source
# of truth) into rust/, so this repo builds on its own:
#
#   crates/sftp-core  ->  rust/sftp-core   (SFTP and SCP)
#   crates/ftp-core   ->  rust/ftp-core    (FTP and FTPS)
#   crates/gif-core   ->  rust/gif-core    (GIF encoding; docs/recording-tools.md)
#
# With --check, only compares them and fails when any copy differs
# (release.sh and CI-minded runs use that). The script keeps its name so
# release.sh and CI don't change.
#
# The desktop repo is looked for next to this one (../windows, or
# ../desktop); set DESKTOP_REPO to point elsewhere. Build output and the
# cores' own Cargo.lock aren't copied.
#
# Usage: scripts/sync-sftp-core.sh [--check]
set -euo pipefail
cd "$(dirname "$0")/.."

CHECK=0
if [[ "${1:-}" == "--check" ]]; then
  CHECK=1
fi

CRATES=(sftp-core ftp-core gif-core)

DESKTOP="${DESKTOP_REPO:-}"
if [[ -z "$DESKTOP" ]]; then
  for candidate in ../windows ../desktop; do
    if [[ -d "$candidate/crates/sftp-core" ]]; then
      DESKTOP="$candidate"
      break
    fi
  done
fi
if [[ -z "$DESKTOP" ]]; then
  echo "The desktop repo (with crates/sftp-core, crates/ftp-core and crates/gif-core) isn't next to this one. Set DESKTOP_REPO." >&2
  exit 2
fi
for crate in "${CRATES[@]}"; do
  if [[ ! -d "$DESKTOP/crates/$crate" ]]; then
    echo "$DESKTOP has no crates/$crate. Set DESKTOP_REPO to a desktop repo that has it." >&2
    exit 2
  fi
done
EXCLUDES=(--exclude target --exclude Cargo.lock --exclude .DS_Store)

if [[ "$CHECK" == 1 ]]; then
  failed=0
  for crate in "${CRATES[@]}"; do
    SOURCE="$DESKTOP/crates/$crate"
    TARGET="rust/$crate"
    if [[ ! -d "$TARGET" ]]; then
      echo "$TARGET is missing. Run scripts/sync-sftp-core.sh." >&2
      failed=1
    elif ! diff -r -q "${EXCLUDES[@]/--exclude/-x}" "$SOURCE" "$TARGET"; then
      echo "$TARGET differs from $SOURCE." >&2
      failed=1
    else
      echo "$TARGET matches $SOURCE."
    fi
  done
  if [[ "$failed" == 1 ]]; then
    echo "Run scripts/sync-sftp-core.sh (change the cores in the desktop repo, not here)." >&2
    exit 1
  fi
  exit 0
fi

for crate in "${CRATES[@]}"; do
  SOURCE="$DESKTOP/crates/$crate"
  TARGET="rust/$crate"
  mkdir -p "$TARGET"
  rsync -a --delete "${EXCLUDES[@]}" "$SOURCE/" "$TARGET/"
  echo "Copied $SOURCE to $TARGET."
done
