# HA Relay Demo

一个可运行的**多设备 Home Assistant 控制 Demo**：

```text
 Android App (Flutter)                自有云服务器                        HAOS 设备
 ─────────────────────                ────────────────────               ──────────────────────────
 GET  /api/v1/devices        ───────▶  aiohttp 中继服务    ◀── WSS 长连接 ──   HA Relay Bridge 加载项
 POST /api/v1/devices/{id}/commands       │  用户 / 设备 / 权限 SQLite              │  调用本机 Home Assistant API
                                          │  按 device_id 找在线连接                 ▼
                                          └── request_id 关联请求/响应 ──▶      light / switch / sensor
```

每台 HAOS 的加载项主动连接云服务器，所以 HAOS 不需要公网 IP，也不需要在路由器上开端口。Android 端只通过带登录 token 的 REST 接口访问中继；中继按用户权限找到对应的设备连接，只转发明确允许的动作和实体，**不代理任意 URL，也不暴露完整的 Home Assistant**。

> 这是一个可演示、可继续开发的最小实现，不是已经完成安全加固的生产系统。  
> 方案、目标、取舍和后续实施路线见 [docs/solution.md](docs/solution.md)。

## 1. 已实现的范围

| 部分 | 位置 | 内容 |
|---|---|---|
| 服务器端 | [server/](server/) | Python aiohttp；App 登录 token、设备 token、用户-设备权限；设备连接表；请求/响应关联；超时；短时幂等缓存；SQLite；健康检查；Dockerfile |
| HAOS 加载项 | [ha_addon/ha_relay_bridge/](ha_addon/ha_relay_bridge/) | 读取加载项配置；WSS 客户端；自动重连；心跳；对多个请求并发处理；调用 Supervisor 注入的本机 HA API |
| Android App | [app/](app/) | Flutter；连接页、设备列表、实体状态、开灯/关灯/刷新；可配置服务器地址和用户 token；加载/离线/错误/重试状态 |
| 部署 | [docker-compose.yml](docker-compose.yml)、[deploy/Caddyfile](deploy/Caddyfile)、[.env.example](.env.example) | 中继容器 + 可选 Caddy 自动 HTTPS 配置；本地只监听 127.0.0.1；SQLite 放命名卷 |
| 本地模拟与测试 | [server/demo/](server/demo/)、[server/tests/](server/tests/)、[app/test/](app/test/) | 模拟 HAOS 设备 `sim_ha.py`；模拟 HA 核心的加载项端到端测试；Flutter 单元/组件测试 |

### 动作白名单

仅支持以下 5 个服务动作，且动作与实体域必须匹配：

- `light.turn_on`、`light.turn_off`
- `switch.turn_on`、`switch.turn_off`
- `state.get`（不执行服务调用，只读状态）

每个设备在云端和加载项两端都有一份 `allowed_entities` 白名单；App 看到的实体和能操作的动作都受其限制。

### 接口

除 `/healthz` 和 `/ws/bridge` 外，App 接口需要 `Authorization: Bearer <用户 token>`。

| 方法与路径 | 用途 |
|---|---|
| `GET /healthz` | 存活检查，无需鉴权 |
| `GET /api/v1/devices` | 当前用户有权访问的设备及其在线状态、允许的实体 |
| `POST /api/v1/devices/{device_id}/commands` | 下发命令。JSON：`{"request_id": "...", "action": "light.turn_on", "entity_id": "light.demo_kitchen"}` |
| `GET /ws/bridge` | HAOS 加载项使用的设备 WSS 通道（升级后先发 `hello`） |

命令接口使用 App 提供的 `request_id` 实现短时幂等（默认 60 秒）：同一用户、同一设备、同一 `request_id` 重试会复用结果。请求等待超时会返回超时错误；离线返回 `503 device_offline`，等待超时返回 `504 device_timeout`，越权返回 `403 forbidden`。App 只对安全的读刷新或同类控制提供手动重试，`request_id` 保持不变。

## 2. 本地跑通（不需要真实 HAOS）

### 准备

- Python 3.11+（本机用 3.14 测试）；安装 server 依赖：`python -m pip install -r server/requirements.txt`
- Flutter 3.38+ / Dart 3.10+，以及 Android SDK；构建 APK 推荐 Java 17 或 21
- 可选的 Docker 仅在部署时使用

下面默认在仓库根目录执行；Windows 下把 `python` / `cp` 等换成你的可用命令即可。

### 2.1 启动中继服务

```bash
cd server
python -m pip install -r requirements.txt
python -m relay
```

