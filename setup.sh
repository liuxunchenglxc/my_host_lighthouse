#!/usr/bin/env bash
set -Eeuo pipefail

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
  local strip_top_level="${4:-}"
  local base_name
  local temporary
  local previous
  local package_root
  local binary

  base_name="$(basename "$destination")"

  if [[ -f "$archive" ]]; then
    temporary="$(mktemp -d "$ROOT/.$base_name.new.XXXXXX")"
    previous="$ROOT/.$base_name.previous.$(date '+%Y%m%d%H%M%S').$$"

    log "Extracting $(basename "$archive") into $temporary..."
    if ! tar -xzf "$archive" -C "$temporary"; then
      log "Failed to extract $archive; leaving the current installation untouched." >&2
      rm -rf -- "$temporary"
      return 1
    fi

    package_root="$temporary"
    if [[ -n "$strip_top_level" && -d "$temporary/$strip_top_level" ]]; then
      package_root="$temporary/$strip_top_level"
    fi

    binary="$(find "$package_root" -type f -name "$executable" -print -quit || true)"
    if [[ -z "$binary" ]]; then
      log "The archive does not contain the expected executable: $executable" >&2
      rm -rf -- "$temporary"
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
        if [[ ! -s "$package_root/$required" ]]; then
          log "Jackett package is missing required file: $package_root/$required" >&2
          rm -rf -- "$temporary"
          return 1
        fi
      done
    fi

    if [[ -e "$destination" ]]; then
      mv -- "$destination" "$previous"
    fi

    if [[ "$package_root" == "$temporary" ]]; then
      if ! mv -- "$temporary" "$destination"; then
        [[ ! -e "$previous" ]] || mv -- "$previous" "$destination"
        return 1
      fi
    else
      if ! mv -- "$package_root" "$destination"; then
        [[ ! -e "$previous" ]] || mv -- "$previous" "$destination"
        rm -rf -- "$temporary"
        return 1
      fi
      rm -rf -- "$temporary"
    fi

    binary="$(find "$destination" -type f -name "$executable" -print -quit || true)"
    if [[ -z "$binary" || ! -x "$binary" ]]; then
      log "The new $executable installation failed verification; restoring the previous version." >&2
      rm -rf -- "$destination"
      [[ ! -e "$previous" ]] || mv -- "$previous" "$destination"
      return 1
    fi

    if [[ -e "$previous" ]]; then
      log "Previous $base_name installation preserved at $previous."
    fi

    rm -f -- "$archive"
    log "$base_name installation completed: $binary"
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

log "Runtime root: $ROOT"
install_release "$ROOT/Jackett.tar.gz" "$ROOT/Jackett" jackett Jackett
install_release "$ROOT/FlareSolverr.tar.gz" "$ROOT/FlareSolverr" flaresolverr
install_release "$ROOT/Xvfb.tar.gz" "$ROOT/Xvfb" Xvfb

# xvfbwrapper discovers Xvfb through PATH. The packaged launcher also sets
# LD_LIBRARY_PATH and points the server at the bundled core X11 fonts.
export PATH="$ROOT/Xvfb/bin:$PATH"
if ! command -v Xvfb >/dev/null 2>&1; then
  log "The bundled Xvfb executable is not available on PATH." >&2
  exit 1
fi
log "Using bundled Xvfb: $(command -v Xvfb)"

JACKETT_BIN="$(find "$ROOT/Jackett" -type f -name jackett -print -quit || true)"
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
