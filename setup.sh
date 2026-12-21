set -e

echo "=== OS ==="
cat /etc/os-release

echo "=== GLIBC ==="
ldd --version | head -1

echo "=== Architecture ==="
uname -m

echo "=== Required GLIBC ==="
strings postgres/bin/initdb | grep -oE 'GLIBC_[0-9.]+' | sort -Vu | tail -1

if [ -f postgres.tar.gz ]; then
    mkdir -p postgres
    tar -xzf postgres.tar.gz -C postgres && rm postgres.tar.gz
fi

CURRENT_UID="$(id -u)"
CURRENT_GID="$(id -g)"
CURRENT_USER="$(getent passwd "$CURRENT_UID" 2>/dev/null | cut -d: -f1 || true)"

# Some container hosts assign a numeric UID without creating a passwd entry.
# Use the supplied USER name as a synthetic identity, with a safe fallback.
if [ -z "$CURRENT_USER" ]; then
    CURRENT_USER="${USER:-container}"
    CURRENT_USER="$(printf '%s' "$CURRENT_USER" | tr '[:upper:]' '[:lower:]' | tr -cd 'a-z0-9_-')"
    case "$CURRENT_USER" in
        [a-z_]* ) ;;
        * ) CURRENT_USER="u_$CURRENT_USER" ;;
    esac
    [ -n "$CURRENT_USER" ] || CURRENT_USER="container"

    NSS_WRAPPER_SO="$PWD/postgres/lib/libnss_wrapper.so"
    if [ ! -f "$NSS_WRAPPER_SO" ]; then
        echo "Missing $NSS_WRAPPER_SO; rebuild PostgreSQL with libnss-wrapper." >&2
        exit 1
    fi

    NSS_DIR="$PWD/.postgres-nss"
    mkdir -p "$NSS_DIR"
    CURRENT_HOME="${HOME:-$PWD}"

    printf '%s:x:%s:%s:Container User:%s:/bin/sh\n' \
        "$CURRENT_USER" "$CURRENT_UID" "$CURRENT_GID" "$CURRENT_HOME" > "$NSS_DIR/passwd"
    printf '%s:x:%s:\n' "$CURRENT_USER" "$CURRENT_GID" > "$NSS_DIR/group"
    chmod 755 "$NSS_DIR"
    chmod 644 "$NSS_DIR/passwd" "$NSS_DIR/group"

    export NSS_WRAPPER_PASSWD="$NSS_DIR/passwd"
    export NSS_WRAPPER_GROUP="$NSS_DIR/group"
    export LD_PRELOAD="$NSS_WRAPPER_SO${LD_PRELOAD:+:$LD_PRELOAD}"
fi

# Resolve the username through NSS after installing the temporary mapping.
CURRENT_USER="$(getent passwd "$CURRENT_UID" | cut -d: -f1)"

echo "Current UID: $CURRENT_UID"
echo "Current GID: $CURRENT_GID"
echo "Current User: $CURRENT_USER"

echo "PostgreSQL initializing..."

export PGDATA="$PWD/postgres-data"
export PATH="$PWD/postgres/bin:$PATH"
export PGUSER="$CURRENT_USER"
export PGPASSWORD=postgres
export LD_LIBRARY_PATH="$PWD/postgres/lib:$PWD/postgres/lib64:${LD_LIBRARY_PATH}"

mkdir -p "$PGDATA"
chmod 700 "$PGDATA"

find ./postgres/bin -type f -exec chmod +x {} +

# Initialize only a new, empty data directory.
if [ -f "$PGDATA/PG_VERSION" ]; then
    echo "Existing PostgreSQL cluster found (version $(cat "$PGDATA/PG_VERSION")); skipping initdb."
else
    if [ -n "$(find "$PGDATA" -mindepth 1 -maxdepth 1 -print -quit)" ]; then
        echo "ERROR: $PGDATA is not empty but has no PG_VERSION; refusing to overwrite it." >&2
        exit 1
    fi

    echo "Initializing PostgreSQL data directory..."
    initdb -D "$PGDATA" -U "$CURRENT_USER"
fi

# Start PostgreSQL only when it is not already running.
if pg_ctl -D "$PGDATA" status >/dev/null 2>&1; then
    echo "PostgreSQL is already running."
else
    echo "Starting PostgreSQL..."
    pg_ctl -D "$PGDATA" -l "$PGDATA/server.log" \
      -o "-h 127.0.0.1 -p 5432" -w start
fi

# Keep the application password synchronized on every startup.
psql -d postgres -v ON_ERROR_STOP=1 \
  -c "ALTER ROLE \"$CURRENT_USER\" WITH PASSWORD 'postgres';"

# Create the application database only when it does not already exist.
DATABASE_EXISTS="$(psql -d postgres -tAc "SELECT 1 FROM pg_database WHERE datname = 'bitmagnet'")"
if [ "$DATABASE_EXISTS" = "1" ]; then
    echo "Database bitmagnet already exists."
else
    createdb bitmagnet
fi

# Register every extension required by the Bitmagnet migrations.
psql -d bitmagnet -v ON_ERROR_STOP=1 \
  -c 'CREATE EXTENSION IF NOT EXISTS pg_trgm;' \
  -c 'CREATE EXTENSION IF NOT EXISTS btree_gin;'

# The PostgreSQL server inherited LD_PRELOAD when it was started.
# The shell no longer needs to preload the wrapper for unrelated programs.
unset LD_PRELOAD

echo "PostgreSQL ready."

# Caddy
echo "Caddy initializing..."

export CADDY_EMAIL=$(cat CADDY_EMAIL)
export HTTP_ACME_ENDPOINT=$(cat HTTP_ACME_ENDPOINT)
export HTTP_ACME_PARAMS_NAME=$(cat HTTP_ACME_PARAMS_NAME)
export ZEROSSL_KEY_ID=$(cat ZEROSSL_KEY_ID)
export ZEROSSL_MAC_KEY=$(cat ZEROSSL_MAC_KEY)
export CADDY_HOST=$(cat CADDY_HOST)

chmod +x caddy
./caddy validate --config /home/container/Caddyfile --adapter caddyfile
GODEBUG=http2client=0 ./caddy start --config /home/container/Caddyfile --adapter caddyfile > ./caddy.log 2>&1 < /dev/null &

echo "Caddy initialized."

echo "=== DHT UDP sockets ==="
ss -lunp | grep -E ':25673\b'

# Bitmagnet
echo "Bitmagnet initializing..."

export PATH="$PWD/bitmagnet:$PATH"

chmod +x ./bitmagnet/bitmagnet

DHT_SERVER_PORT=25673 \
HTTP_SERVER_LOCAL_ADDRESS=":8000" \
TMDB_API_KEY=$(cat TMDB_API_KEY) \
LOG_FILE_ROTATOR_PATH=./bitmagnet/log_rotator \
POSTGRES_USER="$CURRENT_USER" \
POSTGRES_PASSWORD=postgres \
nohup ./bitmagnet/bitmagnet worker run --all > ./bitmagnet.log 2>&1 &

# log

tail -f ./postgres-data/server.log ./caddy.log ./bitmagnet.log