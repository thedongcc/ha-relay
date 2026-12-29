# HA Relay 项目总结：进度、历史与需求

> 更新日期：2026-12-29  
> 仓库：<https://github.com/thedongcc/ha-relay>  
> 本文依据仓库代码与提交历史、已验证的构建结果，以及用户截至 2026-12-29 的反馈整理。  
> **重要：用户 2026-12-29 的最新简化要求尚未实现；本文先完成需求归档和现状说明。**

## 1. 一句话结论

HA Relay 是一个**应用层中继**：Android App 把带 `device_id` 的请求发给自己的服务器，服务器通过 HAOS 加载项主动建立的 WebSocket 长连接转发给对应 Home Assistant。它不是 frp 之类的通用隧道，也不要求 HAOS 有公网 IP。

目前已经完成并交付：

- GitHub 仓库和可直接由 HAOS 加载项仓库添加的项目。
- HAOS 加载项 `ha_relay_bridge`，有单独的自动构建、GHCR 镜像和更新流程。
- 基于 aiohttp + SQLite 的中继服务器，以及多设备在线状态网页监控台。
- Flutter Android App：设备列表、实体状态、一键开关灯、单实体操作、自动刷新。
- Ubuntu 24.04 + Docker Compose 的服务器安装、更新、回滚和重置脚本。
- 可重复的 GitHub Actions 构建与 Android Release 发布。

最新要求是“更简单”：不要安全键盘、不要强制 HTTPS/token、用账号密码或更简单的方式、HAOS 端少配置且能访问全部设备、直接填服务器地址、服务器端尽量极简。**这些是下一轮开发需求，不是当前已完成功能。**

## 2. 用户需求演进

| 时间 | 用户要求 | 当前状态 |
|---|---|---|
| 2026-12-28 上午 | 不用隧穿；服务器做自己的 API 转发；多台 HAOS 同时连接、按 device_id 路由；HAOS 里做应用接入；做一个 Flutter Demo、HA 应用、服务器部署 | 已完成初版 Demo、三端代码和部署文件 |
| 2026-12-28 下午 | 应用放 GitHub，用户在 HAOS 中添加仓库并安装，作者更新后能在加载项页面直接更新；服务器有网页，能看在线设备数量和在线状态；App 给简单例子（按钮开关 HAOS 灯） | 已实现 GitHub 仓库、加载项发布流程、网页监控台、一键开关灯 |
| 2026-12-28 下午 | 服务器是 Ubuntu 24.04 LTS，有 Docker；希望服务简单可控，部署内容和更新尽量来自 GitHub，每次更新不用很多步骤 | 已部署 GHCR 镜像工作流、Compose、Caddy、安装/更新/重置脚本 |
| 2026-12-28 傍晚 | 配置错了要重来；随后遇到 relay 启动失败、加载项缺少启动配置、bootstrap 权限错误 | 已增加重置脚本、启动失败回滚、bootstrap 权限修复；用户重配后的结果本文不臆测 |
| 2026-12-28 傍晚 | App 输入框弹出安全键盘；超时过短；需要给出直接安装命令 | v1.1.1 将 token 输入改为明文、HTTP 超时 30 秒、签名更新流程；已给 adb 命令 |
| 2026-12-29 上午 | 继续开发 App | v1.2.0 增加设备列表自动刷新、同步状态和暂停开关，并发布 APK |
| 2026-12-29 上午 | **新反馈：输入框仍弹安全键盘；连接失败；没有 SSL 证书，不必须用 HTTPS 就用 HTTP；不要必须用户 token；HAOS 少配置且能访问全部设备，不要手写设备支持列表；服务器尽量极简；可以有账号密码但不能只用唯一 token；relayUrl 直接填服务器地址；把进度、历史、要求总结成文档** | **需求已记录，代码未改；本文就是总结文档** |

### 2.1 最新要求逐项拆解（待开发）

