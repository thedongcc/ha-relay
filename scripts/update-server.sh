#!/usr/bin/env bash
# Update deployment files and the relay image from GitHub, then health-check it.
# Usage on the server: bash scripts/update-server.sh
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

if [[ ! -f .env ]]; then
  echo "缺少 .env。请先运行 bash scripts/setup-server.sh 或按 README 第 4 节配置。" >&2
  exit 1
fi
if ! command -v docker >/dev/null 2>&1 || ! docker compose version >/dev/null 2>&1; then
  echo "需要 Docker Engine 和 Docker Compose v2（docker compose 子命令）。" >&2
  exit 1
fi

echo "== 1/3 拉取 GitHub 上的最新部署配置 =="
if [[ -d .git ]]; then
  git pull --ff-only
fi

# Keep the image ID that is serving right now, so a failed update can be rolled
# back locally without touching the SQLite data volume or .env.
PREVIOUS_ID="$(docker compose images -q relay 2>/dev/null | head -n 1 || true)"
if [[ -n "$PREVIOUS_ID" ]]; then
  docker tag "$PREVIOUS_ID" ghcr.io/thedongcc/ha-relay:rollback
fi

echo "== 2/3 从 GHCR 拉取最新的中继镜像 =="
docker compose pull

echo "== 3/3 启动或更新容器并等待健康检查 =="

wait_for_healthy() {
  local attempts="$1"
  local _
  for ((_ = 0; _ < attempts; _++)); do
    if docker compose exec -T relay python -c \
      "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8080/healthz', timeout=3).read()" \
      >/dev/null 2>&1; then
      return 0
    fi
    sleep 1
  done
  return 1
}

show_failure() {
  echo "relay 没有通过启动或健康检查。" >&2
  docker compose ps >&2 || true
  docker compose logs --tail=100 relay >&2 || true
}

rollback() {
  if [[ -z "$PREVIOUS_ID" ]]; then
    return 1
  fi
  echo "尝试回滚到更新前的镜像（数据卷和配置不变）..." >&2
  if RELAY_IMAGE_TAG=rollback docker compose up -d --remove-orphans && wait_for_healthy 20; then
    docker compose ps || true
    return 0
  fi
  echo "回滚后的容器仍未恢复健康。" >&2
  docker compose ps >&2 || true
  return 1
}

# Compose may return non-zero directly from `up` when relay is unhealthy (for
# example because a newly generated bootstrap file is malformed). Do not let
# `set -e` skip logging and rollback in that case.
if ! docker compose up -d --remove-orphans; then
  show_failure
  if rollback; then
    echo "已回滚，旧版本已恢复运行。请保留上面的日志并检查本次更新。" >&2
    exit 1
  fi
  echo "启动失败且没有可用的回滚镜像。若是首次配置错误，请修正配置，或运行 bash scripts/reset-server.sh 清空演示数据后重新初始化。" >&2
  exit 1
fi

healthy=0
for _ in $(seq 1 45); do
  if docker compose exec -T relay python -c \
    "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8080/healthz', timeout=3).read()" \
    >/dev/null 2>&1; then
    healthy=1
    break
  fi
  sleep 1
done

if [[ "$healthy" == "1" ]]; then
  docker compose ps
  docker compose exec -T relay python -c \
    "import urllib.request; print(urllib.request.urlopen('http://127.0.0.1:8080/healthz', timeout=3).read().decode())"
  echo "更新完成。网页监控台和 App 均通过你的 HTTPS 域名访问。"
  exit 0
fi

echo "新容器在 45 秒内没有通过健康检查。" >&2
show_failure
if rollback; then
  echo "已回滚，旧版本已恢复运行。请保留上面的日志并检查更新。" >&2
  exit 1
fi
if [[ -z "$PREVIOUS_ID" ]]; then
  echo "本次没有可回滚的旧镜像。若是首次配置错误，请修正配置，或运行 bash scripts/reset-server.sh 清空演示数据后重新初始化。" >&2
else
  echo "更新失败，回滚后仍未恢复。请运行 docker compose ps 和 docker compose logs relay 排查。" >&2
fi
exit 1
