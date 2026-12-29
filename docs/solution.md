# 方案总结、目标与实施路线

> **历史文档说明（2026-12-29 最新更新）**：本文记录的是初版受控白名单方案，其中“用户 token / 设备 token / 管理员 token / allowed_entities 白名单 / WSS”等设计已在简化版中改为“服务器地址 + 用户名密码、设备自动注册、全部实体、默认 HTTP”。**当前版本为服务器 2.2.0、加载项 0.5.0、Android App 1.8.0+10**：App 取消独立登录页，直接在控制面板里管理全部实体并自动匹配开关、亮度、数值、下拉选项、按钮/场景/脚本；具体操作与部署请看 [README](../README.md)，进度与需求请看 [project-summary.md](project-summary.md)。

## 1. 结论

要用自有 Android App 同时控制多台 HAOS，优先采用**应用层中继**，而不是把每台 HAOS 的完整页面/API 通过 frp 一类隧道暴露出去。

- **frp/网络层隧道**也能连接多台设备，但通常要按设备分配端口或子域名，还要处理泛域名证书；它搬的是完整端口，权限粒度粗，按 `device_id` 找设备的逻辑仍然要自己加一层网关。它更适合“临时远程打开完整 HA 页面”。
- **应用层中继**让每台 HAOS 的加载项主动、长连接到同一台中继服务。App 只带用户 token 调中继；中继按 `device_id` 找对应连接，按白名单转发少量受控动作。它适合“自有 App 做多设备、受控控制”，不需要给 HAOS 开公网端口。

两者不冲突：以后若需要远程维护完整 HA 页面，可以另设一个受限制的 Web 管理入口，和 App 控制通道分开。

## 2. 目标

### 2.1 要达成的结果

1. **多设备**：多台 HAOS 各自运行一个加载项，可同时在线连接到一台中继；App 看到自己有权访问的设备并切换操作对象。
2. **主动出站**：HAOS 无需公网 IP 或路由器端口映射；加载项向中继建立 WSS 长连接，断线自动重连。
3. **权限在云端收口**：App 用户 token 与设备 token 分离；用户只能看到/操作被授权的 `device_id`，不能只靠伪造 `device_id` 越权。
4. **受控动作**：只允许明确列出的服务动作和实体，不做任意 URL 透传、不把 Home Assistant 长期令牌放进 App 或中继。
5. **简单可运营**：第一版用 Python 异步 WebSocket + SQLite；一个单进程中继即可起步，并提供 Docker 部署入口。
6. **HAOS 直接安装与更新**：把加载项放在公开 GitHub 仓库，提供 `repository.yaml`、`config.yaml` 和 CI 构建的镜像；在 HAOS 添加仓库后可以直接安装，新版本发布后在加载项页面点击“更新”。
7. **服务器侧可观测**：提供带管理员令牌的网页监控台，可看到 HAOS 设备总数、在线/离线数量和每台设备的在线状态、最近心跳。
8. **App 有直观示例**：连接后通过“一键开关灯”按钮就能控制 HAOS 中白名单允许的灯，同时保留设备/实体列表作为更多例子。

### 2.2 最小 Demo 的验收标准

| 验收点 | 本次结果 |
|---|---|
| App 可输入服务器地址和用户 token，列出授权设备及状态 | 已实现（Flutter） |
| 两台模拟 HAOS 同时在线，通过中继分别读写不同设备 | 已通过本机双设备冒烟测试 |
| 无权限用户、未知实体、非白名单动作被拒绝 | 已通过服务器测试与冒烟测试 |
| 离线、超时、重复请求、重连等基本错误路径 | 已通过服务器测试（离线/超时/幂等/设备重连替换） |
| 真实 HAOS 加载项只调用本机 HA API | 加载项逻辑通过端到端测试（用假 HA API 代替真实 Core）；真实 HAOS 安装尚待现场验收 |
| 服务器网页显示在线设备 | 已实现只读监控台；21 个服务器测试通过；中继 + 模拟设备用无头浏览器实测显示总数 2、在线 1、离线 1，截图在 [docs/images/dashboard.png](images/dashboard.png) |
| Android 可运行、可一键开关灯 | Flutter 静态检查、19 个测试通过；构建了 `1.2.0+4` debug APK；真机/模拟器中的页面操作待现场验收 |
| HAOS 可直接从 GitHub 安装/更新 | 已提供根级加载项、仓库清单、版本化 `config.yaml` 和 GitHub Actions 镜像构建；真实 HAOS 安装与更新按钮待现场验收 |
| 服务器可上云 | GitHub Actions 自动测试、构建并推送 GHCR 服务器镜像；Ubuntu 24.04 首次配置脚本、一条命令更新与失败回滚；真实服务器 Compose/Caddy/TLS 待现场验收 |

