# HA Relay · 多设备 Home Assistant 中继

[![Build add-on](https://github.com/thedongcc/ha-relay/actions/workflows/build-addon.yml/badge.svg)](https://github.com/thedongcc/ha-relay/actions/workflows/build-addon.yml)
[![Build Android demo APK](https://github.com/thedongcc/ha-relay/actions/workflows/build-app.yml/badge.svg)](https://github.com/thedongcc/ha-relay/actions/workflows/build-app.yml)
[![Build relay server](https://github.com/thedongcc/ha-relay/actions/workflows/build-server.yml/badge.svg)](https://github.com/thedongcc/ha-relay/actions/workflows/build-server.yml)

让多个 HAOS 设备通过加载项主动连接一台中继服务器；Android App 带用户 token 和 `device_id` 发请求，中继只转发白名单内的开关灯/开关动作。HAOS 不需要公网 IP，也不用在路由器上开端口。

- **GitHub 仓库**：<https://github.com/thedongcc/ha-relay>
- **HAOS 加载项仓库地址**：`https://github.com/thedongcc/ha-relay`
- **Android 安装包**：从 [GitHub Releases](https://github.com/thedongcc/ha-relay/releases/latest) 下载 `ha-relay-app-debug.apk`（Debug 签名，仅用于演示）。
- **Ubuntu/Docker 服务器部署**：见 [第 4 节](#4-在-ubuntu-2404-服务器上部署ghcr-镜像--caddy-自动-https)；首次运行一个交互脚本，之后更新也只需一条命令。
- **方案说明**：[docs/solution.md](docs/solution.md)
- **项目进度、历史与最新需求总结**：[docs/project-summary.md](docs/project-summary.md)（截至 2026-12-29；其中最新简化要求尚未实现）

![HA Relay 服务器网页监控台：2 台设备，1 台在线，1 台离线](docs/images/dashboard.png)

> 当前是可运行、可继续开发的 Demo。真实公网部署前必须替换 demo token 并使用 HTTPS/WSS。方案取舍和后续路线见 [docs/solution.md](docs/solution.md)。

## 1. 已实现的功能

| 部分 | 位置 | 内容 |
|---|---|---|
| 中继服务器 | [server/](server/) | aiohttp + SQLite；用户 token 与设备 token 分离；用户-设备权限；设备在线表；请求/响应关联；超时；短时幂等；白名单；健康检查；Dockerfile |
| 服务器网页监控台 | [dashboard.html](server/relay/dashboard.html) | `/` 设备总览：设备总数、在线/离线数量、在线率、最近心跳、已在线时长、最后在线、允许的实体、搜索和状态筛选、每 5 秒自动刷新 |
| HAOS 加载项 | [ha_relay_bridge/](ha_relay_bridge/) | 仓库根级加载项；读取 HA 配置；WSS 长连接；心跳；并发请求；指数退避重连；调用 Supervisor 注入的本机 HA API |
| Android App | [app/](app/) | Flutter；连接页、在线设备/最近同步概览、每 10 秒自动刷新（可暂停、前后台自动启停）、设备/实体状态、**“快捷示例 · 一键开关灯”按钮**、实体开关、手动刷新、加载/离线/错误/重试状态 |
| 加载项自动构建 | [.github/workflows/build-addon.yml](.github/workflows/build-addon.yml) | 推送改动后由 GitHub Actions 构建 amd64/aarch64 镜像，推送到 `ghcr.io/thedongcc/ha-relay-bridge` 并发布多架构 manifest |
| 服务器镜像自动构建 | [.github/workflows/build-server.yml](.github/workflows/build-server.yml) | 自动跑 21 个 Python 测试，构建并冒烟测试中继容器，推送 `ghcr.io/thedongcc/ha-relay:版本号` 与 `:latest` 到 GHCR |
| Android 自动构建 | [.github/workflows/build-app.yml](.github/workflows/build-app.yml) | 推送 App 改动后由 GitHub Actions 跑静态检查与测试、构建 debug APK，并用固定的更新密钥签名，再按 `pubspec.yaml` 版本发布到 GitHub Release（例如 `app-v1.2.0`） |
| 服务器部署 | [docker-compose.yml](docker-compose.yml)、[scripts/setup-server.sh](scripts/setup-server.sh)、[scripts/update-server.sh](scripts/update-server.sh)、[scripts/reset-server.sh](scripts/reset-server.sh) | 服务器只拉 GHCR 镜像不本地编译；Caddy 自动 HTTPS/WSS；首次生成强随机令牌；一条命令更新，启动或健康检查失败自动回滚镜像；配置填错可一条命令清空重来 |
| 模拟与测试 | [server/demo/](server/demo/)、[server/tests/](server/tests/)、[app/test/](app/test/) | 本地模拟 HAOS 设备；真实加载项代码 + 假 HA API 的端到端测试；Flutter 单元/组件测试 |

### 动作白名单

仅支持以下 5 个动作，动作域必须与实体域一致：

- `light.turn_on`、`light.turn_off`
- `switch.turn_on`、`switch.turn_off`
- `state.get`（只读，不调用服务）

每个设备在中继和加载项两端各有一份 `allowed_entities` 白名单。中继不代理任意 URL，也不把完整 Home Assistant 暴露给 App。

### 接口

除 `/healthz`、`/`、`/dashboard`、`/ws/bridge` 外，接口均需要 Bearer token。

| 方法与路径 | 鉴权 | 用途 |
|---|---|---|
| `GET /healthz` | 无 | 存活检查 |
| `GET /` 或 `/dashboard` | 无（页面自身要求输入管理员令牌） | 设备监控台 HTML |
| `GET /api/v1/admin/overview` | 管理员令牌 `RELAY_ADMIN_TOKEN` | 全部设备及在线状态、统计、服务器时间；管理员令牌未配置时返回 `503 dashboard_disabled` |
| `GET /api/v1/devices` | App 用户 token | 当前用户可访问的设备、在线状态、允许的实体 |
| `POST /api/v1/devices/{device_id}/commands` | App 用户 token | 下发命令；JSON：`{"request_id":"...","action":"light.turn_on","entity_id":"light.demo_kitchen"}` |
| `GET /ws/bridge` | 设备 token 握手 `hello` | HAOS 加载项的 WSS 长连接 |

命令接口使用 App 提供的 `request_id` 做短时幂等（默认 60 秒）；离线返回 `503 device_offline`，等待超时返回 `504 device_timeout`，越权返回 `403 forbidden`，未知实体/动作返回 `422`。网页监控台的管理员令牌只存在浏览器 `sessionStorage`，关闭标签页失效；管理员令牌和 App 用户 token 是两种不同的凭据。

## 2. 在 HAOS 中添加仓库并安装加载项（用户直接安装）

加载项清单和 `repository.yaml` 都在 GitHub 仓库中，不需要复制源码、不需要本地编译：

1. Home Assistant → **设置 → 加载项 → 加载项商店**。
2. 右上角 **⋮ → 仓库**，添加：
   ```text
   https://github.com/thedongcc/ha-relay
   ```
3. 关闭弹窗并刷新加载项商店，应看到 **HA Relay Bridge**（版本 `0.2.0`）。进入详情页点击 **安装**。
4. 打开该加载项的 **配置**：
   - `relay_url`：`wss://你的中继域名/ws/bridge`
   - `device_id`：这台 HAOS 在中继数据库中的 ID。按第 4 节脚本部署时填 `ha_home_001`；本地演示用 `ha_demo_001`
   - `device_token`：该设备独立的 token（不是 App 的用户 token）
   - `allowed_entities`：按第 4 节脚本输出填写，例如你家的 `light.xxx`、`switch.xxx`；本地演示才用 `light.demo_kitchen`
5. 保存并 **启动**。成功时日志出现 `connected to relay device_id=...`。

> 用第 4 节部署正式服务器时，`relay_url`、`device_id`、`device_token`、`allowed_entities` 都以 `setup-server.sh` 最后一次打印的值为准，不要填 demo 值。修改配置后保存并重启加载项。

安装时 Supervisor 会从 GHCR 拉取 `ghcr.io/thedongcc/ha-relay-bridge`。`homeassistant_api: true` 让 Supervisor 注入 `SUPERVISOR_TOKEN`；加载项只调用 `http://supervisor/core/api`，不把长期 HA token 放进 App 或中继。

### 如何点击更新

发布新版本时，项目维护者流程是：修改 `ha_relay_bridge` → 更新 [config.yaml](ha_relay_bridge/config.yaml) 中的 `version` → 推送 `main`。GitHub Actions 自动构建并推送同版本号的多架构镜像，随后在 **加载项商店 → 右上角检查更新/重新加载**，**HA Relay Bridge** 详情页会出现 **更新** 按钮，点击即可拉取新镜像并保留原配置。

- 本次仓库里配置版本为 `0.2.0`，首次发布由 GitHub Actions 完成构建；构建/发布状态见 [Actions](https://github.com/thedongcc/ha-relay/actions)。
- 更新是否出现取决于：镜像包含新版本 tag 且为公开可拉取、加载项 `version` 已提高、Supervisor 已刷新仓库。
- 当前没有在真实 HAOS 上做安装/点击更新的验收（本机没有 HAOS）；首次在 HAOS 上安装后请查看 Supervisor 日志确认拉取成功。

本地加载项源码入口是 [ha_relay_bridge/](ha_relay_bridge/)，包含 `config.yaml`、`Dockerfile`、`requirements.txt` 和 Python 源码。可调环境变量（本地直跑）：`RELAY_URL`、`DEVICE_ID`、`DEVICE_TOKEN`、`ALLOWED_ENTITIES`、`SUPERVISOR_TOKEN`、`HA_URL`、`RELAY_OPTIONS_FILE`。正常安装时使用 HA 的“配置”页生成 `/data/options.json`，不需要手动设置这些变量。

> 一个加载项实例对应一台 HAOS；多台 HAOS 分别安装，用不同的 `device_id` 和 `device_token` 连接同一个中继。

## 3. 本地快速体验（不需要真实 HAOS）

### 准备

- Python 3.11+（本机用 3.14 测试）；`python -m pip install -r server/requirements.txt`
- Flutter 3.38+ / Dart 3.10+ 与 Android SDK（仅从源码构建 App 时需要）
- 可选 Docker（仅部署时使用）

### 3.1 启动中继服务器

在 `server/` 目录执行。Linux/macOS：

```bash
cd server
python -m pip install -r requirements.txt
RELAY_ADMIN_TOKEN=choose-a-long-admin-token \
RELAY_BOOTSTRAP_FILE=./demo/bootstrap.json \
RELAY_DB_PATH=./data/relay.db \
python -m relay
```

Windows PowerShell：

```powershell
cd server
python -m pip install -r requirements.txt
$env:RELAY_ADMIN_TOKEN = 'choose-a-long-admin-token'
$env:RELAY_BOOTSTRAP_FILE = "$PWD\demo\bootstrap.json"
$env:RELAY_DB_PATH = "$PWD\data\relay.db"
python -m relay
```

默认监听 `0.0.0.0:8080`，SQLite 写入 `./data/relay.db`。`RELAY_BOOTSTRAP_FILE` 只在数据库为空时装入演示数据。演示数据：

| 用户 | 用户 token | 可访问设备 |
|---|---|---|
| `demo_user` | `demo-user-token-2026` | `ha_demo_001`、`ha_demo_002` |
| `other_user` | `other-user-token-2026` | 无（验证 403） |

### 3.2 打开服务器网页监控台

浏览器打开 <http://127.0.0.1:8080/>，输入启动时设置的 `RELAY_ADMIN_TOKEN`。

- 页面显示：设备总数、在线数、离线数、在线率、最近同步时间；
- 每台设备显示名称、`device_id`、在线/离线、最近心跳、已在线时长、最后在线时间、当前状态和允许的实体；
- 可按在线/离线筛选、按名称或 ID 搜索、手动刷新、退出登录；每 5 秒自动刷新。
- 如果未设置 `RELAY_ADMIN_TOKEN`，页面可打开但登录会提示未启用；请停止服务后设置环境变量再启动。

### 3.3 启动模拟 HAOS 设备

另开一个终端，在 `server/` 目录执行（启动一台，便于看到另一台离线状态）：

```bash
python demo/sim_ha.py
```

再启动第二台（可选）：

```bash
python demo/sim_ha.py --device-id ha_demo_002 --device-token demo-device-token-002 \
  --entities light.demo_study switch.demo_study_fan
```

`sim_ha.py` 只用于本地演示：用和真实加载项相同的小型 WebSocket 协议连接中继，在内存中模拟灯、开关和传感器，不调用 Home Assistant。刷新监控台即可看到在线数量变化。

### 3.4 安装 Android App、命令行更新并一键开关灯

- 从 [Releases](https://github.com/thedongcc/ha-relay/releases/latest) 下载 `ha-relay-app-debug.apk`。当前 App 版本 `1.2.0+4`，Android 7.0+，debug 构建约 137 MB。固定下载地址：`https://github.com/thedongcc/ha-relay/releases/latest/download/ha-relay-app-debug.apk`。
- 安装后在连接页填写：
  - Android 模拟器：`http://10.0.2.2:8080`
  - USB 真机可先执行 `adb reverse tcp:8080 tcp:8080`，再填 `http://127.0.0.1:8080`
  - 局域网真机：填服务器的局域网 IP，例如 `http://192.168.1.10:8080`，并保证电脑防火墙放行 8080
  - 用户 token：`demo-user-token-2026`
- 连接成功后，首页顶部有 **“快捷示例 · 一键开关灯”** 卡片。点击按钮，App 会向允许列表中第一盏在线设备的灯发送 `light.turn_on` 或 `light.turn_off`，并刷新实体状态。演示数据里是 `light.demo_kitchen`；正式部署时会自动用你自己白名单里的第一盏 `light.*`。
- **自动刷新**：设备页顶部会显示“在线设备 x / y”、最近同步时间和“每 10 秒自动刷新”。默认每 10 秒重新获取设备在线状态与已授权实体状态，只发送只读请求，不会操作设备；卡片右侧开关可暂停/恢复自动刷新。App 切到后台会自动停止轮询，回到前台会立即同步一次并恢复计时。自动刷新失败时保留上次状态并显示可重试的提示。
- 下方设备列表中的实体卡片也支持开关灯/开关和刷新状态。连接页的服务器地址和用户令牌输入框均为**普通键盘明文显示**，连接页会说明这一点；令牌只保存在本次运行内存中，不写入磁盘，重启后需要重新输入。
- **超时提示**：中继等待设备默认 15 秒，App 的 HTTP 超时为 30 秒。正常情况下设备超时会先收到中继返回的可重试 `device_timeout`；若网络丢包、地址不可达或服务器未响应，App 在 30 秒后才显示 `client_timeout`，消息会带上实际等待秒数、所填服务器地址和排查建议。先确认手机浏览器能打开 `https://你的域名/healthz`，并检查手机网络。

**用命令行更新 App**（Windows PowerShell；需要 `adb`，手机开启“USB 调试”并授权电脑）：

```powershell
# 1. 下载最新 Release 的 APK（latest 地址会随新版本自动指向最新包）
curl.exe -L -f --retry 3 -o ha-relay-app-debug.apk "https://github.com/thedongcc/ha-relay/releases/latest/download/ha-relay-app-debug.apk"

# 2. 确认手机已连接
adb devices

# 3. 仅在第一次从 1.1.0 升级到 1.1.1 时需要：旧包使用临时调试签名，先卸载一次
adb uninstall com.harelay.ha_relay_app
adb install ha-relay-app-debug.apk

# 4. 从 1.1.1 起，以后版本可直接覆盖更新（不需要先卸载）
adb install -r ha-relay-app-debug.apk
```

Linux/macOS 第 1 步把 `curl.exe` 换成 `curl`，其他相同。没有数据线时，也可以把最新 APK 下载到手机直接覆盖安装。**升级 App 不需要操作服务器或 HAOS**，三者独立更新。

1.1.0 在 GitHub Actions 中用临时 debug 密钥签名，所以那个包的私钥没有保留、无法为它签发同签名的新包；1.1.1 起流水线用仓库 Secrets 里固定的更新密钥签名，之后的 APK 可以连续覆盖安装。维护者需妥善离线备份 `ANDROID_KEYSTORE_*` 对应的密钥和密码；丢失私钥后同样只能卸载重装。卸载不会影响服务器和 HAOS，App 内本来也不持久化地址和 token。

从源码运行/构建：

```bash
cd app
flutter pub get
flutter run
# 或
flutter build apk --debug --dart-define=RELAY_BASE_URL=http://10.0.2.2:8080
```

Debug 构建允许本地明文 HTTP；公开发布必须使用 HTTPS/WSS。不要把真实 token 写进发布 APK。

### 3.5 运行测试

```bash
# 服务器：21 个测试
cd server && python -m unittest discover -s tests -v

# Flutter：静态检查 + 19 个测试
cd app && flutter analyze && flutter test
```

## 4. 在 Ubuntu 24.04 服务器上部署（GHCR 镜像 + Caddy 自动 HTTPS）

服务器只运行两个容器：**relay**（拉取 GitHub Actions 构建并推送到 GHCR 的镜像；不在服务器上编译）和 **Caddy**（自动申请/续期 HTTPS 证书，同时代理 HTTPS 与 WSS）。SQLite 与证书放在 Docker 命名卷里，更新不丢数据。

### 4.1 前置条件

- Ubuntu 24.04，已经有 Docker Engine 与 Compose v2，以及 `git`、`curl`、`openssl`、`python3`。
- 把一个域名（例如 `relay.example.com`）的 **A/AAAA** 记录指向服务器公网 IP；云安全组放行 `80/tcp`、`443/tcp`、`443/udp`。若启用了 UFW，执行：

```bash
sudo ufw allow 80/tcp
sudo ufw allow 443/tcp
sudo ufw allow 443/udp
```

### 4.2 首次部署：一个交互脚本

```bash
sudo mkdir -p /opt/ha-relay
sudo chown "$USER":"$USER" /opt/ha-relay
git clone https://github.com/thedongcc/ha-relay.git /opt/ha-relay
cd /opt/ha-relay
bash scripts/setup-server.sh
```

脚本会：

1. 询问域名和要允许控制的实体 ID（例如 `light.ke_ting_deng, switch.cha_zuo`），去重并校验；
2. 用 `openssl rand -hex 32` 生成管理员、App 用户、HAOS 设备三个独立 token；
3. 写入 `.env`（权限 `600`）与 `deploy/bootstrap.json`（两者都已加入 `.gitignore`，不会提交到 GitHub）；bootstrap 会只读挂载进 relay 容器，所以脚本会把它的属主设为容器用户 `10001:10001`、权限 `600`。如果你以非 root 用户运行 setup、无法执行 `chown`，脚本会自动退回到 `644` 以保证容器能读取；
4. 拉取镜像、启动 relay + Caddy、做健康检查。

按脚本最后打印的值填写（**不要继续使用 demo token**）：

| 位置 | 填写内容 |
|---|---|
| HAOS → 已安装的 HA Relay Bridge → 配置 | `relay_url: wss://你的域名/ws/bridge`，`device_id: ha_home_001`，`device_token` 用脚本输出，`allowed_entities` 逐个添加脚本列出的实体 |
| Flutter App 登录页 | 服务器地址 `https://你的域名`，用户 token 用脚本输出 |
| 浏览器监控台 | 打开 `https://你的域名/`，输入管理员 token |

保存加载项配置后重启加载项，日志应出现 `connected to relay`。镜像首次构建或服务器拉取较慢时，等 GitHub Actions 的 **Build relay server** 变绿后，在服务器 `cd /opt/ha-relay && bash scripts/update-server.sh` 即可重试。

**想一开始就接多台 HAOS**：先运行 `bash scripts/setup-server.sh --no-start`，编辑 `deploy/bootstrap.json`，按同样结构增加设备、用户、权限（每台设备用自己的随机 token，可用 `openssl rand -hex 32` 生成），再执行 `bash scripts/update-server.sh`。`bootstrap` 只在全新数据库首次启动时导入；当前网页是只读监控台，不支持在线添加设备。已有数据后要增删设备需维护 SQLite 或清空数据卷重新初始化。

> **重要**：`deploy/bootstrap.json` 只在全新的 `relay_data` 卷上首次启动时导入。之后再修改它不会覆盖数据库里的旧用户、设备 token 或实体白名单；如果重新运行过 setup 但没清空数据卷，新生成的 HAOS token、App token、管理员 token 都不会生效。需要彻底重来时请按 [4.5 节](#45-配置填错或首次启动失败重新初始化) 操作。

**不用脚本的手动方式**：

```bash
cp .env.example .env
cp deploy/bootstrap.example.json deploy/bootstrap.json
chmod 600 .env deploy/bootstrap.json
# 编辑 .env：域名、RELAY_ADMIN_TOKEN
# 编辑 deploy/bootstrap.json：用户/设备 token 与实体白名单
bash scripts/update-server.sh
```

### 4.3 检查运行状态

```bash
cd /opt/ha-relay
docker compose ps
docker compose logs --tail=100 relay
curl -fsS https://你的域名/healthz
```

`healthz` 返回 JSON，含 `ok`、`version`（本次为 `1.0.0`）。刚启动时若 `curl` 失败，等几秒再看 `docker compose logs caddy`（首次签发证书需要时间）。网页监控台会显示注册设备总数、在线数、离线数，以及每台设备的在线状态、最近心跳、已在线时间和允许的实体；状态来自真实的 WebSocket 连接。

### 4.4 后续更新：一条命令

```bash
cd /opt/ha-relay && bash scripts/update-server.sh
```

脚本会 `git pull --ff-only` → 记录当前镜像用于回滚 → `docker compose pull` → `docker compose up -d` → 等待健康检查最多 45 秒。失败时打印 relay 日志并自动把容器切回上一个镜像。更新不会删除 SQLite 数据卷。

- **发布新服务器版本**：修改仓库并提升 `server/relay/__init__.py` 的 `__version__` → 推送 `main` → 等 GitHub Actions **Build relay server** 成功（单元测试 → 构建镜像 → 容器冒烟测试 → 推送 `ghcr.io/thedongcc/ha-relay:版本号` 与 `:latest`）→ 在服务器运行上面的命令。
- **只镜像跟随最新构建**：`.env` 保持 `RELAY_IMAGE_TAG=latest`；要固定版本则改成例如 `RELAY_IMAGE_TAG=1.0.0`，改完重新运行更新脚本。同一个版本号再次推送会覆盖同名镜像 tag，正式发布请先提升版本号。
- **只改 `.env`、`docker-compose.yml` 或 `deploy/Caddyfile`**：在服务器改 `.env` 后运行更新脚本；Compose/Caddy 改动提交到 GitHub 后，服务器先跑一次更新脚本拉配置，再启动即可（脚本中的 `git pull` 会带上配置）。
- **没有自动更新的守护进程**（例如 Watchtower），什么时候更新由你执行命令决定；需要定时更新可自行加一条 cron 调用更新脚本。
- **不要在有真实数据时运行 `docker compose down -v`**：它会删除 `relay_data`、`caddy_data`、`caddy_config` 卷。确实要重新初始化时请使用下一节的 reset 脚本（同样会清空数据，但会一并清理旧 `.env`、bootstrap 并重新引导配置）。

### 4.5 配置填错或首次启动失败：重新初始化

首次配置的典型故障：

- `dependency failed to start: container ha-relay-relay-1 is unhealthy`：relay 没有通过启动或健康检查。先看日志定位原因；
- 日志出现 `PermissionError: [Errno 13] Permission denied: '/bootstrap.json'`：宿主机上的 bootstrap 文件属主是 `root:root` 且权限 `600`，而 relay 容器以 uid `10001` 运行，只读挂载后无法读取。你不需要再次重置，在服务器执行 `chown 10001:10001 deploy/bootstrap.json && chmod 600 deploy/bootstrap.json`，然后执行 `bash scripts/update-server.sh` 即可；服务器以 root 运行 setup 时新版脚本会自动完成这一步；
- 网页监控台提示管理员 token 错误、App 返回 401、HAOS 一直连不上：通常是重新配置后 token 与旧数据库不一致，或 HAOS 加载项仍在用上一次打印的值；
- 改了 `deploy/bootstrap.json` 的实体白名单或 token，但没有任何变化：bootstrap 只导入空数据库，旧卷仍然存在。

先在服务器保存诊断信息（可选，但排查时有用）：

```bash
cd /opt/ha-relay
docker compose ps
docker compose logs --tail=120 relay
```

如果确认是配置错误、且这是刚部署还没有真实业务数据，可以直接清空重来：

```bash
cd /opt/ha-relay
git pull --ff-only
bash scripts/reset-server.sh --yes
```

`reset-server.sh` 会：

1. 停止并删除本项目的 relay/caddy 容器；
2. 删除 `relay_data`（SQLite 用户、设备、权限）、`caddy_data`（证书）、`caddy_config` 卷；
3. 删除 `.env` 与 `deploy/bootstrap.json`；
4. 自动重新运行 `setup-server.sh`，请你重新输入域名与实体 ID，生成全新的三组 token 并启动。

仓库源码不会被删除。`--yes` 只跳过“输入 RESET 确认删除”这一步，域名、实体仍会询问；若想先只生成配置，用 `bash scripts/reset-server.sh --yes --no-start`，编辑 `deploy/bootstrap.json` 后再执行 `bash scripts/update-server.sh`。

重置后需要把 **新打印的** 设备 token 和实体列表重新填进 HAOS 加载项配置并重启，同时更新 App 与网页监控台的登录信息。如果已经有真实数据，请先备份 `relay_data` 卷，不要直接重置。

### 4.6 环境变量一览

`.env` 中由 Compose 读取的主要变量：

| 变量 | 默认值 | 说明 |
|---|---|---|
| `RELAY_DOMAIN` | `relay.example.com` | Caddy 的对外域名，必须解析到服务器 |
| `COMPOSE_PROFILES` | 模板为 `tls` | `tls` 会启动 Caddy；留空则只启动 relay |
| `RELAY_ADMIN_TOKEN` | 空 | 网页监控台管理员令牌；生产应由 setup 脚本生成，不能留空 |
| `RELAY_BOOTSTRAP_HOST_FILE` | `./server/demo/bootstrap.json` | 挂载到容器 `/bootstrap.json` 的宿主机文件；生产用 `./deploy/bootstrap.json` |
| `RELAY_IMAGE_TAG` | `latest` | GHCR 服务器镜像 tag，可改为版本号固定 |
| `RELAY_BIND_PORT` | `8080` | 仅绑定 `127.0.0.1` 的本地调试端口，不对外暴露 |

relay 容器内主要变量（Compose 已传入，通常不用改）：

| 变量 | 默认 | 说明 |
|---|---|---|
| `RELAY_HOST` / `RELAY_PORT` | `0.0.0.0` / `8080` | 容器内监听地址 |
| `RELAY_DB_PATH` | `./data/relay.db` | SQLite 路径，父目录自动创建 |
| `RELAY_BOOTSTRAP_FILE` | 空 | 首次启动的用户/设备/权限 JSON；数据库非空时不生效 |
| `RELAY_REQUEST_TIMEOUT_S` | 15 | 服务器等待设备响应的超时秒数；App HTTP 超时默认 30 秒，留出时间接收 `device_timeout` |
| `RELAY_HEARTBEAT_INTERVAL_S` | 20 | 中继下发给加载项的心跳周期 |
| `RELAY_HEARTBEAT_TIMEOUT_S` | 60 | 超过该时间无设备活动视为离线，必须大于心跳周期 |
| `RELAY_IDEMPOTENCY_TTL_S` | 60 | 幂等结果保留时间 |
| `RELAY_MAX_ENTITIES_PER_DEVICE` | 64 | 单设备白名单上限 |
| `RELAY_LOG_LEVEL` | `INFO` | 日志级别 |

## 5. 目录结构

```text
ha-relay-demo/
├── README.md
├── repository.yaml                  HA 加载项仓库清单
├── docs/solution.md                 方案、目标、实施路线
├── docs/images/dashboard.png        实际运行的网页监控台截图
├── .github/workflows/
│   ├── build-addon.yml                多架构加载项镜像构建和发布
│   ├── build-app.yml                  Flutter 测试、APK 构建与 Release 发布
│   └── build-server.yml               服务器测试、GHCR 镜像构建/冒烟测试/发布
├── docker-compose.yml               中继 + 可选 Caddy(profile: tls)
├── .env.example                      生产部署模板（域名、令牌、GHCR tag 等）
├── deploy/
│   ├── Caddyfile                      自动 HTTPS 与反向代理
│   └── bootstrap.example.json         真实用户/设备/权限种子模板
├── scripts/
│   ├── setup-server.sh                服务器首次交互配置并启动
│   ├── update-server.sh               拉最新镜像、健康检查、失败回滚
│   └── reset-server.sh                清空首次配置与数据卷后重新初始化
├── server/
│   ├── relay/                       中继服务（含 dashboard.html）
│   ├── Dockerfile                    服务器镜像（GitHub Actions 构建）
│   ├── demo/bootstrap.json          演示用户、设备、权限、实体白名单
│   ├── demo/sim_ha.py               本地模拟 HAOS bridge
│   └── tests/                       服务器/加载项/监控台测试
├── ha_relay_bridge/                 根级 HAOS 加载项
│   ├── config.yaml                  HAOS 加载项清单与版本
│   ├── Dockerfile  requirements.txt
│   └── README.md / CHANGELOG.md
├── app/
│   ├── lib/                         main / relay_app / devices_page / relay_api / models
│   ├── android/                     INTERNET 权限、明文限制、应用名
│   └── test/
└── dist/                            本地构建产物（APK 在 GitHub Release 发布）
```

## 6. 安全边界与当前限制

- 单进程中继：在线表、等待中的响应、幂等缓存都在内存；**不支持多实例水平扩展**。
- 无注册/登录 API；用户和设备由 bootstrap 种子或直接操作 SQLite 维护；Demo token 明文示例，必须替换。网页监控台只读（查看在线状态），不是管理后台，不能新增/删除设备或修改权限。
- App 用户 token 与管理员令牌分离；管理员 API 只返回设备状态和白名单实体，不返回 token。
- 只允许白名单动作和实体；不支持任意 URL、任意服务或完整 HA 页面。
- 未实现：实时状态订阅/推送、离线命令队列、推送通知、审计查询页、`toggle`/调光等带参数动作。
- 加载项自动重连（指数退避 1–30 秒）；未做 Watchdog、告警和长期指标监控。
- **未在真实服务器验收**：完整 Compose + Caddy + 域名/公网 TLS 流程仍需在你的 Ubuntu 服务器上执行；真实 HAOS 更新按钮与真实 Android 真机页面也待现场确认。

## 验证记录

以下为本机实际运行结果（最终复测见提交记录）：

- 服务器：**21 个 Python 测试通过** —— 用户鉴权、未知设备不泄露、白名单、幂等/进行中冲突/TTL、离线/超时、设备重连替换、真实加载项代码 + 假 HA API 的端到端调用、心跳超时、明文 WS 拒绝、网页监控台路由/鉴权/状态统计/转义等。
- 服务器镜像：GitHub Actions run [`52268133984`](https://github.com/thedongcc/ha-relay/actions/runs/52268133984) 全绿 —— Python 3.12 测试、构建并推送 `ghcr.io/thedongcc/ha-relay:1.0.0` / `:latest`、在 Actions runner 上真实启动容器并做 `/healthz` 与管理员总览冒烟测试（`version: 1.0.0`、`total_devices: 2`）。从 GHCR **匿名**拉取两个 tag 均返回 HTTP 200（OCI manifest digest `sha256:ce8b4e58bbb21be50ac74b0dd47e6d43d0ae7d0691936ab343ac7ff0d372cec0`，10 层）。
- 服务器部署脚本：在本地用模拟 `docker` 命令验证了 `setup-server.sh`（含 `--no-start`）生成配置、校验实体、随机令牌、权限和后续更新调用；三个脚本均通过 `bash -n` 语法检查。`update-server.sh` 覆盖了正常更新、`compose up` 直接失败时打印日志并回滚、健康检查超时回滚等路径；`reset-server.sh` 验证了带 `--yes`/`--no-start` 的清理、参数校验与重新配置流程。真实 Docker 拉取与更新由用户服务器现场验收中，首次发现的 `compose up` 提前退出问题已通过上述修复覆盖。
- 无头浏览器实测：中继 + 1 台模拟 HAOS 在线时，`http://127.0.0.1:18081/` 登录后显示 **总数 2、在线 1、离线 1**，设备卡展示心跳/时间/实体；截图已保存至 [docs/images/dashboard.png](docs/images/dashboard.png)。
- Flutter：`flutter analyze` 无问题，**19 个测试通过**（包含一键示例灯组件、普通明文键盘、30 秒默认超时余量，以及自动刷新、暂停/恢复、前后台切换和刷新失败保留状态的测试）。
- 加载项镜像：GitHub Actions run `52261822532` 全部成功（prepare、amd64、aarch64、multi-arch manifest）；从 GHCR **匿名**拉取 `ghcr.io/thedongcc/ha-relay-bridge:0.2.0` manifest 返回 HTTP 200，包含 `linux/amd64` 和 `linux/arm64`。
- Android APK：GitHub Actions run [`52428864275`](https://github.com/thedongcc/ha-relay/actions/runs/52428864275) 全部成功（Flutter 3.38.5、Temurin Java 17），已发布到 [Release app-v1.2.0](https://github.com/thedongcc/ha-relay/releases/tag/app-v1.2.0)；下载后的 APK 与 Release 附件 SHA-256 一致：`c5cb5c63f9e06fccaf4a81ca7e4392e16c5d42229f825cb13a8c4b7f24521404`。`aapt2 dump badging` 确认包名 `com.harelay.ha_relay_app`、版本名 `1.2.0`、版本号 `4`、minSdk 24、targetSdk 36、`INTERNET` 权限；`apksigner verify` 通过（v2/v3），签名证书 SHA-256 为 `46332462b629d5bc119a876f81c6b566a605349ecb99f858444434df22ef99cb`（与 `1.1.1` 相同，可覆盖更新）。上一版 `app-v1.1.1`（run `52274986237`，附件 SHA-256 `755954c59182bd8e1d8c5ca07d4c383e6a5388e8a8f400932ff406e386be1ea4`）已由 v1.2.0 取代；从 `1.1.1` 升级直接 `adb install -r` 即可，仍在使用 `1.1.0` 旧签名的设备需先卸载一次。
- 尚未真实验收：真实 HAOS 添加仓库后安装及点击“更新”、真实 Android 设备页面、完整 Compose/Caddy 公网 TLS。服务器镜像本身由 GitHub Actions 实际构建、启动并做健康/管理 API 冒烟测试。
