#!/usr/bin/env bash
set -Eeuo pipefail

# Avoid large core files when a service aborts in a quota-limited container.
ulimit -c 0 2>/dev/null || true

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
cd "$ROOT"
umask 077

log() {
  printf '[%s] %s\n' "$(date '+%F %T')" "$*"
}

load_setting() {
  local name="$1"
  local file="$ROOT/$name"
  local value

  if [[ -f "$file" ]]; then
    IFS= read -r value < "$file" || true
    export "$name=$value"
  fi

  if [[ -z "${!name:-}" ]]; then
    log "Missing required setting: $name" >&2
    return 1
  fi
}

install_release() {
  local archive="$1"
  local destination="$2"
  local executable="$3"
  local strip_components="${4:-0}"
  local binary

  if [[ -f "$archive" ]]; then
    # Validate the compressed archive before writing over the live directory.
    # Extraction is deliberately in-place: no .new copy and no rollback copy.
    log "Validating $(basename "$archive")..."
    if ! tar -tzf "$archive" >/dev/null; then
      log "Invalid archive: $archive; existing installation left untouched." >&2
      return 1
    fi

    mkdir -p "$destination"
    log "Extracting $(basename "$archive") directly into $destination..."
    if ! tar --strip-components="$strip_components" -xzf "$archive" -C "$destination"; then
      log "Failed to extract $archive into $destination." >&2
      return 1
    fi

    if [[ "$executable" == "jackett" && -x "$destination/jackett" ]]; then
      binary="$destination/jackett"
    else
      binary="$(find "$destination" -type f -name "$executable" -print -quit || true)"
    fi
    if [[ -z "$binary" ]]; then
      log "The extracted archive does not contain the expected executable: $executable" >&2
      return 1
    fi
    chmod +x "$binary"

    if [[ "$executable" == "jackett" ]]; then
      for required in \
        jackett.dll \
        jackett.deps.json \
        jackett.runtimeconfig.json \
        Microsoft.Extensions.Configuration.FileExtensions.dll
      do
        if [[ ! -s "$(dirname "$binary")/$required" ]]; then
          log "Jackett installation is missing required file: $(dirname "$binary")/$required" >&2
          return 1
        fi
      done
    fi

    rm -f -- "$archive"
    log "$destination updated in place: $binary"
  else
    binary="$(find "$destination" -type f -name "$executable" -print -quit 2>/dev/null || true)"
    if [[ -n "$binary" && -x "$binary" ]]; then
      log "$(basename "$archive") is absent; reusing installed $binary."
      return 0
    fi

    log "No archive or installed $executable executable found." >&2
    log "Expected archive: $archive" >&2
    log "Expected install directory: $destination" >&2
    return 1
  fi
}

# Remove only staging/backup directories created by earlier versions of this
# updater, and only after a usable installation exists at the canonical path.
cleanup_legacy_install_copies() {
  local base="$1"
  local executable="$2"
  local destination="$ROOT/$base"
  local installed=""
  local stale
  local candidate

  installed="$(find "$destination" -type f -name "$executable" -print -quit 2>/dev/null || true)"

  # If an earlier upgrade moved the old install aside but never put the new
  # one in place, restore that directory by rename (never by copying).
  if [[ -z "$installed" && ! -e "$destination" ]]; then
    for stale in "$ROOT/.$base.previous."*; do
      [[ -d "$stale" ]] || continue
      candidate="$(find "$stale" -type f -name "$executable" -print -quit 2>/dev/null || true)"
      if [[ -n "$candidate" && -x "$candidate" ]]; then
        log "Restoring previous $base installation in place from $stale."
        mv -- "$stale" "$destination"
        break
      fi
    done
  fi

  installed="$(find "$destination" -type f -name "$executable" -print -quit 2>/dev/null || true)"
  if [[ -z "$installed" || ! -x "$installed" ]]; then
    log "Keeping old $base updater copies because the canonical installation is not usable."
    return 0
  fi

  for stale in "$ROOT/.$base.previous."* "$ROOT/.$base.new."*; do
    [[ -e "$stale" || -L "$stale" ]] || continue
    log "Removing obsolete updater-generated copy: $stale"
    rm -rf -- "$stale"
  done
}
log "Runtime root: $ROOT"

# Free space occupied by the previous updater's retained copies before even
# reading runtime settings. This cleanup touches only directories generated
# by earlier versions of this installer.
cleanup_legacy_install_copies Jackett jackett
cleanup_legacy_install_copies FlareSolverr flaresolverr
cleanup_legacy_install_copies Xvfb Xvfb

# Caddy credentials are supplied as files by the SFTP deployment workflow.
for setting in \
  CADDY_EMAIL \
  HTTP_ACME_ENDPOINT \
  HTTP_ACME_PARAMS_NAME \
  ZEROSSL_KEY_ID \
  ZEROSSL_MAC_KEY \
  CADDY_HOST
do
  load_setting "$setting"
done

install_release "$ROOT/Jackett.tar.gz" "$ROOT/Jackett" jackett 1
install_release "$ROOT/FlareSolverr.tar.gz" "$ROOT/FlareSolverr" flaresolverr 0
install_release "$ROOT/Xvfb.tar.gz" "$ROOT/Xvfb" Xvfb 0

