#!/usr/bin/env bash
# First-run setup for Ubuntu 24.04 + Docker (the simplest HTTP deployment).
# Copies .env.example to .env, prints the login account and server address,
# then starts the relay through scripts/update-server.sh.
# Usage: bash scripts/setup-server.sh [--no-start]
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

NO_START=0
if [[ "${1:-}" == "--no-start" ]]; then
  NO_START=1
elif [[ $# -gt 0 ]]; then
  echo "用法：bash scripts/setup-server.sh [--no-start]" >&2
  exit 2
fi

if [[ -e .env ]]; then
  echo "已存在 .env。为避免覆盖现有配置，本脚本停止。" >&2
  echo "要更新已有部署，请运行：bash scripts/update-server.sh" >&2
  exit 1
fi

if ! command -v docker >/dev/null 2>&1; then
  echo "缺少命令：docker" >&2
  exit 1
fi
if ! docker compose version >/dev/null 2>&1; then
  echo "需要 Docker Compose v2 插件（docker compose 子命令）。" >&2
  exit 1
fi
if [[ ! -f .env.example ]]; then
  echo "请在完整的仓库根目录运行本脚本。" >&2
  exit 1
fi

cp .env.example .env
chmod 600 .env

read_env() {
  local key="$1" default="$2" value
  value="$(grep -E "^${key}=" .env | head -n 1 | cut -d= -f2- || true)"
  printf '%s' "${value:-$default}"
}

USERNAME="$(read_env RELAY_USERNAME admin)"
PASSWORD="$(read_env RELAY_PASSWORD admin123)"
PORT="$(read_env RELAY_PORT 8080)"
HOST_IP="$(hostname -I 2>/dev/null | awk '{print $1}')"
HOST_IP="${HOST_IP:-<服务器IP>}"

echo
echo "配置已生成：.env（权限 600，可编辑账号密码和端口）。"
echo
echo "===== App 登录 ====="
echo "服务器地址: ${HOST_IP}:${PORT}"
echo "用户名: ${USERNAME}"
echo "密码: ${PASSWORD}"
echo
echo "===== 网页监控台 ====="
echo "地址: http://${HOST_IP}:${PORT}/"
echo "用户名: ${USERNAME}"
echo "密码: ${PASSWORD}"
echo
echo "===== HAOS 加载项 HA Relay Bridge 配置 ====="
echo "relay_url: ${HOST_IP}:${PORT}"
echo "device_name: Home Assistant"
echo "（加载项只需填写服务器地址即可，不需要 token 或实体白名单。）"
echo
echo "如果手机无法访问，请在云服务器安全组/防火墙放行 TCP ${PORT} 端口。"
echo "如需 HTTPS，可自行在服务器前加 Nginx/Caddy 反向代理，并在 App 中填写 https:// 地址。"
if [[ "$NO_START" -eq 1 ]]; then
  echo
  echo "已按 --no-start 保存配置，暂未拉取镜像。"
  echo "完成后运行：bash scripts/update-server.sh"
  exit 0
fi
if [[ -t 0 ]]; then
  echo
  read -r -p "按回车开始拉取镜像并启动（Ctrl+C 取消）..." _ || true
fi
bash scripts/update-server.sh
