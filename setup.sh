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

CURRENT_UID="$(id -u)"       # 当前用户 UID
CURRENT_GID="$(id -g)"       # 当前用户 GID
CURRENT_USER="$(id -un)"     # 当前用户名

echo "Current UID: $CURRENT_UID"
echo "Current GID: $CURRENT_GID"
echo "Current User: $CURRENT_USER"

echo "PostgreSQL initializing..."

export PGDATA="$PWD/postgres-data"
export PATH="$PWD/postgres/bin:$PATH"
export PGUSER="$CURRENT_USER"
export PGPASSWORD=postgres
export LD_LIBRARY_PATH="$PWD/postgres/lib:$PWD/postgres/lib64:${LD_LIBRARY_PATH}"

find ./postgres/bin -type f -exec chmod +x {} +

# 初始化
initdb -D "$PGDATA" -U postgres

# 启动
pg_ctl -D "$PGDATA" -l "$PGDATA/server.log" \
  -o "-h 127.0.0.1 -p 5432" -w start

# 创建 bitmagnet 数据库
createdb bitmagnet

echo "PostgreSQL initialized."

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