# Remove any older leftover staging trees after the canonical installs exist.
cleanup_legacy_install_copies Jackett jackett
cleanup_legacy_install_copies FlareSolverr flaresolverr
cleanup_legacy_install_copies Xvfb Xvfb

# xvfbwrapper discovers Xvfb through PATH. The packaged launcher also sets
# LD_LIBRARY_PATH and points the server at the bundled core X11 fonts.
export PATH="$ROOT/Xvfb/bin:$PATH"
if ! command -v Xvfb >/dev/null 2>&1; then
  log "The bundled Xvfb executable is not available on PATH." >&2
  exit 1
fi
log "Using bundled Xvfb: $(command -v Xvfb)"

JACKETT_BIN="$ROOT/Jackett/jackett"
if [[ ! -x "$JACKETT_BIN" ]]; then
  JACKETT_BIN="$(find "$ROOT/Jackett" -type f -name jackett -print -quit || true)"
fi
JACKETT_DIR="$(dirname "$JACKETT_BIN")"
FLARESOLVERR_BIN="$(find "$ROOT/FlareSolverr" -type f -name flaresolverr -print -quit || true)"
CADDY_BIN="$ROOT/caddy"

for executable in "$JACKETT_BIN" "$FLARESOLVERR_BIN" "$CADDY_BIN"; do
  if [[ -z "$executable" || ! -f "$executable" ]]; then
    log "Required executable not found: ${executable:-<empty>}" >&2
    exit 1
  fi
  chmod +x "$executable"
done

for required in \
  jackett.dll \
  jackett.deps.json \
  jackett.runtimeconfig.json \
  Microsoft.Extensions.Configuration.FileExtensions.dll
do
  if [[ ! -s "$JACKETT_DIR/$required" ]]; then
    log "Installed Jackett is missing required file: $JACKETT_DIR/$required" >&2
    exit 1
  fi
done

"$CADDY_BIN" validate --config "$ROOT/Caddyfile" --adapter caddyfile

# Prefer RAM-backed temporary browser profiles when /dev/shm has enough room.
FLARE_TMPDIR="${TMPDIR:-/tmp}"
if [[ -d /dev/shm && -w /dev/shm ]]; then
  SHM_AVAILABLE_KB="$(df -Pk /dev/shm | awk 'NR == 2 {print $4}')"
  if [[ "${SHM_AVAILABLE_KB:-0}" =~ ^[0-9]+$ ]] && (( SHM_AVAILABLE_KB >= 262144 )); then
    FLARE_TMPDIR=/dev/shm
  fi
fi
log "FlareSolverr temporary directory: $FLARE_TMPDIR"

run_service() {
  local name="$1"
  shift
  local child_pid=""
  local exit_code=0

  trap '
    if [[ -n "$child_pid" ]]; then
      kill -TERM "$child_pid" 2>/dev/null || true
      wait "$child_pid" 2>/dev/null || true
    fi
    exit 0
  ' INT TERM

  while true; do
    if [[ "$name" == "jackett" && ! -x "$JACKETT_BIN" ]]; then
      log "Jackett executable is missing; refusing to enter a restart loop: $JACKETT_BIN" >&2
      return 127
    fi

    log "Starting $name..."
    "$@" &
    child_pid=$!

    if wait "$child_pid"; then
      exit_code=0
    else
      exit_code=$?
    fi
    child_pid=""

    log "$name exited with code $exit_code."
    if [[ "$name" == "jackett" && ! -x "$JACKETT_BIN" ]]; then
      log "Jackett executable disappeared while running; stopping its supervisor." >&2
      return 127
    fi

    log "Restarting $name in 3 seconds."
    sleep 3 &
    child_pid=$!
    wait "$child_pid" || true
    child_pid=""
  done
}
PIDS=()

# FlareSolverr is deliberately bound to loopback and is not exposed by Caddy.
run_service flaresolverr env \
  HOST=127.0.0.1 \
  PORT=8191 \
  LOG_LEVEL=info \
  LOG_FILE=none \
  LOG_HTML=false \
  HEADLESS=true \
  PROMETHEUS_ENABLED=false \
  TMPDIR="$FLARE_TMPDIR" \
  "$FLARESOLVERR_BIN" &
PIDS+=("$!")

# Jackett's private listener is available to the local Caddy reverse proxy only.
run_service jackett bash -c 'cd -- "$1"; shift; exec ./jackett "$@"' _ "$JACKETT_DIR" --ListenPrivate --Port 9117 --NoUpdates &
PIDS+=("$!")

# Caddy is the only service intended to accept public HTTP(S) traffic.
run_service caddy env GODEBUG=http2client=0 \
  "$CADDY_BIN" run --config "$ROOT/Caddyfile" --adapter caddyfile &
PIDS+=("$!")

shutdown() {
  trap - INT TERM
  log "Stopping services..."
  for pid in "${PIDS[@]}"; do
    kill -TERM "$pid" 2>/dev/null || true
  done
  for pid in "${PIDS[@]}"; do
    wait "$pid" 2>/dev/null || true
  done
}

handle_shutdown() {
  shutdown
  exit 0
}

trap handle_shutdown INT TERM

# If a supervisor exits unexpectedly, let the hosting platform restart app.py.
if wait -n "${PIDS[@]}"; then
  exit_code=0
else
  exit_code=$?
fi

shutdown
exit "$exit_code"