### 2.3 第一版明确不做

- 不做完整 HA 管理页面、任意 URL/WebSocket 透传到 HA、通用 HTTP 代理。
- 不支持任意服务与参数（调光、空调模式、脚本等）；只支持开/关灯、开/关开关、读状态。
- 不做公网推送、实时订阅、离线命令队列、离线补发。控制命令过期不补发。
- 不做可写管理后台（网页监控台只读）、多租户后台、第三方登录、计费、设备注册审批 UI；Demo 使用 bootstrap 种子数据。
- 不做多个中继实例之间的连接路由；单进程内存在线表。

## 3. 目标架构与关键设计

```text
 Android App（Flutter）                  浏览器（管理员）
   │ HTTPS + Bearer 用户 token             │ HTTPS + Bearer 管理员 token
   ▼                                        ▼
自有云服务器：relay（aiohttp，单进程）─────┘
   ├── 用户/设备/权限：SQLite（bootstrap 首次装填）
   ├── 内存在线表：device_id → 当前 WSS 连接
   ├── 校验用户是否有权限操作 device_id
   ├── 按 request_id 把 App 请求与设备响应配对
   ├── 只读网页监控台：GET /api/v1/admin/overview
   └── 幂等缓存、离线/超时处理、日志
          ▲
          │ WSS（hello 用 device_id + device_token；心跳；请求/响应）
          │ 每台 HAOS 一条出站长连接
   ┌──────┴─────────────────┐
   ▼                        ▼
HAOS A 加载项            HAOS B 加载项      ……
   │ 调用本机 Supervisor 注入的 API
   ▼
Home Assistant Core（light / switch / sensor）
```

### 3.1 身份、权限与连接

- **App 用户**：中继签发/保存的用户 token（Demo 从 bootstrap 读取），只用于 App ↔ 中继。
- **HAOS 设备**：每台有独立 `device_id` 和 `device_token`。加载项连接 `/ws/bridge` 后先发送 `hello`，中继验证设备 token 和声明的 `allowed_entities`，成功后记录在线连接并返回心跳周期。
- **用户-设备授权**：中继对每次列表/命令请求检查 `(user_id, device_id)`；无权限与不存在的设备都返回 `403 forbidden`，避免枚举设备。
- **单设备单连接**：同一 `device_id` 新连接成功认证后会替换旧连接；旧连接上的等待请求失败并由调用方决定是否重试。连接表只在单进程内存中有效。

### 3.2 请求/响应协议（协议版本 1）

App → 中继（REST，`POST /api/v1/devices/{device_id}/commands`）：

```json
{"request_id": "由 App 生成且重试保持不变", "action": "light.turn_on", "entity_id": "light.demo_kitchen"}
```

中继 → 加载项（WSS JSON）：

```json
{"type": "request", "request_id": "中继生成的内部 ID", "action": "light.turn_on", "entity_id": "light.demo_kitchen"}
```

加载项 → 中继：

```json
{"type": "response", "request_id": "原样返回内部 ID", "ok": true, "data": {"entity_id": "light.demo_kitchen", "state": "on", "...": "..."}}
```