以下是用户 2026-12-29 最新反馈的逐条整理，便于下一轮直接当验收清单：

1. **输入框不要安全键盘**：普通文本输入，不要再出现输入法安全键盘。
2. **连接问题**：当前输入受限（地址格式、token 必填、HTTPS 限制）且请求失败，需要让手机能直接连上服务器。
3. **服务器没有 SSL 证书**：不需要证书时直接允许 HTTP，不要强制 HTTPS/WSS。
4. **不强制用户令牌**：这只是测试，越简单越好；不能把“每个用户一个唯一 token”当作唯一登录方式。
5. **可以有账号密码**：相比长随机 token，普通账号密码可以接受；但不应再要求唯一的用户 token。
6. **HAOS 端配置要少**：不要手写设备支持列表；应用应能访问全部设备。
7. **服务器端尽量极简**：减少 bootstrap、多套 token、白名单、复杂部署等步骤。
8. **服务器地址直接填**：relay URL 输入服务器地址即可，不要用户自己拼协议、路径。
9. **整理文档**：把项目进度、历史和所有要求整理出来。

### 2.2 对“证书”问题的确切说明

- **没有人工购买、上传或内置任何服务器证书。** 仓库里没有证书文件或私钥。
- 初始部署脚本 `scripts/setup-server.sh` 默认把 `COMPOSE_PROFILES=tls` 写入 `.env`，Caddy 使用域名通过 ACME **自动申请/续期**证书。这是自动 HTTPS 配置，不等于已经验证证书签发成功。
- 能否自动签发取决于域名解析是否指向该服务器、80/443 是否可从公网访问等条件；目前**没有证据证明用户服务器已经取得证书**。
- 当前 Compose 只把 relay 的 8080 映射到服务器 `127.0.0.1`，所以即使 App 允许 HTTP，外部手机也不能直接访问 `http://服务器IP:8080`；HTTP 直连属于下一轮要改的部署方式。可选方案是去掉强制 TLS profile、让 relay 映射到 `0.0.0.0` 或防火墙允许的端口；本轮仅记录，尚未实施。

## 3. 当前架构（v1.2.0 实际实现）

```text
Android App (Flutter)
  │  HTTP/HTTPS：服务器地址 + 用户 token
  │  GET  /api/v1/devices
  │  POST /api/v1/devices/{device_id}/commands
  ▼
中继服务器 (aiohttp，Docker)
  ├─ 校验用户；查用户-设备权限
  ├─ 按 device_id 查当前 WebSocket 连接
  ├─ 校验允许的 action、实体格式、允许实体列表
  ├─ request_id 关联响应；超时、离线、短时幂等
  ├─ SQLite：用户、设备、权限、最近在线时间
  └─ / 与 /dashboard 网页监控台
                 ▲
                 │ WSS 长连接（加载项主动连出）
                 │ hello + device token；心跳；并发 request_id
HAOS 加载项 ha_relay_bridge
  ├─ 读取 /data/options.json：服务器 URL、device_id、device token、允许实体
  ├─ 校验当前实体在 allowed_entities 内
  └─ 用 Supervisor 注入的令牌调用本机 HA API
                 ▼
             Home Assistant
```

### 3.1 组件与目录