默认监听 `0.0.0.0:8080`，SQLite 写到 `./data/relay.db`。要在全新数据库里装入演示用户/设备，启动前设置：

```bash
# Linux / macOS
RELAY_BOOTSTRAP_FILE=demo/bootstrap.json RELAY_DB_PATH=./data/relay.db python -m relay

# Windows PowerShell
$env:RELAY_BOOTSTRAP_FILE = "$PWD\demo\bootstrap.json"
$env:RELAY_DB_PATH = "$PWD\data\relay.db"
python -m relay
```

演示账号（**只用于本地演示**）：

| 用户 | 用户 token | 可访问设备 |
|---|---|---|
| `demo_user` | `demo-user-token-2026` | `ha_demo_001`、`ha_demo_002` |
| `other_user` | `other-user-token-2026` | 无（用来验证 403） |

查看健康状态：`curl http://127.0.0.1:8080/healthz`

### 2.2 启动模拟 HAOS 设备

另开两个终端，在 `server/` 目录下运行：

```bash
# 设备 A：等同默认参数
python demo/sim_ha.py

# 设备 B
python demo/sim_ha.py --device-id ha_demo_002 --device-token demo-device-token-002 \
  --entities light.demo_study switch.demo_study_fan
```

`sim_ha.py` 只用于本地演示：它用和真实加载项相同的小型 WebSocket 协议连接中继，并在内存中模拟灯和电源的开/关状态与一个传感器。它**不调用 Home Assistant**。

### 2.3 运行 Flutter Demo

**直接安装已构建的调试包**（推荐先用来体验 App）：

- [dist/ha-relay-demo-debug.apk](dist/ha-relay-demo-debug.apk)，约 137 MB，Android 7.0+；包含 `arm64-v8a`、`armeabi-v7a`、`x86_64`。
- 这是 Android Debug 签名的通用调试包，**只用于演示**，不要把它当作正式发布包；正式发布需换发布签名并使用 HTTPS。
- APK 的 SHA-256：`376A9FF92F877FBA942EEA3ED0EC2EE95C08F55EF6B6D5C1F832E7AB1D731D0E`。
- 安装后可先按下面步骤启动服务器与模拟设备，再在 App 连接页填入服务器地址和用户 token。

从源码运行：

```bash
cd app
flutter pub get
flutter run
```

- Android 模拟器中，默认服务器地址 `http://10.0.2.2:8080` 指向运行中继的宿主机；默认 token 为空，在连接页填入 `demo-user-token-2026`。
- 真机通过 USB 调试时，可执行 `adb reverse tcp:8080 tcp:8080`，然后在 App 中把地址改为 `http://127.0.0.1:8080`。
- 也可以在构建时传入初始值（**不要把真实 token 写进发布 APK**）：

```bash
flutter build apk --debug \
  --dart-define=RELAY_BASE_URL=http://10.0.2.2:8080 \
  --dart-define=RELAY_USER_TOKEN=demo-user-token-2026
```

Android 调试构建允许明文 HTTP 以便本地联调；发布构建应使用 HTTPS/WSS。App 不会把 token 持久化到磁盘，重启 App 后需要重新输入。

### 2.4 本机验证

```bash
# 服务器：17 个测试（含真实加载项代码对一个本地模拟 HA API 的端到端测试）
cd server && python -m unittest discover -s tests -v

# Flutter：静态检查 + 13 个测试
cd app && flutter analyze && flutter test
```