失败时 `ok=false` 且带 `error.code` / `error.message`。服务器维护 `内部 request_id → 等待中的 HTTP 请求`；同一设备可以同时有多个进行中的请求，不能假设“一条连接同时只有一个请求”。

### 3.3 白名单、状态与幂等

- **动作白名单**：仅 `light.turn_on`、`light.turn_off`、`switch.turn_on`、`switch.turn_off`、`state.get`。动作服务的域必须与实体域匹配（例如不能用 `switch.turn_on` 操作 `light.*`）。
- **实体白名单**：中继和加载项各校验一次；加载项上报的允许实体受中继配置上限限制（默认每设备 64 个）。
- **读回状态**：`state.get` 调 HA 状态接口；开关动作调用服务后会再次读取该实体状态，作为命令结果返回。
- **幂等**：幂等键为 `(user_id, device_id, App 的 request_id)`，默认缓存 60 秒。相同键且参数一致时：已成功的重放原结果/原错误；进行中则返回冲突；参数不一致则拒绝。内部 WS `request_id` 与 App `request_id` 不同，避免不同用户/设备的 ID 冲突。
- **超时与断线**：设备离线立即 `503 device_offline`；等待超过默认 15 秒返回 `504 device_timeout`，中继随后忽略迟到响应；加载项已收到的任务仍可能在本地执行完。发送失败也按离线处理。控制命令不排队补发。客户端 HTTP 超时默认 30 秒，略长于服务器的设备等待时间，让结构化、可重试的 `device_timeout` 优先返回；客户端本地超时返回 `client_timeout`，提示包含等待秒数、服务器地址和排查建议。连接页两个输入框均使用普通明文键盘且不隐藏令牌，令牌仅保存在运行内存中。

### 3.4 HAOS 加载项

- 加载项清单 [ha_relay_bridge/config.yaml](../ha_relay_bridge/config.yaml) 开启 `homeassistant_api: true`，Supervisor 注入 `SUPERVISOR_TOKEN`。
- 配置项：`relay_url`、`device_id`、`device_token`、`allowed_entities`。非本机地址拒绝明文 `ws://`，必须 `wss://`。
- 连接认证后按中继下发的周期（默认 20 秒）发送应用层 ping；对多个请求并发执行，心跳与请求共用一个发送锁；重连指数退避 1→30 秒。
- 调用 HA 只使用 `http://supervisor/core/api`：读状态走 `/states/{entity_id}`，开关走 `/services/{domain}/{service}`，请求体仅包含该实体 ID。错误返回收敛为少量安全错误码，不把 HA 原文或令牌回传 App。
- 当前 Demo 未做本地健康检查端点/Watchdog；生产化时补。

### 3.5 部署

