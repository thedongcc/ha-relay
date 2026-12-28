#!/usr/bin/env bash
# First-run setup for Ubuntu 24.04 + Docker.
# Generates .env and deploy/bootstrap.json with strong random tokens, then
# starts the relay through scripts/update-server.sh. Run it on the server from
# a fresh git clone: bash scripts/setup-server.sh
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

NO_START=0
if [[ "${1:-}" == "--no-start" ]]; then
  NO_START=1
elif [[ $# -gt 0 ]]; then
  echo "用法：bash scripts/setup-server.sh [--no-start]" >&2
  exit 2
fi

if [[ -e .env || -e deploy/bootstrap.json ]]; then
  echo "已存在 .env 或 deploy/bootstrap.json。为避免覆盖现有配置，本脚本停止。" >&2
  echo "要更新已有部署，请运行：bash scripts/update-server.sh" >&2
  exit 1
fi

for cmd in docker openssl python3; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "缺少命令：$cmd" >&2
    exit 1
  fi
done
if ! docker compose version >/dev/null 2>&1; then
  echo "需要 Docker Compose v2 插件（docker compose 子命令）。" >&2
  exit 1
fi
if [[ ! -f .env.example || ! -f deploy/bootstrap.example.json ]]; then
  echo "请在完整的仓库根目录运行本脚本。" >&2
  exit 1
fi

echo "首次配置：请先把域名的 A/AAAA 记录指向本服务器公网 IP，并在云安全组/防火墙放行 80、443（TCP）和 443（UDP）。"
read -r -p "1) 你的中继域名（例如 relay.example.com）: " DOMAIN
DOMAIN="${DOMAIN#http://}"
DOMAIN="${DOMAIN#https://}"
DOMAIN="${DOMAIN%%/*}"
DOMAIN="${DOMAIN,,}"
if [[ ! "$DOMAIN" =~ ^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$ || "$DOMAIN" != *.* ]]; then
  echo "域名格式不正确：$DOMAIN" >&2
  exit 1
fi

read -r -p "2) HAOS 中要允许控制的实体 ID（逗号分隔，例如 light.ke_ting_deng, switch.cha_zuo）: " RAW_ENTITIES
RAW_ENTITIES="${RAW_ENTITIES//,/ }"
read -r -a INPUT_ENTITIES <<< "$RAW_ENTITIES"
if [[ "${#INPUT_ENTITIES[@]}" -eq 0 ]]; then
  echo "至少需要一个实体 ID。" >&2
  exit 1
fi
ENTITIES=()
declare -A SEEN=()
for entity in "${INPUT_ENTITIES[@]}"; do
  entity="${entity,,}"
  if [[ ! "$entity" =~ ^(light|switch|sensor)\.[a-z0-9_]+$ ]]; then
    echo "不支持的实体 ID：$entity（应为 light.xxx、switch.xxx 或 sensor.xxx）" >&2
    exit 1
  fi
  if [[ -z "${SEEN[$entity]:-}" ]]; then
    ENTITIES+=("$entity")
    SEEN[$entity]=1
  fi
done

ADMIN_TOKEN="$(openssl rand -hex 32)"
USER_TOKEN="$(openssl rand -hex 32)"
DEVICE_TOKEN="$(openssl rand -hex 32)"

python3 - "$DOMAIN" "$ADMIN_TOKEN" "$USER_TOKEN" "$DEVICE_TOKEN" "${ENTITIES[@]}" <<'PY'
import json
import os
import pathlib
import sys

root = pathlib.Path.cwd()
domain, admin_token, user_token, device_token, *entities = sys.argv[1:]

bootstrap = {
    "users": [{"id": "owner", "name": "Owner", "token": user_token}],
    "devices": [{
        "id": "ha_home_001",
        "name": "Home Assistant",
        "token": device_token,
        "entities": entities,
    }],
    "permissions": {"owner": ["ha_home_001"]},
}
bootstrap_path = root / "deploy" / "bootstrap.json"
bootstrap_path.write_text(json.dumps(bootstrap, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
os.chmod(bootstrap_path, 0o600)
# The relay image intentionally runs as an unprivileged uid/gid 10001. A bind
# mount keeps the host ownership and mode, so a root-owned 0600 file is
# unreadable inside the container (PermissionError: /bootstrap.json). Give it
# to the container uid when running as root; non-root setups fall back to a
# read-only world-readable file. .env stays private because Compose reads it on
# the host and it is not bind-mounted into the container.
if hasattr(os, "chown"):
    try:
        os.chown(bootstrap_path, 10001, 10001)
    except OSError:
        os.chmod(bootstrap_path, 0o644)
        print("提示：当前用户无法把 bootstrap 转给容器 uid 10001，已设为 0644 供只读挂载。")

env_text = (root / ".env.example").read_text(encoding="utf-8")

def set_value(text, key, value):
    prefix = key + "="
    lines = text.splitlines()
    for index, line in enumerate(lines):
        if line.startswith(prefix):
            lines[index] = prefix + value
            return "\n".join(lines) + "\n"
    raise SystemExit(f"模板缺少 {key} 配置行")

env_text = set_value(env_text, "RELAY_DOMAIN", domain)
env_text = set_value(env_text, "RELAY_ADMIN_TOKEN", admin_token)
env_text = set_value(env_text, "COMPOSE_PROFILES", "tls")
env_text = set_value(env_text, "RELAY_BOOTSTRAP_HOST_FILE", "./deploy/bootstrap.json")
env_path = root / ".env"
env_path.write_text(env_text, encoding="utf-8")
os.chmod(env_path, 0o600)
PY

echo
echo "配置已生成：.env（权限 600）、deploy/bootstrap.json（已加入 .gitignore，并适配容器用户 uid 10001 的只读访问）。"
echo
echo "===== HAOS 加载项“配置”页填写 ====="
echo "relay_url: wss://${DOMAIN}/ws/bridge"
echo "device_id: ha_home_001"
echo "device_token: ${DEVICE_TOKEN}"
echo "allowed_entities:"
for entity in "${ENTITIES[@]}"; do
  echo "  - ${entity}"
done
echo "（上面的列表是 YAML 写法；在加载项“配置”页里通常是列表控件，逐个添加这些实体即可。）"
echo
echo "===== App 登录 ====="
echo "服务器地址: https://${DOMAIN}"
echo "用户 token: ${USER_TOKEN}"
echo
echo "===== 网页监控台 ====="
echo "地址: https://${DOMAIN}/"
echo "管理员 token: ${ADMIN_TOKEN}"
echo
echo "请先保存以上 token（之后也可在 .env、deploy/bootstrap.json 查看）。"
if [[ "$NO_START" -eq 1 ]]; then
  echo
  echo "已按 --no-start 保存配置，暂未拉取镜像。"
  echo "如需接入多个 HAOS，请先编辑 deploy/bootstrap.json 增加设备、用户和权限；"
  echo "完成后运行：bash scripts/update-server.sh"
  exit 0
fi
echo "然后按回车开始拉取镜像并启动。"
read -r -p "按回车继续（Ctrl+C 取消）..." _
bash scripts/update-server.sh
