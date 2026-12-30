# HA Relay · 多设备 Home Assistant 中继

[![Build add-on](https://github.com/thedongcc/ha-relay/actions/workflows/build-addon.yml/badge.svg)](https://github.com/thedongcc/ha-relay/actions/workflows/build-addon.yml)
[![Build Android demo APK](https://github.com/thedongcc/ha-relay/actions/workflows/build-app.yml/badge.svg)](https://github.com/thedongcc/ha-relay/actions/workflows/build-app.yml)
[![Build relay server](https://github.com/thedongcc/ha-relay/actions/workflows/build-server.yml/badge.svg)](https://github.com/thedongcc/ha-relay/actions/workflows/build-server.yml)

每台 HAOS 安装一个加载项，主动连接你自己的中继服务器；Android App 在设置中填服务器地址和账号密码后，可以在控制面板按需管理在线设备的**全部实体**，并开关灯、调节亮度、修改数值/选项、触发按钮和场景。HAOS 不需要公网 IP，也不用在路由器上开端口。

- **GitHub 仓库**：<https://github.com/thedongcc/ha-relay>
- **HAOS 加载项仓库地址**：`https://github.com/thedongcc/ha-relay`
- **Android 安装包**：从 [GitHub Releases](https://github.com/thedongcc/ha-relay/releases/latest) 下载 `ha-relay-app-debug.apk`
- **当前版本**：服务器 `2.2.0`、加载项 `0.5.0`、Android App `1.8.1+11`
- **项目进度与需求历史**：[docs/project-summary.md](docs/project-summary.md)；初版方案见 [docs/solution.md](docs/solution.md)（部分设计已被简化版取代）

![HA Relay 服务器网页监控台](docs/images/dashboard.png)

## 1. 简化版做了什么

| 之前的麻烦 | 现在的做法 |
|---|---|
| 必须手动拼 `http(s)://`、强制 HTTPS/WSS | App 服务器地址直接填 `IP:端口` 或域名，默认 `http://`；服务器 Compose 直接映射端口，没有 SSL 证书也能连 |
| 每台设备/每个用户/管理员各一套随机 token | App 和网页监控台共用一组**用户名 + 密码**（默认 `admin` / `admin123`，可在 `.env` 修改），登录后换取临时会话 |
| 加载项要填 `device_id`、`device_token`、`allowed_entities` | 加载项**只需填服务器地址**（可选填设备名称）；设备 ID 自动生成并保存在 `/data/device_id` |
| 手写实体白名单，只支持灯和开关 | 加载项无需填写实体列表，默认同步全部实体；App 可按需加入全部实体，支持灯/开关切换、灯光亮度、数值滑块、下拉选项、按钮/场景/脚本，其余实体只读显示 |
| bootstrap 文件、管理员 token、权限表、Caddy、多脚本 | 部署只剩一个 relay 容器：`docker-compose.yml` + `.env`；登录账号在 `.env` 配置，设备连上即自动注册，不需要 bootstrap |
| 输入框弹安全键盘、面板入口太深 | 独立登录页已移除，打开 App 直接进入“面板 / 设备 / 设置”；服务器地址、用户名、密码只在“设置”中填写，均为普通明文输入框；控制面板顶部直接提供“管理实体”，按 HAOS 自动匹配控件，不再需要预先配置实体库 |
| 每次都要重新输入地址和密码、没有记忆 | 登录信息（服务器地址、用户名、密码、会话）保存在本机私有 SQLite 数据库；启动直接显示缓存面板，并在后台自动登录刷新会话；首次使用在设置里保存一次即可 |
| 一直自动同步设备状态 | **手动同步**：点控制面板的“立即同步”按钮才拉取设备在线状态与全部实体，并保存到本地；重启直接显示本地缓存和上次同步时间 |
| 看不出 HAOS 在不在线 | 控制面板显示当前 HAOS 在线/离线状态，顶部可切换多台设备；离线设备的控件自动禁用；“设备”页汇总总数与在线数 |
| 实体名称太长被省略号截断 | 控制面板、设备列表和实体管理弹层中的设备名、实体名称、entity_id 与错误信息均完整换行显示，不再限制行数或使用省略号 |
| 两边 UI 太丑 | **Flutter App** 采用 Material 3 深色 HA 风格、卡片化控件与底部导航；**服务器监控台**用 **Tailwind CSS 4** 本地编译 CSS（不引用 CDN，离线可用），显示统计卡片、设备在线状态与筛选搜索 |
| HAOS 侧边栏/权限/配置 | 加载项启用 **ingress 侧边栏面板**（`ingress: true`、`ingress_port: 8099`、`panel_title: HA Relay`、`panel_admin: true` 仅管理员可见）；面板可查看中继连接状态/设备 ID/错误信息，并直接配置 `relay_url`、`device_name`、**只读模式 `read_only`**、**允许的实体域 `allowed_domains`**（留空=全部）；保存后写入 `/data/options.json`、尝试经 Supervisor API 持久化并**立即重连生效**，无需重启加载项 |

> HTTP 明文只适合局域网/测试。如果要暴露到公网，请自行在服务器前加 Nginx/Caddy 等提供 HTTPS，并在 App 中填 `https://` 地址。

## 2. 在 HAOS 中安装加载项

1. Home Assistant → **设置 → 加载项 → 加载项商店** → 右上角 **⋮ → 仓库**，添加：
   ```text
   https://github.com/thedongcc/ha-relay
   ```
2. 刷新加载项商店，找到 **HA Relay Bridge**（版本 `0.5.0`），点击 **安装**（已安装旧版请在加载项详情页点 **更新**）。
3. 打开 **配置**，只需要填：
   | 选项 | 示例 | 说明 |
   |---|---|---|
   | `relay_url` | `192.168.1.10:8080` | 中继服务器地址；可填 `IP:端口`、域名、`http(s)://...` 或 `ws(s)://...`，会自动补全 `ws://.../ws/bridge` |
   | `device_name` | `Home Assistant` | 可选，显示在 App 和监控台里的设备名称 |
   | `read_only` | `false` | 可选权限：开启后 App 只能查看状态，禁止开关灯/调用任何服务 |
   | `allowed_domains` | 空 | 可选权限：逗号分隔的实体域白名单（如 `light,switch,sensor`）；留空允许全部域，填写后只同步/控制这些域的实体 |
4. 保存并 **启动**。加载项第一次启动时会生成类似 `ha_1a2b3c4d` 的设备 ID 并保存在 `/data/device_id`（之后重启保持不变）。日志出现 `connected to relay device_id=...` 即连接成功，无需重启服务器，设备会自动出现在 App 和监控台里。
5. 启动后 Home Assistant 左侧边栏会出现 **HA Relay** 管理面板（管理员可见）：可查看中继连接状态、设备 ID、最近错误，并在线修改上述配置与权限；保存后立即写入配置并重连中继（若 Supervisor API 不可用会提示仅写入本地 `/data/options.json`）。如果没看到侧边栏入口，刷新浏览器或在“设置 → 加载项”打开 HA Relay Bridge 页面手动进入。
6. 在 App 控制面板点 **立即同步** 时，加载项会读取本机 Home Assistant 的全部实体并返回给 App。

不需要 `device_token`，不需要 `allowed_entities`，不需要在服务器上预先登记设备。多台 HAOS 分别安装同一个加载项，各自填同一个服务器地址即可，每台会自动生成不同的设备 ID。

### 加载项更新

维护者流程：修改 `ha_relay_bridge/` → 提高 [config.yaml](ha_relay_bridge/config.yaml) 的 `version` → 更新 `CHANGELOG.md` → 推送 `main`。GitHub Actions 自动构建 `amd64`/`aarch64` 镜像并推送到 `ghcr.io/thedongcc/ha-relay-bridge`；在 HAOS 加载项商店刷新/检查更新，详情页出现 **更新** 后点击即可，原配置会保留。

加载项通过 Supervisor 注入的 `SUPERVISOR_TOKEN` 访问本机 `http://supervisor/core/api`，不需要在 App 或中继里放 Home Assistant 长期令牌。加载项内部读取 HA Core 的 `/api/states`（实体列表与状态）和 `/api/services/<域>/<服务>`（执行动作）。

## 3. 本地快速体验（不需要真实 HAOS）

准备：Python 3.11+；修改 App 需要 Flutter 3.38+/Dart 3.10+；部署需要 Docker。

### 3.1 启动中继服务器

```bash
cd server
python -m pip install -r requirements.txt
python -m relay
```

默认监听 `0.0.0.0:8080`，SQLite 写入 `./data/relay.db`，登录账号默认 `admin` / `admin123`（可用 `RELAY_USERNAME`、`RELAY_PASSWORD` 环境变量覆盖）。

### 3.2 打开网页监控台

浏览器打开 <http://127.0.0.1:8080/>，用 `admin` / `admin123` 登录。页面已用 **Tailwind CSS 4** 重设计（样式由 `server/dashboard_src/input.css` 编译到 `server/relay/static/dashboard.css` 并随仓库提交，不依赖外网 CDN），显示设备总数、在线/离线数量、在线率、最近同步时间，以及每台设备的名称、ID、在线状态、最近心跳、已在线时长；支持搜索、按在线状态筛选、手动刷新和每 5 秒自动刷新。监控台和 App 共用同一个登录账号。

修改监控台样式后重新生成 CSS：`cd server/dashboard_src && npm install && npm run build`。

### 3.3 启动模拟 HAOS 设备

另开一个终端，在 `server/` 目录执行：

```bash
python demo/sim_ha.py
# 可选第二台
python demo/sim_ha.py --device-id ha_demo_002 --name "书房" \
  --entities light.demo_study switch.demo_study_fan sensor.demo_study_temperature
```

`sim_ha.py` 用与真实加载项相同的 WebSocket 协议连接中继，在内存中模拟灯、开关和传感器；它支持 `states.list`、`state.get` 以及 `turn_on`/`turn_off` 动作。

### 3.4 安装 Android App 并使用

- 从 [Releases](https://github.com/thedongcc/ha-relay/releases/latest) 下载 `ha-relay-app-debug.apk`（固定地址：`https://github.com/thedongcc/ha-relay/releases/latest/download/ha-relay-app-debug.apk`）。
- **没有独立登录页**：打开 App 直接进入“面板 / 设备 / 设置”底部导航。首次使用（或更换服务器）到 **设置** 里填写服务器地址、用户名和密码，然后点 **保存并连接**。
  - **服务器地址**：直接填 `192.168.1.10:8080`（App 自动补成 `http://192.168.1.10:8080`）；也可以填完整 `http://` 或 `https://` 地址；如果误粘贴了 `/ws/bridge` 后缀也会自动去掉。
  - Android 模拟器访问电脑：`10.0.2.2:8080`。
  - USB 真机：可先执行 `adb reverse tcp:8080 tcp:8080`，再填 `127.0.0.1:8080`。
  - **用户名**：`admin`（默认已填好）。
  - **密码**：`admin123`（服务器 `.env` 中修改过就填新密码）。
- **自动登录**：保存成功后，服务器地址、用户名、密码和会话保存在本机私有 SQLite 数据库；以后启动直接在后台自动登录并刷新缓存，不再要求先经过登录页。凭据失效时保留已保存的地址和用户名，提示重新输入密码；只有主动退出才清除账号会话。
- **实体管理**：进入“面板”后，点设备切换条选择当前 HAOS（顶部同时显示在线/离线），点 **管理实体** 打开搜索面板，按实体名或 `entity_id` 搜索并点“加入”/“移除”。所选实体按 HAOS 各自保存，不需要在服务器、加载项或 App 里写支持列表。
- **同步与缓存**：进入页面不会自动轮询。点 **立即同步** 才会请求设备在线状态与全部实体（`states.list`），保存到本地 SQLite；重启先显示缓存和上次同步时间，离线设备的控件不可用。
- **自动匹配控件**：
  - 灯、开关、风扇、`input_boolean` 等提供开关按钮；
  - 灯额外提供亮度控制：拖到 0 发送 `light.turn_off`，拖到 1–255 或点 −/+ 发送带 `brightness` 参数的 `light.turn_on`；
  - `number` / `input_number` 使用滑块（按实体 `min`、`max`、`step` 向下取整步进），`select` / `input_select` 使用下拉选项；
  - `button` 发送 `press`，`scene` 发送 `turn_on`，`script` 发送 `turn_on`；传感器、二进制传感器等只读显示状态和单位。
- 输入框均为普通明文文本类型；连接/命令失败保留已有状态与操作选择，重试复用同一个 `request_id`；HTTP 默认超时 30 秒。
- **需要配套的新版本**：扩展实体控件依赖服务器 `2.2.0` 和加载项 `0.5.0`（旧的加载项只理解开关类无参数命令；只更新 App 无法调节亮度或调用带参数的服务）。
- **本地数据库**：使用 `sqflite` 保存登录信息、每台 HAOS 的面板实体选择、最近一次设备和实体状态缓存、上次同步时间。

> **HAOS 加载项自动重连（0.3.2）**：加载项现在在网络断开、中继重启、心跳超时（默认 60 秒收不到中继消息判定为半开连接）或握手被拒绝时都会自动重连并采用指数退避（1–30 秒），不需要手动重启加载项。0.3.2 修复了 0.3.1 中 `config.yaml` 的无效 `watchdog: true`（Home Assistant 要求该键是 URL 字符串，布尔值会导致整个仓库加载失败、加载项搜不到）；如需进程异常退出后自动重启，可在加载项页面打开“看门狗（Watchdog）”开关。

**用命令行更新 App**（Windows PowerShell；需要 `adb`，手机开启 USB 调试）：

```powershell
curl.exe -L -f --retry 3 -o ha-relay-app-debug.apk "https://github.com/thedongcc/ha-relay/releases/latest/download/ha-relay-app-debug.apk"
adb devices
adb install -r ha-relay-app-debug.apk
```

从 1.1.1 起 APK 使用固定的更新签名，后续版本可直接覆盖安装；只有 1.1.0 及更早的临时签名版本需要先 `adb uninstall com.harelay.ha_relay_app`。

从源码运行/构建：

```bash
cd app
flutter pub get
flutter run
# 或
flutter build apk --debug --dart-define=RELAY_BASE_URL=192.168.1.10:8080
```

### 3.5 运行测试

```bash
# 服务器 + 加载项 + 监控台：34 个测试
cd server && python -m unittest discover -s tests -v

# Flutter：静态检查 + 21 个测试
cd app && flutter analyze && flutter test
```

## 4. 在 Ubuntu 24.04 服务器上部署

只需要运行一个 **relay** 容器（拉取 GitHub Actions 构建并推送到 GHCR 的镜像，不在服务器上编译）。SQLite 数据在 Docker 命名卷 `relay_data` 中，更新不丢数据。默认 HTTP 直接监听宿主机端口 `8080`，不需要域名、证书、Caddy、bootstrap 文件。

### 4.1 首次部署

前置：Ubuntu 24.04，已安装 Docker Engine、Compose v2 和 `git`；云安全组/防火墙放行 TCP `8080`（或在 `.env` 中改端口）。

```bash
sudo mkdir -p /opt/ha-relay
sudo chown "$USER":"$USER" /opt/ha-relay
git clone https://github.com/thedongcc/ha-relay.git /opt/ha-relay
cd /opt/ha-relay
bash scripts/setup-server.sh
```

脚本会把 `.env.example` 复制为 `.env`（权限 600）并打印服务器地址和登录账号；确认无误后按回车，脚本调用 `update-server.sh` 拉取镜像、启动容器并等待健康检查。

- 默认账号 `admin` / `admin123`。如需修改，在启动前编辑 `.env` 的 `RELAY_USERNAME`、`RELAY_PASSWORD`、`RELAY_PORT`，或者在启动后修改并重新运行 `bash scripts/update-server.sh`。
- 部署完成后，在 HAOS 加载项的 `relay_url` 填 `服务器IP:8080`（或你的域名/端口），在 App 填同样地址和 `.env` 中的账号密码即可。
- 如果后续想用 HTTPS：自行用 Nginx/Caddy 反向代理到 `127.0.0.1:8080`（并把 `.env` 的 `RELAY_PORT` 保持/绑定到本机或防火墙只放 80/443），App 中填 `https://你的域名`。仓库不再内置 Caddy 自动证书配置。

### 4.2 检查运行状态

```bash
cd /opt/ha-relay
docker compose ps
docker compose logs --tail=100 relay
curl -fsS http://服务器IP:8080/healthz
```

`healthz` 返回 JSON：`ok`、`version`（当前 `2.1.0`）、`protocol`（`2`）。浏览器打开 `http://服务器IP:8080/` 是网页监控台。

### 4.3 一条命令更新

```bash
cd /opt/ha-relay && bash scripts/update-server.sh
```

脚本会 `git pull --ff-only` → 记录当前镜像用于回滚 → `docker compose pull` → `docker compose up -d` → 等待健康检查最多 45 秒；失败时打印 relay 日志并自动切回上一个镜像。更新不会删除 SQLite 数据卷。

### 4.4 配置填错或首次启动失败：重新初始化

```bash
cd /opt/ha-relay
git pull --ff-only
bash scripts/reset-server.sh --yes
```

脚本会停止并删除 relay 容器、删除 `relay_data` 卷（SQLite 设备记录）和 `.env`，然后重新运行 `setup-server.sh`。仓库源码不会被删除。已有真实数据时请先备份数据卷。

**从旧版本升级**：新服务器启动时会自动把旧数据库结构（用户/权限/设备 token 表）替换为只含设备的简单表，旧 token、白名单和用户记录会被丢弃；旧设备会因为没有有效身份而无法再连接，升级后请把 HAOS 加载项更新到当前版本（`0.5.0`；配置只需保留 `relay_url`），设备重新连上即自动注册；App 和网页监控台使用 `.env` 的账号密码登录。升级前如果保留了旧 `.env` 里的 `RELAY_ADMIN_TOKEN` 等变量，它们会被忽略，请补充 `RELAY_USERNAME`、`RELAY_PASSWORD`、`RELAY_PORT`（旧模板升级可用新 `.env.example` 对照，或直接重置）。

### 4.5 环境变量一览

`.env` 中由 Compose 读取的变量：

| 变量 | 默认值 | 说明 |
|---|---|---|
| `RELAY_USERNAME` | `admin` | App 与网页监控台共用的登录用户名 |
| `RELAY_PASSWORD` | `admin123` | 登录密码；公网或多人环境请修改 |
| `RELAY_PORT` | `8080` | 宿主机对外 HTTP 端口，映射到容器内 8080 |
| `RELAY_IMAGE_TAG` | `latest` | GHCR 服务器镜像 tag，可改为版本号固定 |

容器内其他可选项（通常不用改）：

| 变量 | 默认 | 说明 |
|---|---|---|
| `RELAY_DB_PATH` | `/data/relay.db` | SQLite 路径 |
| `RELAY_SESSION_TTL_S` | `2592000` | 登录会话有效期（秒，默认 30 天） |
| `RELAY_REQUEST_TIMEOUT_S` | `15` | 等待设备响应的超时秒数；App HTTP 超时 30 秒，留出接收 `device_timeout` 的时间 |
| `RELAY_HEARTBEAT_INTERVAL_S` | `20` | 中继下发给加载项的心跳周期 |
| `RELAY_HEARTBEAT_TIMEOUT_S` | `60` | 超过该时间无设备活动视为离线，必须大于心跳周期 |
| `RELAY_IDEMPOTENCY_TTL_S` | `60` | 幂等结果保留秒数 |
| `RELAY_MAX_ENTITIES_PER_RESPONSE` | `2000` | 单个设备 `states.list` 返回的实体上限 |
| `RELAY_LOG_LEVEL` | `INFO` | 日志级别 |

## 5. 接口

除 `/healthz`、`/`、`/dashboard`、`/ws/bridge`、`POST /api/v1/login` 外，REST 接口都需要 `Authorization: Bearer <会话令牌>`。

| 方法与路径 | 鉴权 | 用途 |
|---|---|---|
| `GET /healthz` | 无 | 存活检查：版本、协议版本 |
| `GET /` 或 `/dashboard` | 无（页面要求登录） | 设备监控台 HTML |
| `POST /api/v1/login` | 无 | JSON `{"username","password"}` → `{ok, token, user}`；失败 `401 invalid_credentials` |
| `GET /api/v1/devices` | Bearer 会话 | 返回 `{ok, user, devices:[{device_id,name,online,connected_at,last_seen_at}]}` |
| `GET /api/v1/overview` | Bearer 会话 | 监控台总览：设备列表、总数/在线/离线统计、服务器时间 |
| `POST /api/v1/devices/{device_id}/commands` | Bearer 会话 | 下发命令（见下） |
| `GET /ws/bridge` | 加载项 `hello` 握手（协议 v2） | 加载项主动建立的 WebSocket 长连接 |

命令请求体示例：

```json
{"request_id":"a1b2c3d4e5f60718a1b2c3d4e5f60718","action":"light.turn_on","entity_id":"light.kitchen","brightness":180}
{"request_id":"a1b2c3d4e5f60718a1b2c3d4e5f60718","action":"number.set_value","entity_id":"number.demo_level","value":42.5}
{"request_id":"a1b2c3d4e5f60718a1b2c3d4e5f60718","action":"select.select_option","entity_id":"select.demo_mode","option":"eco"}
{"request_id":"a1b2c3d4e5f60718a1b2c3d4e5f60718","action":"states.list"}
```

- `action` 可为 `state.get`、`states.list`（不需要 `entity_id`）或任意 `<域>.<服务>`（例如 `fan.turn_on`、`homeassistant.toggle`）；`entity_id` 必须符合 Home Assistant 实体 ID 格式。
- 带参数的三个动作有字段白名单：`light.turn_on` 可带 `brightness`（1–255 的整数，开灯并设置亮度）；`number.set_value` / `input_number.set_value` 可带 `value`（有限数值）；`select.select_option` / `input_select.select_option` 可带 `option`（非空字符串）。参数不匹配返回 `422 unsupported_parameter` / `invalid_*`。
- 设备离线：`503 device_offline`；等待设备超时：`504 device_timeout`；未知设备：`404 device_not_found`；设备执行失败：`502 device_error`（带 `device_code`）；参数错误：`422`；请求体不是 JSON：`400`。
- `request_id` 8–64 位字母数字下划线连字符，用于短时幂等（默认 60 秒）和执行中冲突检测（`409 request_in_progress`）。

## 6. 目录结构

```text
ha-relay-demo/
├── README.md
├── repository.yaml                  HA 加载项仓库清单
├── docker-compose.yml               单个 relay 容器（HTTP 直连端口）
├── .env.example                     账号密码、端口、镜像 tag 模板
├── scripts/
│   ├── setup-server.sh              首次配置：复制 .env、打印地址与账号、启动
│   ├── update-server.sh             拉取最新镜像、健康检查、失败回滚
│   └── reset-server.sh              清空配置和数据卷后重新初始化
├── server/
│   ├── relay/                       中继服务（app/config/gateway/hub/store/protocol/dashboard.html）
│   ├── relay/static/dashboard.css   Tailwind 编译生成的监控台样式
│   ├── dashboard_src/               Tailwind CSS 4 源文件（input.css、package.json）
│   ├── Dockerfile                   服务器镜像（GitHub Actions 构建并推送 GHCR）
│   ├── demo/sim_ha.py               本地模拟 HAOS bridge
│   └── tests/                       服务器、加载项、监控台测试（34 个）
├── ha_relay_bridge/                 根级 HAOS 加载项（版本 0.5.0，自动重连 + ingress 侧边栏）
│   ├── config.yaml                  HAOS 加载项清单与选项（relay_url、device_name、read_only、allowed_domains、ingress）
│   ├── ingress.py / runtime.py / panel.html   侧边栏 HTTP 服务、运行时热重载与权限控制
│   ├── Dockerfile / requirements.txt
│   └── README.md / CHANGELOG.md
├── app/                             Flutter Android App（版本 1.8.1+11）
│   ├── lib/                         main / relay_app / devices_page / relay_api / models / store / sqlite_store
│   ├── android/                     INTERNET 权限、允许明文 HTTP 的网络安全配置
│   └── test/                        API 与组件测试（21 个）
├── docs/
│   ├── project-summary.md           进度、历史与需求总结
│   └── solution.md                  初版方案与路线（部分内容已被简化版取代）
└── .github/workflows/               加载项镜像、服务器镜像、Android App 构建发布
```

## 7. 安全边界与已知限制

- **HTTP 明文**：默认部署和加载项连接都是明文 HTTP/WS，账号密码、会话令牌和控制指令可被同网络嗅探。仅适合家庭局域网/测试；公网使用请自行加 HTTPS 反向代理并限制端口访问。
- **单一账号**：所有登录者共享一套用户名/密码，没有多用户、注册、找回密码、权限隔离；设备对登录用户全部可见。
- **设备无身份校验**：加载项连接只需要 `device_id` 和名称，没有设备 token；知道地址的人可以冒充设备 ID 连接（会替换现有连接）。仅适合可信测试环境。
- **动作范围**：登录用户可调用任意 `<域>.<服务>` 作用于任意实体（需要加载项能访问 HA Core API），不是白名单模式；App 界面自动提供开关、亮度、数值、下拉选项、按钮/场景/脚本控件，其他动作可通过 API 调用。需要更严格权限时可在加载项开启 `read_only` 或设置 `allowed_domains`。
- **单进程中继**：在线表、等待中的响应和幂等缓存都在内存，不支持多实例水平扩展。
- **未实现**：实时状态推送/订阅（当前只在点“立即同步”时拉取 `states.list`）、离线命令队列、推送通知、空调模式/颜色温度等更多带参数服务、多账号管理。
- **本地明文凭据**：地址、用户名、密码与会话保存在 App 私有 SQLite 中以便自动登录；输入框按需求使用普通明文类型，不隐藏密码。请勿在不可信设备上长期保留管理员密码。
- **实机范围**：Docker/Compose 在真实 Ubuntu 上的完整流程、真实 HAOS 加载项安装/更新/连接、真实 Android 手机上的输入法和控件操作路径都需要在对应设备上确认；本机运行 Python/Flutter 测试与静态检查，CI 构建镜像和 APK。

## 验证记录

- 本机 Python：`cd server && python -m unittest discover -s tests -v` → **34 个测试通过**；覆盖账号登录、会话校验、设备自动注册、`states.list`、服务动作与 `brightness` / `value` / `option` 参数校验、未知/离线/超时、幂等与 TTL、连接替换、心跳超时、hello 拒绝与旧数据库迁移、加载项配置/URL 归一化、加载项心跳与重连、真实加载项代码 + 假 HA API 的端到端参数转发、网页监控台页面与会话鉴权等。
- 本机 Flutter：`flutter analyze` 无问题；`flutter test` → **21 个测试通过**；覆盖裸地址补全、直接进入控制面板、设置中的明文输入框与保存连接、自动登录/缓存恢复、按 HAOS 管理实体、灯光亮度、数值滑块、下拉选项、按钮/场景操作、失败重试复用 `request_id`、在线/离线指示、手动同步与缓存、超长实体名和设备名完整换行显示等。
- 简化版 CI（提交 `bfb64bd`，2026-12-29）：
  - 服务器镜像工作流 **Build HA Relay Server** 成功（run [`52435194109`](https://github.com/thedongcc/ha-relay/actions/runs/52435194109)）：Python 测试、构建并推送 `ghcr.io/thedongcc/ha-relay:2.0.0` 与 `:latest`、容器内登录 + `overview` 冒烟测试。
  - 加载项工作流 **Build HA Relay Bridge** 成功（run [`52435194197`](https://github.com/thedongcc/ha-relay/actions/runs/52435194197)）：构建并发布 `0.3.0` 多架构镜像。
  - Android 工作流 **Build Android demo APK** 成功（run [`52435194111`](https://github.com/thedongcc/ha-relay/actions/runs/52435194111)）：`flutter analyze`、22 个测试、签名并发布 [Release app-v1.3.0](https://github.com/thedongcc/ha-relay/releases/tag/app-v1.3.0)。资产 `ha-relay-app-debug.apk` 大小 143,430,714 字节，SHA-256 `2ae5f504217af509ca2d252bc0bfd80370fbdd8b83ac9eee4d13bfab35a9c72a`。
- App 面板增强（提交 `5da04dd`，2026-12-29）：Android 工作流 **Build Android demo APK** 成功（run [`52441938578`](https://github.com/thedongcc/ha-relay/actions/runs/52441938578)）：`flutter analyze`、27 个测试、签名并发布 [Release app-v1.4.0](https://github.com/thedongcc/ha-relay/releases/tag/app-v1.4.0)。资产 `ha-relay-app-debug.apk` 大小 143,701,224 字节，SHA-256 `8f20a7de1a127a0b8bca637398e60c2bd487a810767c28982c496677bf062656`。
- 登录/手动同步/在线指示 + 加载项重连（提交 `8dde993`，2026-12-29）：
  - Android 工作流 **Build Android demo APK** 成功（run [`52444887901`](https://github.com/thedongcc/ha-relay/actions/runs/52444887901)）：`flutter analyze`、31 个测试、签名并发布 [Release app-v1.5.0](https://github.com/thedongcc/ha-relay/releases/tag/app-v1.5.0)（最新 Release）。资产 `ha-relay-app-debug.apk` 大小 143,705,320 字节，SHA-256 `76ec4403affb879378b0987bda0444b8e0a469aea5429990be445b0a9d2a2ab7`。
  - 加载项工作流 **Build HA Relay Bridge** 成功（run [`52444887898`](https://github.com/thedongcc/ha-relay/actions/runs/52444887898)）：发布 `0.3.1` 多架构镜像（心跳超时重连、握手拒绝重试；其无效 `watchdog: true` 配置导致仓库加载失败，已在 `0.3.2` 修复）。
  - 服务器工作流 **Build HA Relay Server** 成功（run [`52444887876`](https://github.com/thedongcc/ha-relay/actions/runs/52444887876)）：因服务器测试文件新增加载项重连测试而触发，测试、镜像与冒烟全部通过。
- 加载项 0.3.2 修复（提交 `5fc7cce`，2026-12-29）：移除 `config.yaml` 中无效的 `watchdog: true`，加载项工作流 **Build HA Relay Bridge** 成功（run [`52453752932`](https://github.com/thedongcc/ha-relay/actions/runs/52453752932)），重新发布 `ghcr.io/thedongcc/ha-relay-bridge:0.3.2` 与 `latest`；服务器工作流 run [`52453752900`](https://github.com/thedongcc/ha-relay/actions/runs/52453752900)（27 个 Python 测试）也成功。
- UI 重设计 + 加载项 0.4.0（提交 `fe3bf39`，2026-12-29）：
  - Android 工作流 **Build Android demo APK** 成功（run [`52457755977`](https://github.com/thedongcc/ha-relay/actions/runs/52457755977)）：`flutter analyze`、31 个测试、签名并发布 [Release app-v1.6.0](https://github.com/thedongcc/ha-relay/releases/tag/app-v1.6.0)（最新 Release）。资产 `ha-relay-app-debug.apk` 大小 144,856,296 字节，SHA-256 `96d13174dfb3bfd6e88c1961962a5052041a426d1b4fbc88e5b181c6889c5c72`。
  - 加载项工作流 **Build HA Relay Bridge** 成功（run [`52457755997`](https://github.com/thedongcc/ha-relay/actions/runs/52457755997)）：发布 `0.4.0` 多架构镜像（ingress 侧边栏面板、只读/域白名单权限、在线配置热重载）。
  - 服务器工作流 **Build HA Relay Server** 成功（run [`52457755802`](https://github.com/thedongcc/ha-relay/actions/runs/52457755802)）：32 个 Python 测试、构建推送 `ghcr.io/thedongcc/ha-relay:2.1.0` 与 `:latest`、容器冒烟通过。
- App 1.7.0（提交 `32111a9` / 远端 `be434e8`，2026-12-29）：
  - Android 工作流 **Build Android demo APK** 成功（run [`52484536260`](https://github.com/thedongcc/ha-relay/actions/runs/52484536260)）：`flutter analyze` 无问题、16 个测试通过、使用固定更新密钥签名并发布 [Release app-v1.7.0](https://github.com/thedongcc/ha-relay/releases/tag/app-v1.7.0)。资产 `ha-relay-app-debug.apk` 大小 144,844,008 字节，SHA-256 `e2b7312b088d8276dc54b29ee7fb7586da1d6749ab3f581bcd5499aeb016ce56`。
  - 本机复验：`aapt2` 读出 `versionName=1.7.0`、`versionCode=9`、`minSdk=24`、`targetSdk=36`；`apksigner` 校验通过，签名证书 SHA-256 为 `46332462b629d5bc119a876f81c6b566a605349ecb99f858444434df22ef99cb`（与 1.1.1 起的更新密钥一致）。
- App 1.8.0 + 全实体控制（本地提交 `cc22394` / 远端 `0af2951`，2026-12-29）：
  - Android 工作流 **Build Android demo APK** 成功（run [`52494818850`](https://github.com/thedongcc/ha-relay/actions/runs/52494818850)）：`flutter analyze` 无问题、20 个测试通过、签名并发布 [Release app-v1.8.0](https://github.com/thedongcc/ha-relay/releases/tag/app-v1.8.0)。资产 `ha-relay-app-debug.apk` 大小 144,856,296 字节，SHA-256 `781db0db1a635461b7d7d9aeb0245b6ab34d6d4641411f04de6b13d8cb4e2b95`。
  - 本机下载复验：SHA-256 与 Release 的 `.sha256` 文件一致；`aapt2` 读出 `versionName=1.8.0`、`versionCode=10`、`minSdk=24`、`targetSdk=36`；`apksigner` 校验通过，签名证书 SHA-256 仍为 `46332462b629d5bc119a876f81c6b566a605349ecb99f858444434df22ef99cb`。
  - 服务器工作流 **Build HA Relay Server** 成功（run [`52494818815`](https://github.com/thedongcc/ha-relay/actions/runs/52494818815)）：34 个 Python 测试通过，构建并推送 `ghcr.io/thedongcc/ha-relay:2.2.0` 与 `:latest`。
  - 加载项工作流 **Build HA Relay Bridge** 成功（run [`52494818804`](https://github.com/thedongcc/ha-relay/actions/runs/52494818804)）：构建并发布 `0.5.0` 多架构镜像。
- App 1.8.1 长名称完整换行修复（本地提交 `68ef84e` / 远端 `c08d471`，2026-12-29）：
  - Android 工作流 **Build Android demo APK** 成功（run [`52497375873`](https://github.com/thedongcc/ha-relay/actions/runs/52497375873)）：`flutter analyze` 无问题、21 个测试通过、签名并发布 [Release app-v1.8.1](https://github.com/thedongcc/ha-relay/releases/tag/app-v1.8.1)。资产 `ha-relay-app-debug.apk` 大小 144,856,296 字节，SHA-256 `b166b99bd18fcb48aebbf7a4e0c6c9536c0e1700d0056b3c7da770f2c8b8f629`。
  - 本机下载复验：SHA-256 与 Release 的 `.sha256` 文件一致；`aapt2` 读出 `versionName=1.8.1`、`versionCode=11`、`targetSdk=36`；`apksigner` 校验通过，签名证书 SHA-256 仍为 `46332462b629d5bc119a876f81c6b566a605349ecb99f858444434df22ef99cb`。