| 组件 | 位置 | 说明 |
|---|---|---|
| Android App | [app/](../app/) | Flutter；连接页、设备列表、实体状态、快捷示例、自动刷新 |
| 中继服务器 | [server/relay/](../server/relay/) | Python aiohttp 服务、协议校验、网关、SQLite 存储、网页监控台 |
| HAOS 加载项 | [ha_relay_bridge/](../ha_relay_bridge/) | 仓库根目录加载项；`config.yaml`、`config.py`、`bridge.py`、`ha_client.py` 等 |
| HA 仓库元数据 | [repository.yaml](../repository.yaml) | 供 HAOS 添加为加载项仓库 |
| 容器部署 | [docker-compose.yml](../docker-compose.yml)、[deploy/Caddyfile](../deploy/Caddyfile)、[.env.example](../.env.example) | relay、可选 Caddy、环境变量示例 |
| 部署脚本 | [scripts/](../scripts/) | `setup-server.sh`、`update-server.sh`、`reset-server.sh` |
| 自动构建 | [.github/workflows/](../.github/workflows/) | 加载项镜像、服务器镜像、Android 签名 Release |
| 模拟与测试 | [server/demo/](../server/demo/)、[server/tests/](../server/tests/)、[app/test/](../app/test/) | 模拟设备/HA API、Python 测试、Flutter 测试 |
| 旧方案说明 | [docs/solution.md](solution.md) | 初版方案、协议与实施路线（部分描述已被后续实现/新需求超越） |
| 本总结 | [docs/project-summary.md](project-summary.md) | 当前状态、历史、需求与差距 |

### 3.2 当前认证与权限模型

- **App 用户**：每个用户在 SQLite 中存一条记录，登录凭据是唯一的随机用户 token；请求头为 `Authorization: Bearer <用户token>`。当前没有用户名/密码、注册、登录会话、找回密码或 token 过期逻辑。
- **管理员**：网页监控台 API 使用 `.env` 中的单一 `RELAY_ADMIN_TOKEN`（另一个不同的唯一 token）。未配置则后台 API 禁用。
- **设备**：每个设备有 `device_id` 和独立的 `device_token`，加载项 hello 时提交；服务器存 token 的 SHA-256 哈希。
- **权限**：`permissions` 表把用户和设备关联起来；`list_devices_for_user` 只返回被授权设备。
- **实体白名单**：设备的 `allowed_entities` 来自 bootstrap 文件或加载项 hello；网关在转发前检查实体是否在列表内，否则 `entity_not_allowed`。
- **动作白名单**：仅支持 `light.turn_on`、`light.turn_off`、`switch.turn_on`、`switch.turn_off`、`state.get`；动作服务域必须与实体域一致。

> 结论：**当前是“用户 token + 设备 token + 管理员 token”的多套唯一 token 模式，不是账号密码模式。** 这正是最新用户要求要改掉的地方。

### 3.3 中继服务器现状

- aiohttp 应用，协议版本 1；默认监听 8080；`/healthz` 提供版本等健康信息。
- 路由：`GET /healthz`、`GET /`、`GET /dashboard`、`GET /api/v1/admin/overview`、`GET /api/v1/devices`、`POST /api/v1/devices/{device_id}/commands`、`GET /ws/bridge`。
- SQLite 表：`users`、`devices`、`permissions`；token 只存哈希。`RELAY_BOOTSTRAP_FILE` 仅在数据库没有任何用户和设备时导入一次。
- bootstrap JSON 包含 `users`、`devices`（含允许实体）和 `permissions`；部署脚本可自动生成。
- 可靠性：`request_id` 8–64 位，连接/响应关联，请求超时（默认 15 秒，可配）、离线错误、短时幂等（默认 60 秒，可配）、心跳（默认 20 秒/60 秒超时）、连接断开的待处理请求清理。
- 默认环境变量：请求超时 15 秒、心跳间隔 20 秒、心跳超时 60 秒、幂等 TTL 60 秒、每设备最多 64 个实体；日志级别、端口、镜像 tag 等可配。完整表见 [.env.example](../.env.example)。
- 测试：`python -m unittest discover -s tests -v`，共 **21 个通过**。

### 3.4 网页监控台现状

