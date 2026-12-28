# HA Relay · 多设备 Home Assistant 中继

[![Build add-on](https://github.com/thedongcc/ha-relay/actions/workflows/build-addon.yml/badge.svg)](https://github.com/thedongcc/ha-relay/actions/workflows/build-addon.yml)
[![Build Android demo APK](https://github.com/thedongcc/ha-relay/actions/workflows/build-app.yml/badge.svg)](https://github.com/thedongcc/ha-relay/actions/workflows/build-app.yml)

让多个 HAOS 设备通过加载项主动连接一台中继服务器；Android App 带用户 token 和 `device_id` 发请求，中继只转发白名单内的开关灯/开关动作。HAOS 不需要公网 IP，也不用在路由器上开端口。

- **GitHub 仓库**：<https://github.com/thedongcc/ha-relay>
- **HAOS 加载项仓库地址**：`https://github.com/thedongcc/ha-relay`
- **Android 安装包**：从 [GitHub Releases](https://github.com/thedongcc/ha-relay/releases/latest) 下载 `ha-relay-app-debug.apk`（Debug 签名，仅用于演示）。
- **方案说明**：[docs/solution.md](docs/solution.md)

![HA Relay 服务器网页监控台：2 台设备，1 台在线，1 台离线](docs/images/dashboard.png)

> 当前是可运行、可继续开发的 Demo。真实公网部署前必须替换 demo token 并使用 HTTPS/WSS。方案取舍和后续路线见 [docs/solution.md](docs/solution.md)。

## 1. 已实现的功能

| 部分 | 位置 | 内容 |
|---|---|---|
| 中继服务器 | [server/](server/) | aiohttp + SQLite；用户 token 与设备 token 分离；用户-设备权限；设备在线表；请求/响应关联；超时；短时幂等；白名单；健康检查；Dockerfile |
| 服务器网页监控台 | [dashboard.html](server/relay/dashboard.html) | `/` 设备总览：设备总数、在线/离线数量、在线率、最近心跳、已在线时长、最后在线、允许的实体、搜索和状态筛选、每 5 秒自动刷新 |
| HAOS 加载项 | [ha_relay_bridge/](ha_relay_bridge/) | 仓库根级加载项；读取 HA 配置；WSS 长连接；心跳；并发请求；指数退避重连；调用 Supervisor 注入的本机 HA API |
| Android App | [app/](app/) | Flutter；连接页、设备/实体状态、**“快捷示例 · 一键开关灯”按钮**、实体开关、刷新、加载/离线/错误/重试状态 |
| 加载项自动构建 | [.github/workflows/build-addon.yml](.github/workflows/build-addon.yml) | 推送改动后由 GitHub Actions 构建 amd64/aarch64 镜像，推送到 `ghcr.io/thedongcc/ha-relay-bridge` 并发布多架构 manifest |
| Android 自动构建 | [.github/workflows/build-app.yml](.github/workflows/build-app.yml) | 推送 App 改动后由 GitHub Actions 跑静态检查与测试、构建 debug APK，并发布到 GitHub Release（`app-v1.1.0`） |
| 部署示例 | [docker-compose.yml](docker-compose.yml)、[deploy/Caddyfile](deploy/Caddyfile)、[.env.example](.env.example) | 中继 + 可选 Caddy 自动 HTTPS；本地只监听 `127.0.0.1`；SQLite 放命名卷 |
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
   - `device_id`：这台 HAOS 在中继数据库中的 ID，例如 `ha_demo_001`
   - `device_token`：该设备独立的 token（不是 App 的用户 token）
   - `allowed_entities`：例如 `light.demo_kitchen`、`switch.demo_plug`；真实环境填你自己的实体 ID
5. 保存并 **启动**。成功时日志出现 `connected to relay device_id=...`。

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

### 3.4 安装 Android App 并一键开关灯

- 从 [Releases](https://github.com/thedongcc/ha-relay/releases/latest) 下载 `ha-relay-app-debug.apk`。当前 App 版本 `1.1.0+2`，Android 7.0+，Debug 签名、约 137 MB。
- 安装后在连接页填写：
  - Android 模拟器：`http://10.0.2.2:8080`
  - USB 真机可先执行 `adb reverse tcp:8080 tcp:8080`，再填 `http://127.0.0.1:8080`
  - 局域网真机：填服务器的局域网 IP，例如 `http://192.168.1.10:8080`，并保证电脑防火墙放行 8080
  - 用户 token：`demo-user-token-2026`
- 连接成功后，首页顶部有 **“快捷示例 · 一键开关灯”** 卡片。点击按钮，App 会向当前设备的示例实体发送 `light.turn_on` 或 `light.turn_off`，并刷新实体状态。默认示例实体是演示数据里的 `light.demo_kitchen`；如果当前账号看不到它，App 会提示使用下方对应的灯卡片。
- 下方设备列表中的实体卡片也支持开关灯/开关和刷新状态。App 不会把用户 token 持久化到磁盘，重启后需要重新输入。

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

# Flutter：静态检查 + 14 个测试
cd app && flutter analyze && flutter test
```

## 4. 用 Docker Compose 部署中继

### 4.1 本地/演示（只绑定 `127.0.0.1`）

```bash
cp .env.example .env
# 编辑 .env，设置 RELAY_DOMAIN 和足够长的 RELAY_ADMIN_TOKEN
docker compose up -d --build
curl http://127.0.0.1:8080/healthz
```

- Compose 把 `server/demo/bootstrap.json` 只读挂载到 `/bootstrap.json`；`RELAY_BOOTSTRAP_FILE` 只对全新数据库生效。
- SQLite 位于命名卷 `relay_data` 的 `/data/relay.db`。
- 网页监控台：<http://127.0.0.1:8080/>，输入 `.env` 里的 `RELAY_ADMIN_TOKEN`。
- `.env` 中的 `RELAY_ADMIN_TOKEN` **留空则网页监控 API 禁用**（返回 `503 dashboard_disabled`），不要留空给公网用。
- 清空演示数据：`docker compose down -v`（会删除演示数据库卷；有真实数据时不要执行）。

### 4.2 对公网开放（HTTPS + WSS）

前提：域名 A/AAAA 指向服务器；安全组放行 `80/tcp`、`443/tcp`、`443/udp`；Docker Compose 可用。

1. 编辑 `.env`，设置 `RELAY_DOMAIN=你的域名`、强随机 `RELAY_ADMIN_TOKEN`。
2. 启动带 Caddy 的 profile：

```bash
docker compose --profile tls up -d --build
```

3. 确认 `https://你的域名/healthz` 返回 200，网页监控台为 `https://你的域名/`，加载项使用 `wss://你的域名/ws/bridge`，Android 使用 `https://你的域名`。
4. 生产前：替换全部 demo 用户/设备 token（不要用 demo 值）、更换实体白名单、备份数据库、限制服务器访问并查看日志。

**验证范围**：当前开发机没有 Docker，Compose/Caddy/Dockerfile 未在本地实际启动；已实际验证的是 Python 中继进程、模拟加载项、双设备本机端到端流程与服务器网页监控台（用无头浏览器截图）。

### 4.3 服务器环境变量

| 变量 | 默认 | 说明 |
|---|---|---|
| `RELAY_HOST` / `RELAY_PORT` | `0.0.0.0` / `8080` | 监听地址 |
| `RELAY_DB_PATH` | `./data/relay.db` | SQLite 路径，父目录自动创建 |
| `RELAY_BOOTSTRAP_FILE` | 空 | 首次启动的用户/设备/权限 JSON；数据库非空时不生效 |
| `RELAY_ADMIN_TOKEN` | 空 | 网页监控台管理员令牌；空 = 监控 API 禁用；至少建议 24 字符随机值 |
| `RELAY_REQUEST_TIMEOUT_S` | 15 | App 等待设备响应的超时秒数 |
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
│   └── build-app.yml                  Flutter 测试、APK 构建与 Release 发布
├── docker-compose.yml               中继 + 可选 Caddy(profile: tls)
├── deploy/Caddyfile
├── server/
│   ├── relay/                       中继服务（含 dashboard.html）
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
- **未在真实环境验收**：真实 HAOS 通过 GitHub 仓库安装/更新、真实 Android 真机页面、Docker Compose/Caddy 实跑、公网 TLS。

## 验证记录

以下为本机实际运行结果（最终复测见提交记录）：

- 服务器：**21 个 Python 测试通过** —— 用户鉴权、未知设备不泄露、白名单、幂等/进行中冲突/TTL、离线/超时、设备重连替换、真实加载项代码 + 假 HA API 的端到端调用、心跳超时、明文 WS 拒绝、网页监控台路由/鉴权/状态统计/转义等。
- 无头浏览器实测：中继 + 1 台模拟 HAOS 在线时，`http://127.0.0.1:18081/` 登录后显示 **总数 2、在线 1、离线 1**，设备卡展示心跳/时间/实体；截图已保存至 [docs/images/dashboard.png](docs/images/dashboard.png)。
- Flutter：`flutter analyze` 无问题，**14 个测试通过**（包含新的一键示例灯组件行为测试）。
- 加载项镜像：GitHub Actions run `52261822532` 全部成功（prepare、amd64、aarch64、multi-arch manifest）；从 GHCR **匿名**拉取 `ghcr.io/thedongcc/ha-relay-bridge:0.2.0` manifest 返回 HTTP 200，包含 `linux/amd64` 和 `linux/arm64`。
- Android APK：GitHub Actions run `52262554455` 全部成功（Flutter 3.38.5、Temurin Java 17），已发布到 [Release app-v1.1.0](https://github.com/thedongcc/ha-relay/releases/tag/app-v1.1.0)；下载后的 APK 与 Release 附件 SHA-256 一致：`4d18e2b876877ad17773554d2a84dd038468b869894053a116cf16226f76dfb9`。`aapt2 dump badging` 确认包名 `com.harelay.ha_relay_app`、版本名 `1.1.0`、版本号 `2`、targetSdk 36、`INTERNET` 权限；`apksigner verify` 通过（Android Debug 证书）。
- 尚未真实验收：真实 HAOS 添加仓库后安装及点击“更新”、真实 Android 设备页面、Docker/Caddy 实跑和公网 TLS。
