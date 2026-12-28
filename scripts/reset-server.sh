#!/usr/bin/env bash
# Reset the generated server deployment and run first-time setup again.
#
# This deletes .env, deploy/bootstrap.json, the relay/caddy containers and the
# relay_data, caddy_data and caddy_config volumes. It does not touch tracked
# source files or the git checkout. Meant for fixing an initial misconfiguration
# or clearing demo data, not for an existing production installation.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

ASSUME_YES=0
SETUP_ARGS=()
for arg in "$@"; do
  case "$arg" in
    --yes|-y)
      ASSUME_YES=1
      ;;
    --no-start)
      SETUP_ARGS+=("--no-start")
      ;;
    --help|-h)
      echo "用法：bash scripts/reset-server.sh [--yes] [--no-start]"
      echo "清空本目录生成的配置、Docker 数据卷与证书，然后重新运行 setup-server.sh。"
      echo "  --yes       不询问 RESET，直接清空（域名和实体仍由 setup 脚本询问）"
      echo "  --no-start  重新生成配置但不启动，等价于传给 setup-server.sh"
      exit 0
      ;;
    *)
      echo "未知参数：$arg" >&2
      echo "用法：bash scripts/reset-server.sh [--yes] [--no-start]" >&2
      exit 2
      ;;
  esac
done

if ! command -v docker >/dev/null 2>&1 || ! docker compose version >/dev/null 2>&1; then
  echo "需要 Docker Engine 和 Docker Compose v2（docker compose 子命令）。" >&2
  exit 1
fi
if [[ ! -f docker-compose.yml || ! -f scripts/setup-server.sh ]]; then
  echo "请在完整的 ha-relay 仓库根目录运行本脚本。" >&2
  exit 1
fi

echo "即将清空："
echo "  - relay / caddy 容器"
echo "  - Docker 命名卷 relay_data（SQLite 用户、设备与权限）、caddy_data（证书）、caddy_config"
echo "  - .env 和 deploy/bootstrap.json（已生成的令牌与配置）"
echo "git 仓库源码不会被删除。"
if [[ "$ASSUME_YES" -ne 1 ]]; then
  read -r -p "确认请输入 RESET（其他内容取消）：" ANSWER
  if [[ "$ANSWER" != "RESET" ]]; then
    echo "已取消，未修改任何内容。"
    exit 1
  fi
fi

echo "== 1/2 停止并删除容器、SQLite 数据和证书卷 =="
# Do not load .env here: it may be the broken/misconfigured file. The generated
# setup files use the default Compose project name, which is the checkout
# directory name, so the containers and named volumes are still found.
COMPOSE_DISABLE_ENV_FILE=1 COMPOSE_PROFILES=tls \
  docker compose --profile tls down -v --remove-orphans
rm -f -- .env deploy/bootstrap.json
echo "旧配置、SQLite 数据库和证书已清空；仓库源码和本地镜像保留。"

echo "== 2/2 重新运行首次配置 =="
exec bash scripts/setup-server.sh "${SETUP_ARGS[@]}"