- 正式部署：Ubuntu 24.04 + Docker，代码在 `/opt/ha-relay`。`bash scripts/setup-server.sh` 首次交互生成 `600` 权限的 `.env` 与 `deploy/bootstrap.json`（管理员、用户、设备三个独立强随机 token），再调用 `bash scripts/update-server.sh` 拉镜像并启动。`--no-start` 允许首次启动前先补好多设备种子。relay 容器以 uid `10001` 运行，setup 根运行时会 `chown 10001:10001 deploy/bootstrap.json`，非 root 无法 chown 时退回到 `0644`，避免 bind mount 的 `Permission denied: '/bootstrap.json'`。
- 服务器不编译：`docker-compose.yml` 的 relay 只有 `image: ghcr.io/thedongcc/ha-relay:<tag>`；Caddy（profile `tls`）自动申请/续期证书，把 HTTPS 与 WSS 反代到 `relay:8080`。域名 A/AAAA 指向服务器，云安全组/UFW 放行 80/tcp、443/tcp、443/udp。SQLite 放命名卷 `relay_data`，证书放 Caddy 命名卷。
- 更新：修改服务器代码并提升 `server/relay/__init__.py` 的 `__version__` → 推 `main` → 等 GitHub Actions **Build relay server** 成功 → 服务器执行 `bash scripts/update-server.sh`。脚本做 `git pull --ff-only`、记录旧镜像为 rollback、`docker compose pull`、`up -d`、最多 45 秒容器内健康检查；`up` 本身失败（例如 relay unhealthy 导致 Caddy 依赖不满足）或后续健康检查超时都会打印 relay 日志并切回旧镜像。`.env` 可用 `RELAY_IMAGE_TAG` 固定版本。没有 Watchtower 之类常驻自动更新器，更新时机由用户命令决定。
- 配置错误重置：`bash scripts/reset-server.sh [--yes] [--no-start]` 清理 relay/caddy 容器、`relay_data`、`caddy_data`、`caddy_config` 三个卷以及生成的 `.env`、`deploy/bootstrap.json`，随后重新运行 setup；不清除 git 源码。适用于首次配置错误或只有演示数据的阶段，有真实数据前必须先备份。
- 本地/演示：保留 Python 直接启动和模拟器；Compose 仍可清空 `COMPOSE_PROFILES` 并指定 `RELAY_BOOTSTRAP_HOST_FILE=./server/demo/bootstrap.json` 走 `127.0.0.1`。演示库与生产配置分离，`.env` 和 `deploy/bootstrap.json` 均不进 git。
- 单机起步足够容纳几十到数千台长连接（取决于机器规格与消息量），但本 Demo 未做容量压测；内存表/单进程限制了高可用与水平扩展。

### 3.6 网页监控台

- 路由：`GET /` 和 `GET /dashboard` 返回自包含的 `dashboard.html`；页面请求 `GET /api/v1/admin/overview` 获取统计和设备列表。
- 鉴权：页面要求输入管理员令牌，之后以 `Authorization: Bearer <RELAY_ADMIN_TOKEN>` 调接口；令牌只保存在当前标签页的 `sessionStorage`，不写 Cookie/localStorage。`RELAY_ADMIN_TOKEN` 为空时返回 `503 dashboard_disabled`；错误/缺失令牌返回 `401 invalid_admin_token`。
- 数据：`summary.total_devices`、`online_devices`、`offline_devices`；每个设备包含 `device_id`、`name`、`online`、`connected_at`、`last_seen_at`、`allowed_entities`。在线状态来自中继内存中的真实 WebSocket 会话，不依赖 App 上报。
- 展示：在线率/进度条、最近同步时间、设备卡在线徽标与最近心跳、已在线时长、最后在线时间、允许的实体、在线/离线筛选、名称/ID 搜索；每 5 秒轮询，页面不可见时暂停。网页不提供开关灯或修改权限，避免把只读监控面扩大成写后台。

### 3.7 GitHub 仓库分发与加载项更新

- 仓库根目录 `repository.yaml` 让 HAOS 可以把 GitHub 仓库添加为加载项仓库；根级 `ha_relay_bridge/config.yaml` 是加载项元数据，`version` 为发布版本，`image` 指向 GHCR。
- `.github/workflows/build-addon.yml` 在 `ha_relay_bridge/**` 或流水线本身变化后触发：读取元数据 → 生成 amd64/aarch64 矩阵 → 分别构建镜像并推送 `ghcr.io/thedongcc/ha-relay-bridge:<version>` → 发布多架构 manifest。
- 一次更新的发布流程：改代码、提升 `config.yaml` 的 `version`、推送 `main`、等待 Actions 成功。HAOS 里刷新加载项商店即可看到“更新”，Supervisor 拉取同版本镜像并保留配置。
- 已验证：GitHub Actions 成功构建 amd64/aarch64 镜像并发布多架构 manifest，匿名从 GHCR 拉取 `0.2.0` 返回 HTTP 200。待现场确认：仓库首次被 HAOS 添加、Supervisor 的“更新”按钮确实出现。CI 成功不等于真实 HAOS 安装已经验收。

### 3.8 服务器镜像分发与服务器更新