本次交付时的结果见文末[验证记录](#验证记录)。

## 3. 在真实 HAOS 上安装加载项

加载项目录是 [ha_addon/ha_relay_bridge/](ha_addon/ha_relay_bridge/)。它包含 `config.yaml`、`Dockerfile` 和 Python 源码。

1. 将整个 `ha_addon/ha_relay_bridge` 文件夹复制到 HAOS 的 `/addons/ha_relay_bridge`（可用 Samba 或 SSH 加载项；本地加载项目录需要在 HA 中启用相应访问方式）。
2. 在 Home Assistant 中打开 **设置 → 加载项 → 加载项商店**，右上角菜单检查更新/重新加载，找到 **HA Relay Bridge (Demo)** 并安装（首次会由 Supervisor 构建镜像）。
3. 在加载项“配置”页填写：
   - `relay_url`：`wss://你的中继域名/ws/bridge`（真实部署必须 `wss://`；仅 `localhost` 允许 `ws://` 用于本地测试）
   - `device_id`：该设备在中继数据库里的 `id`，例如 `ha_demo_001`
   - `device_token`：该设备独立的 token（不是用户 token）
   - `allowed_entities`：该设备允许 App 访问的实体，例如 `light.demo_kitchen`、`switch.demo_plug`。真实 HA 中要填你自己的实体 ID。
4. 启动加载项并查看日志，成功时会打印 `connected to relay device_id=...`。

加载项需要 `homeassistant_api: true`，由 Supervisor 注入 `SUPERVISOR_TOKEN`；它只调用 `http://supervisor/core/api` 的状态查询和服务调用接口。加载项不保存 App 用户 token，中继也不保存 Home Assistant 的长期访问令牌。

可调的环境变量（本地直跑加载项时）：`RELAY_URL`、`DEVICE_ID`、`DEVICE_TOKEN`、`ALLOWED_ENTITIES`（逗号分隔）、`SUPERVISOR_TOKEN`、`HA_URL`、`RELAY_OPTIONS_FILE`。在 HAOS 中正常安装时使用加载项“配置”页生成 `/data/options.json`，不需要手动设置这些变量。

> 单个加载项实例只代表一台 HAOS。每台 HAOS 使用不同的 `device_id` 和设备 token，分别连接同一个中继。  
> 演示配置里的 `device_id` 和 `device_token` 与本地 `bootstrap.json` 对应；接入真实 Home Assistant 时，实体 ID 和白名单必须换成你自己的。

## 4. 用 Docker Compose 部署中继

### 4.1 本地/演示（仅绑定 127.0.0.1）

```bash
cp .env.example .env
docker compose up -d --build
curl http://127.0.0.1:8080/healthz
```

- Compose 会把 `server/demo/bootstrap.json` 只读挂载进容器，作为 `/bootstrap.json`；设置 `RELAY_BOOTSTRAP_FILE` 仅对**全新数据库**装填演示数据。数据库已有数据时不会被覆盖。
- SQLite 文件位于命名卷 `relay_data` 的 `/data/relay.db`。
- 要在本地清空演示数据重新开始：`docker compose down -v`（会删除演示数据库卷；不要在保存了真实数据时执行）。
- 要禁用演示账号，在 `.env` 中设置 `RELAY_BOOTSTRAP_FILE=` 并使用全新数据卷；或者挂载你自己的 bootstrap 文件。当前版本没有管理后台/注册 API。

### 4.2 对公网开放（HTTPS + WSS）

前提：一个域名（A/AAAA 记录指向服务器），安全组/防火墙放行 `80/tcp`、`443/tcp`、`443/udp`；服务器上 Docker Compose 可用。

1. 编辑 `.env`，将 `RELAY_DOMAIN` 改成你的真实域名。
2. 启动带 Caddy 的 profile：

```bash
docker compose --profile tls up -d --build
```

Caddy 从 `deploy/Caddyfile` 读取域名，自动申请/续期证书，将 HTTPS 和 WebSocket 反向代理到容器网络的 `relay:8080`。中继的 8080 仍只发布在宿主机 `127.0.0.1`，公网只通过 443 访问。

3. 确认 `https://你的域名/healthz` 返回 200。之后 Android 发布包使用 `https://你的域名`，加载项使用 `wss://你的域名/ws/bridge`。
4. 真实使用前必须：更换用户/设备 token（不要使用 demo 值）、使用自己的实体白名单、把 bootstrap 数据换成真实数据，并配置数据库备份和日志留存。

**已验证范围说明**：当前环境没有 Docker，Compose、Caddy 和 Dockerfile 未在本机实际启动验证；已实际验证的是 Python 中继进程、模拟加载项与双设备本机端到端流程。首次上云时请按上面步骤检查 `docker compose config`、容器日志和证书签发。

### 4.3 服务器配置项

全部通过环境变量读取，默认值在 [server/relay/config.py](server/relay/config.py)：

| 变量 | 默认 | 说明 |
|---|---|---|
| `RELAY_HOST` / `RELAY_PORT` | `0.0.0.0` / `8080` | 监听地址 |
| `RELAY_DB_PATH` | `./data/relay.db` | SQLite 路径，父目录自动创建 |
| `RELAY_BOOTSTRAP_FILE` | 空 | 首次启动时的用户/设备/权限 JSON；数据库非空时不生效 |
| `RELAY_REQUEST_TIMEOUT_S` | 15 | App 请求等待设备响应的超时秒数 |
| `RELAY_HEARTBEAT_INTERVAL_S` | 20 | 下发给加载项的心跳周期 |
| `RELAY_HEARTBEAT_TIMEOUT_S` | 60 | 超过该时间无设备活动则视为离线，必须大于心跳周期 |
| `RELAY_IDEMPOTENCY_TTL_S` | 60 | 幂等结果保留时间 |
| `RELAY_MAX_ENTITIES_PER_DEVICE` | 64 | 单设备白名单上限 |
| `RELAY_LOG_LEVEL` | `INFO` | 日志级别 |

## 5. 目录结构

```text
ha-relay-demo/
├── README.md
├── docs/solution.md                 方案总结、目标、实施路线
├── docker-compose.yml               中继 + 可选 Caddy(profile: tls)
├── .env.example
├── deploy/Caddyfile
├── server/
│   ├── Dockerfile  requirements.txt
│   ├── relay/                       中继服务（protocol/config/store/hub/gateway/app）
│   ├── demo/bootstrap.json          演示用户、设备、权限和实体白名单
│   ├── demo/sim_ha.py               本地模拟 HAOS bridge
│   └── tests/                       17 个服务器/加载项测试
├── dist/
│   └── ha-relay-demo-debug.apk      已构建、已校验的 Android 调试包
├── ha_addon/ha_relay_bridge/
│   ├── config.yaml                  HAOS 加载项清单
│   ├── Dockerfile  requirements.txt
│   └── ha_relay_bridge/             加载项源码
└── app/
    ├── pubspec.yaml
    ├── lib/                         main / relay_app / devices_page / relay_api / models
    ├── android/                     INTERNET 权限、明文限制、应用名
    └── test/                        Flutter 测试
```

## 6. 安全边界与当前限制

- 这是单进程中继：设备在线表、等待中的响应、幂等缓存都在内存中；**不支持多实例水平扩展**。多实例需要按 `device_id` 路由或共享消息总线。
- 没有注册/登录/管理后台；用户和设备由 bootstrap 种子或直接操作 SQLite 维护。演示 token 是明文示例，必须替换。
- 设备上线时用自己的 token 鉴权；之后命令只按已登记的 `allowed_entities` 白名单下发。App 用户与设备的权限在中继的数据库里校验，不信任客户端提交的 `device_id` 本身。
- 只允许白名单动作和实体，不支持任意 URL、任意服务或完整 HA 管理页面。同域服务调用前后会回读状态。
- 未实现状态订阅/推送、离线消息队列、推送通知、审计查询页面。`toggle`、调光等容易受重试影响或需要参数的动作暂不支持。
- 加载项自动重连（指数退避 1–30 秒）；简单 Demo 未做 Watchdog/告警和长期指标监控。
- 生产化前请按 [docs/solution.md](docs/solution.md) 的路线补齐强随机密钥、登录体系、限流、审计、备份、监控及真实 HAOS/真机/公网 TLS 验收。

## 验证记录

以下是编写本 Demo 时在开发机上实际运行的结果：

- `cd server && python -m unittest discover -s tests -v`：**17 个测试全部通过**，包含：用户鉴权、未知设备不泄露、白名单收窄、幂等重试/进行中冲突/TTL、离线/超时、设备重连替换、真实加载项代码的 WebSocket 桥接以及调用假 HA API、心跳超时、明文 WS 拒绝等。
- 两个本机中继模拟器同时在线、通过中继下发命令的 PowerShell 冒烟：**`SMOKE_OK`**（读状态、两台设备分别开关、越权 403、未知实体 422、不支持的 `light.toggle` 422）。
- `cd app && flutter analyze`：**No issues found**；`flutter test`：**13 个测试全部通过**。
- `cd app && flutter build apk --debug --no-pub`：**构建成功**，产物已复制为 [dist/ha-relay-demo-debug.apk](dist/ha-relay-demo-debug.apk)；`aapt2 dump badging` 确认包名 `com.harelay.ha_relay_app`、版本 `1.0.0`、minSdk 24、targetSdk 36、`INTERNET` 权限和可启动的 `MainActivity`；`apksigner verify` 通过（APK Signature Scheme v2，Android Debug 证书）。
- 构建后已重跑检查：服务器 **17 个测试通过**；Flutter **analyze 无问题、13 个测试通过**。
- 本机 Flutter SDK 位于只读 `S:`，构建 APK 时临时使用了可写的 SDK 副本、独立签名目录与 Kotlin 进程内编译来绕过环境权限限制；临时工具已清理，交付源码已恢复标准配置。普通开发机不需要这些 workaround，若在当前机器复建，请先确保 Flutter SDK 目录可写。
- 未在本机验证：Docker 镜像构建/Compose 启动、真实的 Home Assistant OS 加载项安装、真实 Android 真机或模拟器中的页面操作、公网 TLS。
