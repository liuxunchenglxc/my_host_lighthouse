export PGDATA="$PWD/postgres-data"
export PATH="$PWD/postgres/bin:$PATH"
export PGUSER=postgres
export PGPASSWORD=postgres

find ./postgres/bin -type f -exec chmod +x {} +

# 初始化
initdb -D "$PGDATA" -U postgres

# 启动
pg_ctl -D "$PGDATA" -l "$PGDATA/server.log" \
  -o "-h 127.0.0.1 -p 5432" -w start

# 设置密码
psql -d postgres -c \
  "ALTER USER postgres WITH PASSWORD 'postgres';"

# 创建 bitmagnet 数据库
createdb bitmagnet

export PATH="$PWD/bitmagnet:$PATH"

chmod +x ./bitmagnet/bitmagnet

bitmagnet worker run --all