- `GET /` 提供静态 [dashboard.html](../server/relay/dashboard.html)，不需要额外前端构建。
- 管理员输入 `RELAY_ADMIN_TOKEN` 后调用 `GET /api/v1/admin/overview`；数据显示设备总数、在线数、离线数、在线占比、最近同步时间、设备卡片（名称、device_id、在线状态、最近心跳、已在线时长、最近在线、允许的实体）。
- 支持搜索、全部/在线/离线筛选、手动刷新、每 5 秒自动刷新；页面右上显示实时连接状态。
- 在线 = 中继当前持有该设备的活跃桥接会话；离线 = 没有会话。最近在线来自持久化的 `last_seen_at`。
- 截图：[docs/images/dashboard.png](images/dashboard.png)。示例截图显示 2 台设备、1 台在线、1 台离线。
- 监控台管理的是中继服务器的设备连接，不是 Home Assistant 的完整状态前端。

### 3.5 HAOS 加载项现状

- 名称 `HA Relay Bridge`，slug `ha_relay_bridge`，当前版本 **0.2.0**，镜像 `ghcr.io/thedongcc/ha-relay-bridge`，支持 amd64/aarch64，开启 `homeassistant_api: true`。
- 当前配置项（全部是必填或强约束）：
  - `relay_url`：必须是完整 `ws://` 或 `wss://` 地址，例如 `wss://relay.example.com/ws/bridge`；非本机地址不允许明文 `ws://`。
  - `device_id`：设备 ID。
  - `device_token`：密码类型，每台设备独立。
  - `allowed_entities`：**必填且不能为空**的实体列表，每项形如 `light.kitchen`；容器端要求用户自己写支持列表。
- 当前只支持灯/开关的四个动作和 `state.get`；加载项会检查实体是否在白名单、动作域是否匹配。它**不能任意控制全部 HA 设备或调用全部服务**。
- 连接由加载项主动向服务器发起；WSS；心跳、并发请求、指数退避重连；通过 Supervisor 注入的 URL/token 访问本机 Home Assistant。
- 自动构建工作流 `build-addon.yml` 在首次引入/后续推送构建并发布多架构镜像；HAOS 中加载项的“更新”依赖该镜像发布和加载项版本清单刷新。

### 3.6 Android App 现状（v1.2.0）

- 包名 `com.harelay.ha_relay_app`；测试构建 `versionName 1.2.0`、`versionCode 4`；minSdk 24（Android 7.0）、targetSdk 36。
- 连接页：必填“服务器地址”和“用户令牌”；没有匿名/免 token 模式，也没有用户名密码。`RelayApi.normalizeBaseUrl` 要求 `http://` 或 `https://` 开头并带主机名；只填 IP/域名/端口会报错。
- 用户 token 输入框当前设置为 `keyboardType: TextInputType.text`、`obscureText: false`、关闭自动纠错和建议，界面保留“令牌明文显示”的提示；但**尚不能确定为何仍出现安全键盘**，也未针对具体输入法做额外规避或真机验证。
- Release 模式代码策略：`http://` 只允许回环/模拟器地址，其他走 HTTPS 提示；Debug 构建使用 debug 的 Android 网络安全配置允许明文 HTTP。Debug APK 是演示的主要发布物。
- 设备页：设备列表、在线/离线、最近同步、每 10 秒自动刷新并可在前台切换、前后台自动暂停/恢复、手动刷新、实体卡片、`light`/`switch` 切换按钮、顶部“快捷示例 · 一键开关灯”按钮（调用只读状态后再按状态开/关灯）。
- HTTP 超时默认 **30 秒**；支持 `RelayApi(baseUrl:..., timeout:...)` 注入。
- 请求失败会显示中文错误 (BaseException 映射) 和重试；App 不保存长期 token（重启后需重新输入）——当前为测试 Demo 定位。
- 测试：`flutter analyze` 无问题，`flutter test` **19 个通过**（含 HTTP 超时、明文输入框组件测试、自动刷新组件测试等）。

### 3.7 部署、更新与发布现状

