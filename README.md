# Lighthouse

个人服务器上的轻量索引器服务，由 Caddy、Jackett 和 FlareSolverr 组成。

## 服务结构

- **Caddy**：唯一公网入口，使用现有自定义 DNS ACME 插件签发证书，并反向代理到 Jackett。
- **Jackett**：监听本机 `127.0.0.1:9117`，由 Caddy 对外提供 Web UI 和 Torznab API。
- **FlareSolverr**：监听本机 `127.0.0.1:8191`，只供 Jackett 内部调用，不经过 Caddy，也不对公网开放。

FlareSolverr 使用官方 Linux x64 预编译包，其中包含 Chromium。其 Linux 启动还需要 Xvfb；项目通过 Debian 12 独立构建并打包 Xvfb、非 glibc 动态库和核心 X11 字体，再随运行环境一起部署。启动脚本将打包目录中的 `Xvfb/bin` 加入 `PATH`，并由包装脚本设置私有动态库和资源路径。远程环境无需 Docker、Python 包安装或系统级 Xvfb 安装。

## 部署

GitHub Actions 使用 SFTP 将程序包和运行文件上传到远程容器：

- `Build Caddy`：构建带 `caddy-http-acme` 插件的 Caddy 并上传。
- `Deploy Jackett and FlareSolverr`：下载固定版本的官方 Linux x64 发布包并上传。
- `Build and Deploy Xvfb Runtime`：在 Debian 12 中构建 Xvfb 运行时包，检查动态库闭包和字体资源，并在干净的 PATH 前缀下启动虚拟显示进行冒烟测试。
- `Sync Runtime Files`：同步启动脚本、Caddyfile 和 Caddy ACME 配置。

当前发布版本：

| 服务 | 版本 |
| --- | --- |
| Jackett | `v0.25.257` |
| FlareSolverr | `v3.5.2` |

程序包直接解压覆盖各自现有的程序目录，不创建 `.new` 临时副本或保留版本备份；启动脚本只清理由旧版安装脚本生成的 `.Jackett.previous.*`、`.FlareSolverr.previous.*`、`.Xvfb.previous.*` 及对应 `.new.*` 目录，并且仅在正式安装目录已有可用程序时清理。启动脚本同时禁用 core dump，避免服务崩溃时生成大型转储文件占满容器磁盘。

远程容器需要提供 Bash、Python 3、tar、find 以及可执行 Linux x64 程序的运行环境。Xvfb 本体、所需的非 glibc 动态库和核心 X11 字体由 Actions 打包；目标容器只提供兼容的 glibc。Caddy、Jackett 和 FlareSolverr 均由启动脚本以前台子进程方式管理；某个服务退出后会单独重启。服务日志输出到宿主进程标准输出，不在项目目录持续写入日志文件。

## Jackett 手动配置

启动脚本只启动 Jackett，不生成或修改 Jackett 的管理密码、API Key、索引器或其他应用设置。

首次启动后，通过 Caddy 配置的域名访问 Jackett Web UI，并在界面中自行完成登录安全设置和索引器配置。

需要使用 FlareSolverr 时，在 Jackett 设置页手动填写：

```text
http://127.0.0.1:8191
```

Jackett 的运行配置由 Jackett 自己管理，保留在运行用户的默认配置目录 `~/.config/Jackett`。程序升级不会主动覆盖该目录。

## 网络边界

| 服务 | 监听地址 | 用途 |
| --- | --- | --- |
| Caddy | 公网 HTTPS | 唯一公网入口 |
| Jackett | `127.0.0.1:9117` | Caddy 反向代理 |
| FlareSolverr | `127.0.0.1:8191` | Jackett 内部调用 |

FlareSolverr 不应直接暴露到互联网。启动脚本显式设置 `HOST=127.0.0.1`，并且 Caddy 不为其配置路由。

## 存储与临时文件

- 不再部署 Bitmagnet 或 PostgreSQL。
- 不建立 DHT 爬取数据库。
- FlareSolverr 的浏览器临时目录在 `/dev/shm` 可用且至少有 256 MiB 空间时使用该内存文件系统；否则使用系统默认临时目录。
- Xvfb 的动态库和字体随独立运行时包部署，不需要在远程容器安装 X11 软件包。
- 不把服务日志写入项目目录。

旧版本遗留的 `postgres-data`、`postgres`、`bitmagnet` 等文件不会由新启动脚本自动删除，以免在没有确认的情况下删除既有数据。确认不再需要后，可在远程容器中手动清理。

## GitHub 配置

继续使用现有 SFTP 配置：

**Repository Variables**

- `SFTP_HOST`
- `SFTP_PORT`
- `SFTP_USER`
- `KNOWN_HOSTS`
- `CADDY_EMAIL`
- `HTTP_ACME_PARAMS_NAME`
- `ZEROSSL_KEY_ID`
- `CADDY_HOST`

**Repository Secrets**

- `SFTP_PASSWORD`
- `HTTP_ACME_ENDPOINT`
- `ZEROSSL_MAC_KEY`
