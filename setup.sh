export PGDATA="$PWD/postgres-data"
export PATH="$PWD/postgres/bin:$PATH"

find ./postgres/bin -type f -exec chmod +x {} +

# 初始化数据库
mkdir -p "$PGDATA"
./postgres/bin/initdb \
    -D "$PGDATA" \
    -U postgres \
    --auth=trust

# 启动服务端
./postgres/bin/pg_ctl \
    -D "$PGDATA" \
    -l "$PGDATA/server.log" \
    -o "-h 127.0.0.1 -p 5432" \
    -w start

# 验证连接
./postgres/bin/psql \
    -h 127.0.0.1 \
    -p 5432 \
    -U postgres \
    -d postgres \
    -c "SELECT version();"