- `.github/workflows/build-server.yml` 在 `server/**` 或流水线自身变化并推送到 `main` 时运行：`test`（Python 3.12、21 个单元/集成测试）→ `image`（构建 `ghcr.io/thedongcc/ha-relay:<版本号>` 与 `:latest`，启动真实容器，对 `/healthz` 与管理员总览做冒烟测试后推送）。
- 服务器只用 `git pull --ff-only` 获取部署代码/文档/脚本，容器镜像由 `docker compose pull` 从 GHCR 获取；无服务器本地构建步骤。
- 首次交互与日常更新分离：`setup-server.sh` 只负责生成配置并打印三端参数（可重复运行会被拒绝，避免覆盖 token）；`update-server.sh` 幂等执行更新、健康检查、失败回滚；`reset-server.sh` 用于清空错误配置并重新引导。
- 限制：bootstrap 仅对全新数据库生效，网页监控台当前只读，不能在线增删设备/用户/权限；多设备应在首次启动前配置好，后续变更需操作 SQLite 或重新初始化 Demo 数据。`--no-start` 为首次多设备配置提供入口。

## 4. 实施路线

### 阶段 0：可运行 Demo（已交付，本轮加入分发、监控台与一键示例）

- 三端代码：Flutter App、服务器中继、HAOS 加载项；公开 GitHub 仓库与 Actions 加载项镜像流水线。
- 协议 v1：鉴权、用户-设备权限、实体/动作白名单、请求关联、短时幂等、超时、离线、设备重连替换、心跳。
- 服务器只读网页监控台：设备总数/在线/离线、设备在线状态和心跳；管理员令牌保护。
- App 的一键示例灯按钮与实体/设备列表；设备页每 10 秒自动刷新状态并显示在线设备数/最近同步时间，可暂停、前后台自动启停；本地模拟器、21 个 Python 测试、19 个 Flutter 测试；本机双设备冒烟；可安装的 debug APK。
- Docker/Compose/Caddy 部署脚本和使用说明：GHCR 服务器镜像流水线、Ubuntu 24.04 首次配置脚本、一条命令更新与失败回滚。
- 远端验证：加载项 Actions 流水线（run `52261822532`）全绿并发布 `0.2.0` 多架构镜像；Android Actions 流水线 run `52428864275` 全绿并发布 `app-v1.2.0`（`1.2.0+4`，19 个 Flutter 测试，包含自动刷新/暂停/前后台/失败保留状态；SHA-256 `c5cb5c63f9e06fccaf4a81ca7e4392e16c5d42229f825cb13a8c4b7f24521404`；签名证书与 `1.1.1` 相同，从 `1.1.1` 起可直接覆盖更新，首次从 `1.1.0` 升级需卸载一次）；服务器 Actions 流水线（run `52268133984`）全绿，发布 `ghcr.io/thedongcc/ha-relay:1.0.0` 与 `:latest`，并在 runner 上真实启动容器通过健康检查和管理员总览冒烟，两个 tag 均可匿名从 GHCR 拉取。

**退出条件**：本机全流程可跑通，相关自动化测试通过，文档能指导另一人本地启动。  
**未完成项**：真实 HAOS 通过 GitHub 仓库安装及点击更新验收、真实 Android 真机验收、Ubuntu 24.04 服务器上的完整 Compose/Caddy/公网 TLS 验收；这些需要在真实环境执行（服务器镜像容器冒烟由 GitHub Actions 完成）。

### 阶段 1：小范围试点（建议下一步）