- **服务器**：Ubuntu 24.04 + Docker；`scripts/setup-server.sh` 生成 `.env`、`deploy/bootstrap.json`，chown 给容器 uid 10001，执行首次更新；`scripts/update-server.sh` 拉取 GitHub 最新配置、拉取 GHCR `ghcr.io/thedongcc/ha-relay:latest`、启动并等待健康检查，失败自动回滚到旧镜像；`scripts/reset-server.sh --yes` 清空容器卷（包括 SQLite 数据）和生成配置，再重新初始化。服务器**不本地构建镜像**。
- **服务器镜像 CI**：`build-server.yml` 固定对 server 改动运行测试、构建并冒烟测试容器，再推送版本 tag 和 `latest` 到 GHCR。
- **Android CI**：`build-app.yml` 运行 Flutter analyze/test，按 pubspec 版本构建 debug APK，用 GitHub Secrets 中的固定更新密钥签名和目标 tag 发布到 GitHub Releases（最新 `app-v1.2.0`）。
- **签名**：v1.1.0 及更早使用临时调试签名，升级到 v1.1.1 需要先卸载一次；从 v1.1.1 起固定签名，可以 `adb install -r` 覆盖升级。签名证书 SHA-256 指纹 `46332462b629d5bc119a876f81c6b566a605349ecb99f858444434df22ef99cb`。密钥和密码备份在本机 `.tools/app-signing/`，并作为 Actions Secrets 保存；**不要删掉密钥，否则后续版本又无法覆盖更新**。
- **最新 APK**：[app-v1.2.0 Release](https://github.com/thedongcc/ha-relay/releases/tag/app-v1.2.0)，资产 `ha-relay-app-debug.apk`（143,430,714 字节），SHA-256 `c5cb5c63f9e06fccaf4a81ca7e4392e16c5d42229f825cb13a8c4b7f24521404`。下载地址：<https://github.com/thedongcc/ha-relay/releases/latest/download/ha-relay-app-debug.apk>。
- **用户实际环境**：用户已把仓库加到 HAOS 并安装加载项；用户在 Ubuntu 24.04 服务器上运行过部署脚本、更新和重置；曾配置域名 `thedong.cc`。最后一次已知服务器报错已通过 bootstrap 权限修复推进，但**最新连通性、证书状态和加载项在线状态需以服务器现场日志为准**，不在本文中假设。

## 4. 项目历史时间线

| 日期（Asia/Shanghai） | 阶段 | 结果 |
|---|---|---|
| 2026-12-28 上午 | 讨论 frp/隧穿 vs 应用层中继，确定多 HAOS + 自有服务器方案；搭建最初 Demo | aiohttp 中继、SQLite、Flutter App、HAOS 加载项、模拟设备、服务器测试和本地 APK |
| 2026-12-28 下午 | 用户要求 GitHub 安装与 HAOS 内更新、服务器网页监控、App 一键开关灯 | 建公共仓库 `thedongcc/ha-relay`；网页监控台、加载项镜像工作流、App 发布工作流、快捷示例按钮；首次发布 APK |
| 2026-12-28 下午至傍晚 | 为 Ubuntu 24.04 Docker 部署做简化 | GHCR 服务器镜像、Compose、Caddy TLS 配置、安装/更新/重置脚本、bootstrap 模板文档；修复 Windows→GitHub push 可用性（Git smart HTTP 受限，使用 Git Data API 助手） |
| 2026-12-28 傍晚 | 用户配置出错，relay 不健康；重跑 setup 后又遇到 `/bootstrap.json` 权限拒绝 | 新增清空重来脚本；修复 bootstrap 挂载文件宿主属主 `10001:10001`；更新脚本失败可回滚；CI 和部署测试通过 |
| 2026-12-28 傍晚 | App 安全键盘、超时、直接 adb 安装 | v1.1.1：token 改明文输入、超时 20ms→30s、固定签名 CI 发布；旧临时签名首次升级需卸载一次 |
| 2026-12-29 上午 | “继续开发 App” | v1.2.0：在线设备数/最近同步卡片、10 秒自动刷新、暂停开关、前台/后台生命周期处理；19 个 Flutter 测试通过；发布并验证 APK 与签名 |
| 2026-12-29 10:17 起 | 用户提出大简化要求，并先要求项目总结 | 本文档；**尚未修改 App/加载项/服务器代码** |

### 4.1 提交历史（截至本文档之前）

| 提交 | 主题 |
|---|---|
| `e1eca57` | docs: record Android 1.2.0 release verification |
| `f2c83f0` | feat(app): auto-refresh device status with sync summary |
| `88c33f1` | docs: record Android 1.1.1 release and signing verification |
| `a0c9dc8` | fix(ci): strip CRLF from pubspec version before parsing |
| `f23ed69` | fix(app): plain-text inputs, longer HTTP timeout, and signed update releases |
| `5e73b69` | Fix bootstrap permissions for unprivileged relay container |
| `ff19820` | reset+rollback（重置/回滚） |
| `3162d63` | server CI |
| `5e1c3a8` | build single-platform image |
| `c37cbac` | CI dep |
| `cc0cc1b` | GHCR server deployment |
| `ef23c6c` | docs builds |
| `2b8bd69` | dashboard + APK workflow |
| `a85c589` | dashboard/one-tap/addon publish |
| `e186215` | fix addon metadata |
| `d837dbc` | initial demo |

> 以 GitHub `main` 与本地仓库为准；Push 由 `.tools/push_github.ps1` 经 GitHub API 创建提交，因此 API 生成的远端提交 SHA 与本地提交 SHA 可能不同，但文件树内容一致。

## 5. 最新要求与当前实现的差距

| 用户要求 | 当前实现（v1.2.0） | 差距/风险 | 状态 |
|---|---|---|---|
| 不要安全键盘 | token 输入已改明文、普通 text keyboard | 用户实测仍有安全键盘；可能涉及输入法/旧安装包/自动填充属性，根因未确认 | **待排查与修复** |
| 连接不上 | 地址需完整 `http(s)://`；token 必填；Release 策略限制 HTTP；debug 允许明文；relay 端口只绑定 127.0.0.1 | 用户的具体错误未知，需要 App 错误提示/服务日志；输入越简化越可能让用户填“服务器地址”失败 | **待排查与改造** |
| 没 SSL，能用 HTTP 就用 HTTP | 仓库无证书；setup 强制 TLS profile + Caddy 自动 ACME；Compose relay 只在本地 127.0.0.1:8080 | 需提供真正的 HTTP 直连模式（端口映射/防火墙/协议提示），不能只改文案 | **待实现** |
| 不要强制用户 token | REST 和 WS 全部依赖 token；用户 token 是唯一用户身份 | 需要账号会话或更简单认证设计；需要同时处理网页后台管理员登录 | **待设计/实现** |
| 可以有账号密码，不能只用唯一 token | 没有用户名/密码/登录会话；bootstrap 生成随机 token | 需要数据库迁移、首次管理员创建、密码哈希、会话/登出、凭据安全 | **待设计/实现** |
| HAOS 配置少、访问全部设备、不写支持列表 | `allowed_entities` 必填非空；只有灯/开关动作；只允许同域；通过 Supervisor API | 需要自动发现实体、支持更广的服务/状态、默认全部或明确安全的简化策略 | **待设计/实现** |
| 服务器端极简 | bootstrap 文件、管理员 token、用户 token、设备 token、白名单、权限表、Caddy | 需要收敛到最小配置与最少的启动步骤；需要取舍安全边界和兼容性 | **待设计/实现** |
| relayUrl 直接填服务器地址 | 加载项 `relay_url` 必须为 `ws(s)://.../ws/bridge`；App 地址必须 `http(s)://host` | 需要统一输入：接受 IP/域名/端口，自动推导协议与路径（HTTP 默认 `http/ws`） | **待实现** |
| 总结文档 | 本文 | 已归档；代码改动尚未开始 | **完成（本次交付）** |

### 5.1 下一轮建议的极简方向（仅为提案，不是已实现承诺）

1. **App 端**：只保留“服务器地址”一个地址框，输入 `IP:端口` 或域名自动补全/推导；默认先试 HTTP（测试阶段），HTTPS 作为可选；移除“必须 token”的登录方式，改成用户名+密码（或首次设置密码）并保存会话；明确关闭安全键盘/自动填充，优先用真机验证。
2. **HAOS 加载项**：`relay_url` 只填服务器地址（默认 ws、自动拼 `/ws/bridge`），只保留服务地址和可选的名称/配对信息；不再要求用户逐项写 `allowed_entities`；自动列出所有实体并支持常见 HA 服务。具体如何在不使用唯一 token 的前提下配对设备，需要在开发前定一个简单方案。
3. **服务器端**：最小部署只需端口 + 一个管理员账号密码（配置在环境或首次初始化）；网页和 App 共用账号体系；设备连接可改为服务器生成配对码/加载项确认，避免为每台设备手动配置唯一 token；默认支持 HTTP 直连或由部署配置明确选择 Caddy HTTPS。安全上仍建议公网使用 HTTPS，但测试阶段按用户要求允许 HTTP。
4. **文档与流程**：保留 GitHub Actions 自动构建、APK Release、加载项镜像和“一点击更新/一条命令更新”的既有习惯；新方案必须更新 README、部署脚本和测试。

> 以上方向仅为下一轮讨论/实现的起点，需要特别确认“账号密码”“设备如何关联”“是否默认 HTTP 暴露 8080”三个选择；本文不修改现有行为。

## 6. 当前版本使用与验收命令（v1.2.0，尚未按新要求改）

### 6.1 直接通过 adb 安装最新 APK

```powershell
# 电脑上已安装 adb，手机已开启 USB 调试并允许此电脑
adb devices
curl.exe -L "https://github.com/thedongcc/ha-relay/releases/latest/download/ha-relay-app-debug.apk" -o "$HOME\Downloads\ha-relay-app-debug.apk"
adb install -r "$HOME\Downloads\ha-relay-app-debug.apk"
```

- 如果手机上是 **v1.1.0 或更早**（临时签名），第一次升级需先 `adb uninstall com.harelay.ha_relay_app`，再安装；从 v1.1.1 起签名固定，可以覆盖升级。
- 当前最新包是 v1.2.0；安装后需要输入服务器完整地址（例如 `http://192.168.1.10:8080` 或 `https://域名`）和用户 token，不能只填裸 IP/域名。
- v1.2.0 发布资产验证值见第 3.7 节。

### 6.2 继续更新 App（开发完成后）

仓库的 `.github/workflows/build-app.yml` 在 App 代码变更推送到 GitHub 后自动构建并发布最新 Release，无需手工重复打包上传。当前一轮的简化开发完成后需要同步更新版本号、发布说明和本文档。

### 6.3 服务器常用命令（现状）

```bash
# 首次部署/重新初始化（会生成配置与随机 token，清空已有数据）
cd /opt/ha-relay
bash scripts/reset-server.sh --yes

# 日常更新（拉取配置、拉 GHCR 镜像、健康检查、失败回滚）
bash scripts/update-server.sh

# 查看日志/状态
docker compose ps
docker compose logs --tail=100 relay
```

- 目前 setup 默认启用 Caddy 自动 HTTPS；Caddy 的证书能否签发取决于域名和 80/443 网络。**这不是用户已获得证书的保证。**
- 目前 HTTP 直连（手机直接访问服务器 IP:8080）没有开箱即用：Compose 只暴露了本机 127.0.0.1，这是新要求的待改项。

## 7. 已验证的结果与未验证边界

### 7.1 已验证

- Python 服务器测试：**21 个通过**；包括真实加载项代码对模拟 HA API 的端到端测试。
- Flutter：`flutter analyze` 无问题；**19 个测试通过**。
- 两个模拟 HA 设备同时连接中继、一键开关灯、设备隔离的本地流程通过。
- GitHub Actions 服务器镜像构建、加载项镜像构建、Android 签名 Release 流程已配置；最近 Android run `52428864275` 成功（v1.2.0）。
- v1.2.0 APK：大小 143,430,714 B；SHA-256 `c5cb5c63f9e06fccaf4a81ca7e4392e16c5d42229f825cb13a8c4b7f24521404`；`aapt2` 校验包名/版本/minSdk/targetSdk/INTERNET；`apksigner` v2/v3 验证通过；证书与 v1.1.1 相同（固定签名生效）。

### 7.2 尚未验证/无法从仓库确认

- 用户服务器此刻的容器状态、Caddy 是否已拿到证书、域名解析是否生效、公网 80/443 是否放行。
- 用户手机型号/输入法为什么仍弹安全键盘；用户报告“请求失败”的具体错误消息和服务器日志。
- Docker Compose/Caddy 在全新 Ubuntu 机器或当前用户服务器上的完整实机端到端验收（本开发机无 Docker，脚本仅做过桩测试和语法检查）。
- 本开发环境未完成真实 HAOS 完整控制流程和真实 Android 设备的自动验收；用户反馈表明已安装加载项并尝试连接过 App，具体成功到哪一步仍需第 9 节的现场信息确认。
- 新要求的账号密码、HTTP 直连、无白名单全设备访问、裸地址输入等，均尚未实现。

## 8. 当前已知限制与后续工作

1. **安全键盘/明文输入**：不存密码当前是测试简化，明文 token 也带来肩窥/日志风险；下一轮改账号密码时要避免把密码放入日志或提交历史。
2. **认证过重且只有 token**：与最新用户要求明显冲突，是优先重构项。
3. **全设备访问**：加载项只能控制灯/开关并读取状态；需要扩展实体发现与服务范围时还要补测试，防止变成无限制代理。
4. **部署复杂度**：Caddy、bootstrap、多 token 是此前为了可控与安全加的；用户现在要更简单，下一轮应考虑 HTTP 直连模式、最简首次启动与清楚提示，不能只删文档。
5. **自动更新**：App 通过 GitHub Release 手动或脚本下载；HAOS 加载项通过仓库更新/镜像 tag；服务器通过 `update-server.sh` 拉取。新版本都需要保持版本号同步。
6. **公网安全**：使用 HTTP 明文传输仅适合内网/测试；一旦暴露公网，账号密码和指令可被窃听。后续仍应提供 HTTPS 选项。
7. **状态推送/离线消息**：当前仅请求-响应，无实时状态推送或离线队列；设备离线返回错误，过期指令不执行。
8. **单实例**：WebSocket 连接在单个中继进程内存中；多实例部署需要路由/共享状态，目前未实现。

## 9. 排障时建议向用户收集的信息（下一轮）

- 手机实际安装的 App 版本（v1.2.0？）以及输入法名称、哪些字段弹安全键盘的截图/录屏。
- App 中填写的完整服务器地址形式（可打码 IP/域名），点连接后显示的具体错误文案。
- 服务器上 `docker compose ps`、`docker compose logs --tail=100 relay` 和（如启用）Caddy 日志；当前域名是否有 A 记录、80/443 是否放行。
- 当前是否真的需要外网访问；如果只是局域网测试，最简路线是直接 HTTP + 服务器 IP:端口，不启用 Caddy。

## 10. 相关文档与入口

- [README](../README.md)：安装加载项、部署、App 安装和更新说明（仍按当前 v1.2.0 实现撰写）。
- [方案与实施路线](solution.md)：初版架构和协议设计。
- [网页监控台截图](images/dashboard.png)。
- [最新 Release](https://github.com/thedongcc/ha-relay/releases/latest)。
- [服务器镜像工作流](../.github/workflows/build-server.yml)、[加载项工作流](../.github/workflows/build-addon.yml)、[Android 发布工作流](../.github/workflows/build-app.yml)。