1. 在 Ubuntu 24.04 服务器按 README 第 4 节运行 `bash scripts/setup-server.sh`；把脚本打印的真实 `wss://`、设备 token、实体白名单填进已安装的 HA Relay Bridge 并重启，确认连接成功。
2. 用真实 App 登录 `https://你的域名`（用户 token 由脚本生成），打开监控台确认设备在线，再点“快捷示例 · 一键开关灯”走通开/关灯与读状态。
3. 做一次服务器版本 bump 并推送，确认 **Build relay server** 成功、GHCR 新 tag 可拉取；在服务器运行 `bash scripts/update-server.sh`，确认 `healthz` 的 `version` 更新且 SQLite 数据保留。做一次加载项版本 bump，验证 HAOS 加载项详情页出现“更新”并可点击升级且配置保留。
4. 确认所有 demo 用户/设备/token 已停用，只用脚本生成的强随机 token（建议服务端后续只存哈希）；管理员 token 与 App token 保持独立，按真实用户分配设备。
5. 补基本运维：日志落盘/轮转、SQLite 备份与恢复演练、告警、只开 80/443 的安全组、容器自动重启验证。
6. 在真机和不同网络（Wi-Fi/移动数据）测试重试与离线提示；记录延迟和失败率并做小规模并发/长时间在线测试。

**退出条件**：一段时间内真实用户稳定使用，无越权；断网/重启后能自动恢复；可找出问题日志。

### 阶段 2：可运营版本

1. **账号与设备管理**：注册/登录（短期 access token + 可撤销 refresh token）、设备绑定/解绑/重置密钥、管理员或用户自助授权；token 哈希存储，支持撤销。
2. **数据库与多实例**：SQLite → PostgreSQL；设备连接仍由单个 gateway 实例持有，网关按 `device_id` 路由到连接所在实例（一致性哈希/注册表），或 Redis pub/sub 转投；等待响应和幂等缓存迁移到共享存储或按设备粘性路由。
3. **风控与审计**：按用户/IP/设备限流、命令审计（脱敏）、异常登录/离线告警、token 轮换。
4. **加载项加固**：Watchdog/健康检查、可观测日志、配置校验；升级和回滚流程；只支持必要动作和实体。
5. **CI 与发布**：在现有加载项镜像流水线上补 Python/Flutter 测试和 Android 正式签名构建；数据库迁移脚本、失败回滚方案、发布说明和流水线状态检查。

**退出条件**：支持预期并发和故障恢复，权限可撤销，出了问题能追溯、能回滚。

### 阶段 3：体验扩展（按需求再做）

- 实时状态推送：加载项只订阅白名单实体的 `state_changed`，通过已有 WSS 上报；中继再通过 App 的 WebSocket/SSE 或推送通道下发。不要无过滤广播 HA 全部事件。
- 更多受控动作类型与参数 schema（调光、场景、空调模式等）；需要参数化协议，同时保持白名单与幂等语义。
- 可选 MQTT 消息层以满足更大规模或设备侧已有 MQTT 基础设施；这是替代传输，不是第一步必须。
- 若需要远程打开完整 HA，管理入口单独做、单独鉴权/限制，不与 App 控制端口混用。

## 5. 主要风险与注意事项

- **安全**：Demo 的 bootstrap 明文 token 只能演示；任何真实环境都要替换。生产后端要使用 HTTPS、拒绝弱/复用 token、限流并最小权限授权。
- **监控台凭据**：管理员令牌是查看全部设备在线状态的高权限凭据，必须独立于用户 token、足够随机、只通过 HTTPS 传输，不能写进 App 或公开仓库；网页只读，不返回设备 token。
- **更新链依赖外部服务**：GitHub Actions、GHCR 可达性和包可见性都会影响“点击更新”。真实 HAOS 测试需确认镜像 manifest、版本标签及 `config.yaml` 版本一致。
- **幂等范围有限**：只对相同 `request_id` 的短时重试有效，不是跨重启持久幂等；`toggle`、相对增减等不可安全重试的动作不支持。
- **单点故障**：单进程中继或单台云服务器宕机会使所有控制不可用，恢复后加载项会自动重连；阶段 2 再谈高可用。
- **HA 实体差异**：bootstrap/模拟器用的是 `light.demo_kitchen` 等示例实体；真实 HAOS 必须在加载项配置和云端授权/白名单中都填实际实体 ID。
- **未现场验证的部分不能当作已完成**：真实 HAOS 的加载项安装/点击更新、真实 Android 真机、公网证书和 Docker 运行，需按阶段 1 清单逐项验收。
