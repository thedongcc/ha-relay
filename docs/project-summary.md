# HA Relay 项目总结：进度、历史与需求

> 更新日期：2026-12-29（v1.8.1 后更新）
> 仓库：<https://github.com/thedongcc/ha-relay>
> 本文依据仓库代码、本地测试结果和此前用户反馈整理；尚未在真实 HAOS、真实 Android 手机、真实 Ubuntu Docker 环境完成实机验收。
> **2026-12-29 最新状态：服务器 2.2.0、加载项 0.5.0、Android App 1.8.1+11。**
>
> **App 1.8.1 最新修复**：针对用户反馈“组件名称太长被截断看不全”，移除了控制面板顶部设备名、实体卡片标题与 entity_id、设备总览卡片、实体管理弹层标题与列表等所有名称/说明文字的单行限制和省略号，改为完整自动换行；操作失败提示也不再限制 3 行。新增“长实体名和设备名完整换行显示”组件测试，`flutter analyze` 无问题、21 个 Flutter 测试通过；发布 [app-v1.8.1](https://github.com/thedongcc/ha-relay/releases/tag/app-v1.8.1)。此前记录里“超长名称换行显示”的说法与 1.8.0 代码不符，以本次修复为准。
>
> **App 1.8.0 最新改动（本节优先于下方历史记录）**：取消独立登录页，打开 App 直接进入底部“面板 / 设备 / 设置”，服务器地址、用户名和明文密码统一在“设置”中填写并保存；在控制面板点“管理实体”搜索/加入/移除实体，每台 HAOS 独立保存所选实体；所有实体默认无需在加载项、服务器或 App 写支持列表。控件自动匹配：灯/开关提供开关，灯支持 0–255 亮度滑块和 −/+（0 发 `light.turn_off`，其余发带 `brightness` 的 `light.turn_on`）；`number`/`input_number` 使用滑块并发送 `value`；`select`/`input_select` 使用下拉选项并发送 `option`；`button` 发 `press`，`scene`/`script` 发 `turn_on`；其他域只读展示。命令失败保留选择，重试复用同一 `request_id`。服务器 2.2.0 对三个带参动作做字段白名单校验，加载项 0.5.0 将收到的 `brightness`/`value`/`option` 转发给 HA Core；旧加载项仍可开关但不支持这些参数。本机 Python 34 个测试、Flutter 20 个测试通过，`flutter analyze` 无问题；GitHub Actions 服务器/加载项/Android 三个工作流均成功（run `52494818815`、`52494818804`、`52494818850`），已发布 [app-v1.8.0](https://github.com/thedongcc/ha-relay/releases/tag/app-v1.8.0)（APK 144,856,296 字节，SHA-256 `781db0db1a635461b7d7d9aeb0245b6ab34d6d4641411f04de6b13d8cb4e2b95`）。下方 1.7.0 及更早的描述均为历史记录。
>
> **本轮追加（UI 重设计 + HAOS 侧边栏面板 + 权限控制）**：Flutter 引入 `flex_color_scheme`（Material 3）并重设计登录页/同步卡片/标签页/控件卡片/实体列表；服务器监控台用 Tailwind CSS 4 本地编译 CSS（`/static/dashboard.css`，不依赖 CDN）重写；加载项启用 ingress 侧边栏管理面板（管理员可见），支持在线配置 `relay_url`、`device_name`、`read_only`（只读模式）、`allowed_domains`（允许的实体域）并立即热重载重连，通过 Supervisor API 持久化。
>
> **App 1.4.0 追加需求（同日）已实现**：实体分类、自定义开关/状态显示并与设备实体匹配、实体与设备搜索、本地 SQLite 记忆配置、移除单独的“快捷示例 · 一键开关灯”。
>
> **App 1.5.0 / 加载项 0.3.2 追加需求（同日）已实现**：登录信息完全记忆并自动登录、普通键盘输入优化、手动同步+本地缓存、去重轮询、HAOS 在线/离线指示、超长名称换行显示；加载项心跳超时检测重连、握手失败不再退出。加载项 0.3.2 修复 0.3.1 中无效的 `watchdog: true`（HA 要求该键为 URL 字符串，布尔值会使整个仓库加载失败、加载项搜不到）。
>
> **App 1.7.0 追加（2026-12-29）**：底部三界面（面板 / 设备 / 设置）、每台 HAOS 独立面板与本地存储、实体自动匹配开关或状态显示、设置层实体库、修复启动自动登录与 SQLite v3 迁移；普通明文键盘配置保持不变。`flutter analyze` 无问题、16 个 Flutter 测试通过；已发布 [app-v1.7.0](https://github.com/thedongcc/ha-relay/releases/tag/app-v1.7.0)。

## 1. 一句话结论

HA Relay 是一个**应用层中继**：Android App 通过账号密码登录自己的服务器；HAOS 加载项主动建立 WebSocket 长连接并自动注册，服务器按 `device_id` 把 App 的请求转发给对应 Home Assistant。它不是 frp 之类的通用隧道，也不要求 HAOS 有公网 IP。

## 2. 最新简化要求与完成状态

| 用户要求（2026-12-29） | 简化版实现 | 状态 |
|---|---|---|
| 输入框不要安全键盘 | App 连接页服务器地址、用户名、密码三个输入框全部 `obscureText: false`、`TextInputType.text`，普通明文输入，无显示/隐藏切换；密码也不再隐藏 | 已完成（真机键盘行为仍需实机确认） |
| 连接问题：地址格式受限制、token 必填、HTTPS 限制 | App `normalizeBaseUrl` 接受裸 `IP:端口`/域名并自动补 `http://`；也接受完整 `http(s)://`，误粘贴 `/ws/bridge` 会自动去掉；不再要求 token | 已完成 |
| 服务器没有 SSL 证书，能用 HTTP 就用 HTTP | Compose 直接映射 `${RELAY_PORT:-8080}:8080`；加载项允许任意主机使用 `ws://`；App 的 Android 网络安全配置允许全局明文 HTTP，Release 构建也不限制 HTTP | 已完成 |
| 不强制唯一用户 token | 移除用户 token、设备 token、管理员 token；改用账号密码登录，登录返回 30 天 HMAC 会话令牌 | 已完成 |
| 可以有账号密码 | 服务器 `.env` 配置 `RELAY_USERNAME` / `RELAY_PASSWORD`（默认 `admin` / `admin123`）；`POST /api/v1/login`；App 和网页监控台共用同一账号 | 已完成 |
| HAOS 端配置少、能访问全部设备、不写支持列表 | 加载项只保留 `relay_url`（必填）和 `device_name`（可选）；`device_id` 首次启动自动生成并存 `/data/device_id`；移除 `device_token`、`allowed_entities`；新增 `states.list` 一次返回全部实体；任意 `<域>.<服务>` 动作 | 已完成 |
| 服务器端极简 | 删除 bootstrap、权限表、白名单、管理员 token、Caddy；服务器只保留设备表和单账号登录；Compose 只有 relay 一个服务；部署脚本简化为复制 `.env.example` 为 `.env` 并打印地址/账号 | 已完成 |
| `relayUrl` 直接填服务器地址 | 加载项 `relay_url` 接受 `IP:端口`、域名、`http(s)://`、`ws(s)://`，自动推导 `ws(s)://.../ws/bridge`；App 服务器地址同理 | 已完成 |
| 整理项目进度、历史和需求文档 | 本文档 + README + 加载项 README/CHANGELOG 已同步更新 | 已完成 |

### 2.1 App 1.4.0 追加需求（2026-12-29 后续）

| 用户要求 | 实现 | 状态 |
|---|---|---|
| 显示的设备/实体数量太多，需要分类 | 新增“我的面板 / 全部实体”两个视图；面板支持用户自定义分类（新建、重命名、删除）并按分类筛选；全部实体默认不铺开全部内容，避免一次展示上百个实体 | 已完成 |
| 用户自动创建开关、状态显示等内容并和设备做匹配 | 在“全部实体”中搜索或选择设备后，点实体右侧“+”打开“添加控件”对话框，选择“开关”或“状态显示”、设置显示名称和所属分类，控件绑定 `device_id + entity_id`；开关控件在面板中直接发 `<域>.turn_on/off`，状态控件显示当前状态/单位 | 已完成 |
| 设备/实体需要搜索查找 | 面板顶部搜索框可搜索控件名、实体名称、`entity_id`、设备名；全部实体视图支持按设备筛选和按实体名称/`entity_id`/设备名搜索；控件同样可搜索、分类筛选 | 已完成 |
| 本地数据库记忆所有配置 | 新增 `AppStore` 抽象与 `SqliteAppStore`（`sqflite` + `path`）本地 SQLite：保存服务器地址、用户名、会话令牌（不保存密码）、分类、自定义控件、最近一次设备/实体缓存；重启自动恢复配置并尝试自动登录，会话失效会清除令牌并提示重新输入密码；退出登录清除令牌但保留地址与用户名 | 已完成 |
| 取消单独的快捷示例 | 移除“快捷示例 · 一键开关灯”卡片、`_quickDemoLight` 相关逻辑和测试，改为用户自己创建控件 | 已完成 |

### 2.2 App 1.5.0 / 加载项 0.3.1 追加需求（2026-12-29 后续）

| 用户要求 | 实现 | 状态 |
|---|---|---|
| 登录界面优化：不要每次都输入地址、密码，输入内容要有记忆 | `SavedConnection` 增加 `password` 字段，SQLite `connection` 表新增 `password` 列（数据库版本 1→2 自动迁移）；`connect` 成功后保存地址/用户名/密码/会话；启动时显示“正在自动登录…”不闪现表单，优先用保存的密码重新登录（失败再用会话令牌），成功后直接进入设备页；网络失败保留预填的全部字段（含密码）点一次即可重试；密码/会话 401 时清除失效凭据并提示；退出登录清除密码和令牌，只保留地址与用户名 | 已完成 |
| 所有输入仍弹安全键盘 | 三个输入框显式使用 `TextInputType.text`、`obscureText: false`、`autocorrect: true`、`enableSuggestions: true`（不再禁用联想/纠错，减少输入法误判为密码框）；密码标签改为“登录口令”；页面提示若系统输入法仍强制安全键盘，需在手机输入法设置里关闭“安全键盘/密码安全输入”。Flutter 无法覆盖手机系统自身的全局安全键盘开关 | 已优化（最终效果取决于手机系统/输入法设置） |
| 名称太长手机屏幕显示不全 | 重写控件卡片、实体行布局为 `Row` + `Expanded` + 多行 `Text(softWrap: true)`；控件标题不限制行数完整显示；设备名可换行；实体名完整显示，实体 ID/状态/设备名/在线状态最多 3 行；设备状态条横向滚动显示完整设备名；新增超长名称组件测试（无溢出） | 已完成 |
| 设备同步手动执行，同步完放本地，不用一直同步设备数 | 删除自动刷新定时器、前后台自动同步和自动刷新开关；进入设备页只读本地 SQLite 缓存（分类、控件、设备/实体快照、上次同步时间），不发起网络同步；顶部“同步”按钮或下拉刷新才调用 `listDevices` + 在线设备 `states.list`，完成后保存快照与上次同步时间；失败保留旧缓存并显示可重试横幅；新增 `meta` 表/“上次同步”时间显示 | 已完成 |
| 增加 HAOS 在不在线的指示效果 | 页面顶部新增 HAOS 设备状态条：每个设备一个胶囊，绿色圆点+“在线”或灰色圆点+“离线”，离线设备胶囊为灰底；每个自定义控件也显示所属 HAOS 的圆点/在线或离线文字，离线设备的开关自动禁用 | 已完成 |
| HAOS 加载项掉线没有自动重连 | 加载项 0.3.1：接收消息增加 `heartbeat_timeout_s`（默认 60 秒）超时，半开连接会被关闭并重连；心跳发送异常容错；`FatalBridgeError`（hello 拒绝/协议不匹配等）不再导致进程退出，而是记录错误后按指数退避持续重试。0.3.2 移除无效的 `watchdog: true`（HA 中该键要求 URL 字符串，布尔值导致仓库无法加载、加载项搜不到）；需要崩溃重启可在加载项页面打开 Watchdog 开关 | 已完成 |

### 2.3 UI 重设计 / 侧边栏 / 权限控制（2026-12-29 后续）

| 用户要求 | 实现 | 状态 |
|---|---|---|
| 问 UI 库 + 两边 UI 太丑 | **Flutter**：引入 `flex_color_scheme: 8.4.0`（`FlexThemeData.light(scheme: FlexScheme.shadBlue)` + 自定义输入框/卡片/按钮/对话框/底部弹层主题），重做登录页渐变背景与卡片、设备页渐变同步卡、自定义胶囊式“我的面板/全部实体”切换、分类/设备胶囊、带阴影的控件卡与实体卡、状态胶囊；保持所有交互与键值不变（31 个 Flutter 测试继续通过）。可选替代库：`shadcn_ui`、`forui`、`fluent_ui`（当前 Flutter 3.38.5 需使用旧版本，如 `shadcn_ui 0.39.13` / `forui 0.17.0`）。**服务器**：用 **Tailwind CSS 4**（`server/dashboard_src`，npm 构建到 `server/relay/static/dashboard.css`）重写监控台页面全部布局与样式；aiohttp 新增 `GET /static/dashboard.css`，CSP `style-src 'self' 'unsafe-inline'`；保留原有 JS 逻辑与全部元素 ID，离线可用（不引用 CDN）；卡片/统计/筛选/搜索/空状态/登录页全部重新设计 | 已完成 |
| HAOS 中让应用显示在侧边栏 | 加载项 `config.yaml` 启用 `ingress: true`、`ingress_port: 8099`、`panel_icon: mdi:home-lightning-bolt`、`panel_title: HA Relay`、`panel_admin: true`（仅管理员可见）；新增 `ingress.py`（标准库 ThreadingHTTPServer，后台线程）与自包含 `panel.html`（自动适配 ingress 前缀路径、深浅色模式），提供 `/api/status`、`/api/config` 接口；`__main__.py` 改为启动 `BridgeRuntime` + ingress 服务 | 已完成 |
| 权限控制、配置等内容 | 新增选项 `read_only`（默认 false：开启后禁止所有服务调用，只允许读取状态/实体）与 `allowed_domains`（可选逗号分隔域白名单，留空=全部；填写后 `states.list` 只返回这些域的实体，`state.get`/服务动作也做域校验，`homeassistant.*` 动作对允许域实体放行）；加载项 `bridge.py` 增加 `BridgeState` 记录连接状态/最近错误/实体数，`runtime.py` 实现配置校验、写入 `/data/options.json`、调用 `http://supervisor/addons/self/options` 持久化到 Supervisor、通过事件热重启中继连接（无需重启加载项）；侧边栏面板可查看状态并在线修改上述全部配置；`config.yaml` 增加 `hassio_api: true` | 已完成 |

## 3. 当前架构（简化版）

```text
Android App (Flutter 1.6.0)
  │  HTTP/HTTPS：只填服务器地址（裸 IP:端口 默认 http）+ 用户名 + 密码
  │  POST /api/v1/login → 会话令牌
  │  GET  /api/v1/devices
  │  POST /api/v1/devices/{device_id}/commands  (states.list / state.get / <域>.<服务>)
  ▼
中继服务器 (aiohttp 2.0.0，Docker，单容器)
  ├─ 校验账号密码 → HMAC 会话令牌（30 天，默认密码也可用）
  ├─ 设备每次 hello 自动注册/更新名称与最近在线时间（无设备 token）
  ├─ 无实体白名单；命令只做格式校验
  ├─ request_id 关联响应；超时、离线、短时幂等
  ├─ SQLite：只有 devices 表（device_id、name、last_seen_at）
  └─ / 与 /dashboard 网页监控台（同一账号登录）
                 ▲
                 │ WS/WSS 长连接（加载项主动连出，协议 v2）
                 │ hello: device_id + name；心跳；并发 request_id
HAOS 加载项 ha_relay_bridge 0.3.0
  ├─ 配置只有 relay_url + device_name
  ├─ 自动生成并持久化 device_id（/data/device_id）
  ├─ states.list → HA GET /api/states（裁剪常用属性）
  └─ <域>.<服务> → HA POST /api/services/<domain>/<service>
                 ▼
             Home Assistant
```

## 4. 各组件现状

### 4.1 中继服务器 `server/relay/`（2.1.0）

- 2.1.0：监控台改为 Tailwind CSS 4 构建样式；`app.py` 新增 `GET /static/dashboard.css` 静态样式路由（`relay/static/dashboard.css` 随镜像打包）；CSP 允许同源样式；`dashboard.html` 使用新 Tailwind 结构但保留原有全部 JS 逻辑/ID；新增 `server/dashboard_src/`（`input.css`、`package.json`，`npm run build` 生成压缩 CSS）。

- `POST /api/v1/login`：JSON `{username,password}`，常量时间比较；成功返回 `{ok, token, user}`；失败 `401 invalid_credentials`。
- 会话令牌：payload `{u, exp, n}` + HMAC-SHA256 签名，密钥由 `RELAY_USERNAME`/`RELAY_PASSWORD` 派生；修改密码后旧令牌失效，令牌无需落库。
- 路由：`GET /healthz`、`GET /`、`GET /dashboard`、`POST /api/v1/login`、`GET /api/v1/overview`、`GET /api/v1/devices`、`POST /api/v1/devices/{device_id}/commands`、`GET /ws/bridge`。
- 设备表取代原 `users/devices/permissions` 三表；旧数据库（`PRAGMA user_version < 2`）启动时自动重建为只有 `devices(device_id, name, last_seen_at)` 的新结构，旧 token/白名单/用户数据丢弃。
- 网关动作：`state.get`、`states.list`（不要 `entity_id`，返回 `{entities, count}`，上限 `RELAY_MAX_ENTITIES_PER_RESPONSE=2000`）、任意 `^[a-z][a-z0-9_]*\.[a-z][a-z0-9_]*$` 服务动作（需合法 `entity_id`，不再要求动作域与实体域一致）。
- 错误：未知设备 `404 device_not_found`；离线 `503 device_offline`；超时 `504 device_timeout`；设备执行失败 `502 device_error`；桥接响应格式错误 `502 bridge_protocol_error`；参数错误 `422`；幂等冲突 `409 request_in_progress`。
- 可靠性逻辑保持不变：心跳/超时、请求替换旧连接（关闭码 4001）、连接清理、短时幂等缓存。
- 移除了：bootstrap 种子、用户/权限表、token 哈希、`RELAY_ADMIN_TOKEN`、`RELAY_BOOTSTRAP_FILE`、白名单校验、动作域一致限制、固定动作集合。
- 测试：`server/tests` 共 24 个（`python -m unittest discover -s tests -v`），覆盖登录/鉴权、设备自动注册、states.list、任意服务动作、参数校验、未知/离线/超时、幂等、连接替换、心跳超时、hello 拒绝、旧库迁移、加载项单测/端到端、监控台页面与总览。

### 4.2 网页监控台 `server/relay/dashboard.html` + `static/dashboard.css`

- 2.1.0 视觉重设计：Tailwind CSS 4 + 自定义状态样式（`.sync-chip`、`.filter-button.is-active`、`.device-card.is-offline`、`.status-pill`、`.spinner` 等保留给 JS 动态切换），毛玻璃卡片、渐变背景、统计图标块、圆角面板、新登录页；样式本地打包，不依赖外网。
- 登录表单改为**用户名 + 密码**，先调用 `/api/v1/login` 获取会话令牌（保存在 `sessionStorage`），再调用 `/api/v1/overview`。
- 设备卡片不再显示“允许控制的实体”列表；保留总数/在线/离线/在线率/最近同步、设备名称与 ID、在线状态、最近心跳、已在线时长、搜索与筛选、每 5 秒刷新、退出登录。

### 4.3 HAOS 加载项 `ha_relay_bridge/`（0.4.0）

- 0.4.0：`config.yaml` 增加 ingress 侧边栏面板（`ingress: true`、`ingress_port: 8099`、`panel_icon`、`panel_title: HA Relay`、`panel_admin: true`）、`hassio_api: true`、新选项 `read_only: false` 与 `allowed_domains: ""`；包版本 `__init__.__version__ = "0.4.0"`。
- 新增 `ingress.py`：标准库 `ThreadingHTTPServer` 后台线程监听 8099，提供 `GET /`（自包含 `panel.html`）、`GET /api/status`、`GET /api/config`、`GET /api/health`、`POST /api/config`；兼容 ingress 前缀路径。
- 新增 `panel.html`：中继连接状态/设备 ID/最近错误/权限模式/实体数展示 + 表单编辑 `relay_url`、`device_name`、`read_only`、`allowed_domains`；保存后显示持久化结果并自动刷新状态；支持深色模式。
- 新增 `runtime.py`：`BridgeRuntime` 读取 `/data/options.json` 启动 `RelayBridge`；配置更新时校验（`load_settings_from_options`）、原子写入 options.json、用 `http://supervisor/addons/self/options`（Bearer `SUPERVISOR_TOKEN`）持久化到 Supervisor、通过 `asyncio.Event` 取消旧连接任务并按新配置立即重连；记录最近错误/重载错误。`__main__.py` 改用 `BridgeRuntime` + `IngressServer`（`RELAY_INGRESS_PORT` 可覆盖端口）。
- `config.py`：新增 `read_only` 布尔解析、`allowed_domains` 解析（逗号字符串/列表、去重、域名正则校验）、`load_settings_from_options` 供运行时校验复用。
- `bridge.py`：新增线程安全 `BridgeState` 并在连接/断开/异常/`states.list` 时更新，供侧边栏状态 API 读取；`_execute` 强制执行 `read_only`（拒绝所有服务调用，返回 `read_only`）与 `allowed_domains`（过滤 `states.list`，拒绝不允许域的 `state.get` 与服务动作，`homeassistant.*` 对允许域实体放行）。
- 测试：新增配置权限解析、只读/域白名单执行、Runtime 配置更新与校验、Ingress HTTP 面板与配置 API 测试（Python 测试共 32 个）。

- 自动重连增强：`BridgeSettings.heartbeat_timeout_s`（环境变量/选项 `HEARTBEAT_TIMEOUT_S`，默认 60 秒）；`_serve` 的 `ws.recv()` 使用 `asyncio.wait_for(timeout=heartbeat_timeout_s)`，超时抛 `ConnectionError` 触发重连；心跳发送循环捕获断线异常并退出；`run_forever` 对 `FatalBridgeError` 只记错误并继续退避重试，不再终止进程。版本号 `0.3.2`（修复 0.3.1 的无效 `watchdog: true` 配置，导致仓库校验失败），`CHANGELOG.md`/`README.md` 已更新。
- `config.yaml` 选项：`relay_url`（`str`）、`device_name`（`str?`）；无 token/白名单。
- `normalize_relay_url`：裸地址补 `ws://`，路径补 `/ws/bridge`；`http→ws`、`https→wss`；不再拒绝非本机明文 `ws://`。
- `device_id`：选项/环境变量可覆盖；否则在 `/data/device_id` 读取或生成 `ha_` + 8 位十六进制。
- `ha_client.py`：新增 `list_states()` 调用 `GET /api/states`，`_compact_state` 只保留 `friendly_name`、`unit_of_measurement`、`device_class`、`icon`、`brightness`、`rgb_color`、`color_temp_kelvin`、`current_position`、`percentage`、`temperature`、`hvac_action`、`media_title`；上限 2000 个实体；`call_service` 支持任意域/服务；补充 400 错误映射。
- `bridge.py`：协议版本 2；`hello` 只含 `device_id`、`name`；`states.list` 返回全部实体；`state.get` 读单个状态；其他 `<域>.<服务>` 先调用服务再读回状态；动作与 entity_id 只做格式校验。
- 文档：`ha_relay_bridge/README.md`、`CHANGELOG.md` 已更新到 0.3.0。

### 4.4 Android App `app/`（1.6.0+8）

- 1.6.0：引入 `flex_color_scheme: 8.4.0`，`_buildTheme` 使用 `FlexThemeData.light(scheme: FlexScheme.shadBlue, useMaterial3: true)` + 自定义输入框/卡片/按钮/对话框/底部弹层/提示条主题；登录页改为渐变背景 + 毛玻璃风白卡 + 渐变图标；设备页改为渐变背景、渐变同步卡（白色同步按钮）、自定义 AnimatedContainer 胶囊式标签切换（`_ViewTabButton`）、蓝底选中胶囊分类/设备、带阴影与渐变图标的控件卡片、卡片化实体行、在线设备胶囊绿点/灰点。功能、文案和测试键值保持不变。

- 登录记忆与自动登录：`SavedConnection` 持久化 `password` 与会话令牌，SQLite 数据库升级到版本 2（`connection.password` 列、`meta` 表）；`ConnectPage` 启动时先显示“正在自动登录…”加载页，加载已保存的连接并自动登录（优先用已保存密码重新登录，其次用令牌），成功后直接进入设备页；自动登录网络失败时保留预填的地址/用户名/密码于登录页，点一次按钮即可重试；401 时清除失效密码/令牌并提示；退出登录后仅保留地址与用户名。新增 `AppStore.loadLastSyncedAt/saveLastSyncedAt`（Memory 与 SQLite 均实现）。
- 移除自动刷新：删除 `autoRefreshInterval`、定时器、前后台生命周期自动同步以及自动刷新开关；`DevicesPage` 初始化只加载本地 `categories/controls/snapshot/lastSyncedAt`，不调用网络；新增 `_sync()` 手动同步（“同步”按钮/下拉刷新/失败横幅“重试”），成功后保存快照与上次同步时间；切换控件状态后也会更新本地快照。
- HAOS 在线指示：顶部 `device-status-bar` 横向展示每台 HAOS 的设备状态胶囊（绿点在线/灰点离线，含完整设备名）；控件卡片显示所属设备在线状态，离线设备开关禁用。
- 长名称布局：重写控件卡片与实体行，使用 `Row + Expanded + Column + softWrap`，控件标题完整换行、实体名称完整显示、辅助信息最多三行；设备状态胶囊可横向滚动显示完整名称。
- 输入框：三个输入框均为 `TextInputType.text`、`obscureText: false`、`autocorrect: true`、`enableSuggestions: true`；密码标签改为“登录口令”；页脚版本 `1.5.0`；页面提示系统输入法安全键盘需在系统设置关闭。
- 版本：`pubspec.yaml` 为 `1.5.0+7`。测试：`flutter analyze` 无问题，`flutter test` 共 31 个通过。 

- 连接页：服务器地址（可直接 `IP:端口`，默认 `http`，提示文案说明无需 SSL）、用户名（默认 `admin`）、密码；全部普通明文键盘；页面说明密码不落盘。移除 Release 构建限制 HTTP 的逻辑。
- 登录流程：`RelayApiClient.login()` → 保存服务器地址、用户名、会话令牌到本地 SQLite → `listDevices()` 进入设备页；下次启动读取保存的连接并尝试自动登录，`401` 时清除令牌并提示重新输入密码。
- `RelayApiClient.normalizeBaseUrl`：无 `://` 自动补 `http://`；去掉末尾 `/` 和误粘贴的 `/ws/bridge`；仍拒绝空地址、非 http/https、查询参数/片段。
- 新增 `listEntities(deviceId)`：发送 `{"request_id","action":"states.list"}`，解析 `data.entities`。
- `RelayDevice` 移除 `allowedEntities`；设备页对每个**在线**设备调用一次 `states.list` 获取全部实体并缓存状态。
- **本地存储**：`app/lib/store.dart` 定义 `AppStore`、`ControlKind`、`SavedConnection`、`ControlCategory`、`CustomControl`、`CachedSnapshot` 及测试用 `MemoryAppStore`；`app/lib/sqlite_store.dart` 实现 `SqliteAppStore`（SQLite 表：`connection`、`categories`、`controls`、`cache_devices`、`cache_entities`）。依赖新增 `sqflite`、`path`。
- **新的设备页**：
  - 顶部：同步概览（在线设备数、最近同步、自动刷新开关）、搜索框（控件/实体名称、`entity_id`、设备名）、“我的面板 / 全部实体”切换、刷新按钮、退出登录按钮。
  - 我的面板：分类筛选 chips（全部/各分类）、“管理分类”底部弹窗（新建、重命名、删除；删除分类会把关联控件变为未分类）；自定义控件卡片：开关类型显示 Switch 并发送动作，状态类型显示状态胶囊（如 `24.5°C`），均可编辑显示名、类型、分类，可删除。
  - 全部实体：默认只显示“共 N 台设备、M 个实体”提示，不铺开列表；可按设备筛选或输入关键词搜索；实体行右侧“+”/编辑按钮打开添加/编辑控件对话框（显示名称、开关/状态显示类型、分类）。
  - 移除“快捷示例 · 一键开关灯”卡片及 `_quickDemoLight` 逻辑。
- 自动刷新、暂停/恢复、前后台生命周期、请求超时重试、刷新失败保留旧状态均保留并适配新数据来源；设备离线时对应开关控件禁用。
- Android 网络安全配置（main 与 debug）均允许全局明文 HTTP，Manifest 增加 `android:usesCleartextTraffic="true"`。
- 版本：`pubspec.yaml` 为 `1.4.0+6`。测试：`flutter analyze` 无问题，`flutter test` 共 27 个通过。

### 4.5 部署与 CI

- `docker-compose.yml`：只有 `relay` 一个服务；`ports: "${RELAY_PORT:-8080}:8080"`；环境变量 `RELAY_USERNAME`、`RELAY_PASSWORD`、超时参数；不再挂载 bootstrap，不再含 Caddy。
- `.env.example`：只有账号、端口、镜像 tag 与可选超时参数。
- `scripts/setup-server.sh`：无交互问题；复制 `.env.example` 为 `.env`（600），读取并打印服务器地址、账号密码、加载项应填的 `relay_url`，然后调用 `update-server.sh`（支持 `--no-start`）。
- `scripts/update-server.sh`：保留 git pull、镜像拉取、健康检查与失败回滚；结束文案改为 HTTP 地址提示。
- `scripts/reset-server.sh`：清空 relay 容器、`relay_data` 卷、`.env`，再重新运行 setup；不再涉及 bootstrap/Caddy 卷。
- 删除 `deploy/Caddyfile`、`deploy/bootstrap.example.json`、`server/demo/bootstrap.json`。
- `server/demo/sim_ha.py`：升级为协议 v2（`--url http://127.0.0.1:8080`，`--name`，不再需要 token/白名单），支持 `states.list` 与通用 `turn_on/turn_off`。
- `.github/workflows/build-server.yml`：冒烟测试改为 `RELAY_USERNAME/RELAY_PASSWORD` 启动 → `/api/v1/login` → 带 Bearer 调用 `/api/v1/overview`。
- `.github/workflows/build-app.yml`：发布说明更新为自动登录、手动同步、在线指示、长名称换行、自定义面板/搜索/本地数据库；版本号由 `pubspec.yaml` 的 `1.5.0` 自动生成 `app-v1.5.0`。
- `.github/workflows/build-addon.yml`：无需改动；`config.yaml` 版本升到 `0.3.1` 后自动构建发布。

## 5. 历史时间线（保留）

| 日期 | 阶段 | 结果 |
|---|---|---|
| 2026-12-28 上午 | 讨论 frp/隧穿 vs 应用层中继；搭建最初 Demo | aiohttp 中继、SQLite、Flutter App、加载项、模拟设备、测试与本地 APK |
| 2026-12-28 下午 | GitHub 安装与 HAOS 内更新、网页监控、一键开关灯 | 公共仓库、监控台、镜像/APK 工作流、首次 APK 发布 |
| 2026-12-28 下午至傍晚 | Ubuntu 24.04 部署简化 | GHCR 服务器镜像、Compose、Caddy TLS、bootstrap、安装/更新/重置脚本 |
| 2026-12-28 傍晚 | 配置出错、relay 不健康、bootstrap 权限拒绝 | 重置脚本、bootstrap 属主修复、更新失败回滚 |
| 2026-12-28 傍晚 | App 安全键盘、超时过短 | v1.1.1：token 明文输入、超时 30 秒、固定签名发布 |
| 2026-12-29 上午 | 继续开发 App | v1.2.0：自动刷新、同步概览、暂停开关、前后台处理；19 个 Flutter 测试 |
| 2026-12-29 上午 | 总结文档 | `docs/project-summary.md` 记录进度与待办 |
| 2026-12-29 | 实施大简化 | 服务器 2.0.0、加载项 0.3.0、App 1.3.0+5；移除 token/白名单/bootstrap/Caddy，新增账号密码、自动注册、全部实体、HTTP 直连；24 Python 测试 + 22 Flutter 测试通过；CI 三项成功，发布 `app-v1.3.0` |
| 2026-12-29 | App 面板增强 | App 1.4.0+6：自定义分类、自定义开关/状态显示并匹配实体、实体/设备搜索、本地 SQLite 持久化、自动登录、移除快捷示例；27 个 Flutter 测试通过；CI run 52441938578 发布 `app-v1.4.0` |
| 2026-12-29 | 登录/同步/指示优化 + 加载项重连 | App 1.5.0+7：登录信息（含密码）本地记忆与自动登录、手动同步+本地缓存、移除轮询、HAOS 在线指示、长名称换行、普通文本输入优化；加载项 0.3.1：心跳超时重连、握手拒绝重试；0.3.2 修复无效 watchdog 配置；26/27 Python + 31 Flutter 测试通过 |
| 2026-12-29 | UI 重设计 + HAOS 侧边栏与权限 | App 1.6.0+8（flex_color_scheme 重设计）；服务器 2.1.0（Tailwind CSS 4 监控台）；加载项 0.4.0（ingress 侧边栏面板、read_only/allowed_domains 权限、在线修改配置热重载、Supervisor 持久化）；Python 32 测试 + Flutter 31 测试通过 |
| 2026-12-29 | App 1.7.0：底部三界面、每台 HAOS 独立面板、自动匹配控件、隐藏“全部实体”到设置/实体库 | `1.7.0+9`；Flutter 16 个测试通过；Android run 52484536260 发布 `app-v1.7.0` |

## 6. 已验证与未验证

### 6.1 本机已验证

- `cd server && python -m unittest discover -s tests -v` → 32 个通过（含新增配置权限解析、只读/域白名单执行、Runtime 选项校验与更新、Ingress 面板与配置 API、监控台 CSS 路由测试）。
- `cd app && flutter analyze` → 无问题；`flutter test` → 31 个通过（覆盖登录密码/会话保存与自动登录、预填重试、手动同步与缓存、同步失败保留缓存、在线/离线指示、长名称换行等；SQLite 原生插件在真机/模拟器上运行，widget 测试使用内存实现的内存数据库接口，不直接测原生 sqflite）。
- 服务器测试包含真实加载项代码对假 HA API 的端到端测试（登录、自动注册、`states.list` 全部实体、灯/开关/风扇/homeassistant 服务调用、并发请求）。
- 2026-12-29 推送简化版到 `main` 后的 GitHub Actions（提交 `bfb64bd`）三项全部成功：
  - 服务器镜像 run [52435194109](https://github.com/thedongcc/ha-relay/actions/runs/52435194109)（测试 + 构建推送 `2.0.0`/`latest` + 容器登录与 overview 冒烟）。
  - 加载项镜像 run [52435194197](https://github.com/thedongcc/ha-relay/actions/runs/52435194197)（`0.3.0` 多架构）。
  - Android run [52435194111](https://github.com/thedongcc/ha-relay/actions/runs/52435194111)，发布 [app-v1.3.0](https://github.com/thedongcc/ha-relay/releases/tag/app-v1.3.0)，APK 143,430,714 字节，SHA-256 `2ae5f504217af509ca2d252bc0bfd80370fbdd8b83ac9eee4d13bfab35a9c72a`。
- App 1.4.0（提交 `5da04dd`，2026-12-29）Android run [52441938578](https://github.com/thedongcc/ha-relay/actions/runs/52441938578) 成功，发布 [app-v1.4.0](https://github.com/thedongcc/ha-relay/releases/tag/app-v1.4.0)，APK 143,701,224 字节，SHA-256 `8f20a7de1a127a0b8bca637398e60c2bd487a810767c28982c496677bf062656`。
- App 1.5.0 / 加载项 0.3.1（提交 `8dde993`，2026-12-29）三项工作流全部成功：
  - Android run [52444887901](https://github.com/thedongcc/ha-relay/actions/runs/52444887901)，发布 [app-v1.5.0](https://github.com/thedongcc/ha-relay/releases/tag/app-v1.5.0)（最新 Release），APK 143,705,320 字节，SHA-256 `76ec4403affb879378b0987bda0444b8e0a469aea5429990be445b0a9d2a2ab7`。
  - 加载项 run [52444887898](https://github.com/thedongcc/ha-relay/actions/runs/52444887898)，发布 `ha-relay-bridge:0.3.1` 多架构镜像。
  - 服务器 run [52444887876](https://github.com/thedongcc/ha-relay/actions/runs/52444887876) 测试/镜像/冒烟成功。
- 加载项 0.3.2（提交 `5fc7cce`，2026-12-29）：移除导致 HA 仓库加载失败的 `watchdog: true` 并新增清单回归测试；加载项 run [52453752932](https://github.com/thedongcc/ha-relay/actions/runs/52453752932) 成功发布 `0.3.2` 镜像，服务器 run [52453752900](https://github.com/thedongcc/ha-relay/actions/runs/52453752900)（27 个 Python 测试）成功。
- UI 重设计 + 加载项 0.4.0（提交 `fe3bf39`，2026-12-29）三项工作流全部成功：
  - Android run [52457755977](https://github.com/thedongcc/ha-relay/actions/runs/52457755977)，发布 [app-v1.6.0](https://github.com/thedongcc/ha-relay/releases/tag/app-v1.6.0)（最新 Release），APK 144,856,296 字节，SHA-256 `96d13174dfb3bfd6e88c1961962a5052041a426d1b4fbc88e5b181c6889c5c72`。
  - 加载项 run [52457755997](https://github.com/thedongcc/ha-relay/actions/runs/52457755997)，发布 `ha-relay-bridge:0.4.0` 多架构镜像。
  - 服务器 run [52457755802](https://github.com/thedongcc/ha-relay/actions/runs/52457755802)，32 个 Python 测试通过并发布 `ha-relay:2.1.0`。
- App 1.7.0（提交 `32111a9` / 远端 `be434e8`，2026-12-29）Android run [52484536260](https://github.com/thedongcc/ha-relay/actions/runs/52484536260) 成功，发布 [app-v1.7.0](https://github.com/thedongcc/ha-relay/releases/tag/app-v1.7.0)，APK 144,844,008 字节，SHA-256 `e2b7312b088d8276dc54b29ee7fb7586da1d6749ab3f581bcd5499aeb016ce56`；本机 `aapt2` 校验 `versionName=1.7.0`/`versionCode=9`，`apksigner` 校验通过，固定更新证书 SHA-256 `46332462b629d5bc119a876f81c6b566a605349ecb99f858444434df22ef99cb`。
- App 1.8.0（本地提交 `cc22394` / 远端 `0af2951`，2026-12-29）：Python 34 个、Flutter 20 个测试通过，服务器/加载项/Android 三个工作流成功，发布 [app-v1.8.0](https://github.com/thedongcc/ha-relay/releases/tag/app-v1.8.0)，APK SHA-256 `781db0db1a635461b7d7d9aeb0245b6ab34d6d4641411f04de6b13d8cb4e2b95`。
- App 1.8.1（本地提交 `68ef84e` / 远端 `c08d471`，2026-12-29）：修复长名称截断后 `flutter analyze` 无问题、21 个 Flutter 测试通过；Android run [52497375873](https://github.com/thedongcc/ha-relay/actions/runs/52497375873) 成功并发布 [app-v1.8.1](https://github.com/thedongcc/ha-relay/releases/tag/app-v1.8.1)。本机复验 APK 大小 144,856,296 字节、SHA-256 `b166b99bd18fcb48aebbf7a4e0c6c9536c0e1700d0056b3c7da770f2c8b8f629`、`versionName=1.8.1`/`versionCode=11`，固定更新证书 SHA-256 不变。

### 6.2 尚未验证（需要现场环境）

- 真实 Ubuntu 24.04 + Docker Compose 部署、端口放行、HTTP 访问。
- 真实 HAOS 中加载项仓库安装/更新、0.3.0 配置页、`/data/device_id` 持久化、Supervisor API 读取全部实体与调用服务。
- 真实 Android 手机上普通明文输入法是否完全不弹安全键盘、HTTP 明文连接局域网服务器、全部实体列表/开关操作、自动刷新与重连。
- 真实 Home Assistant 全部实体列表的响应大小与耗时（目前实体上限 2000、属性做裁剪、中继 WebSocket 帧上限 8MB）。

## 7. 已知限制与后续建议

1. **HTTP 明文**：默认全链路明文，账号密码和指令可被嗅探；仅建议局域网/测试使用，公网请自行加 HTTPS 反向代理。
2. **单账号、无权限隔离**：所有登录用户看到同一批设备和全部实体；如后续需要多用户，可在设备表之外增加按用户授权。
3. **设备无身份校验**：任何知道服务器地址的人都可以用某个 `device_id` 冒充设备并替换原连接；如后续加强，可加简单的配对码/可选共享密钥。
4. **任意服务动作**：登录用户可调用加载项可访问的任意 HA 服务；如只需家庭控制，可在后续版本增加可配置的动作域限制。
5. **App 本地存储**：已在本地 SQLite 保存服务器地址、用户名、**密码**、会话令牌、分类、控件和缓存，下次自动登录。密码与令牌以明文存在于应用私有数据库，root 设备或备份可能读取；退出登录会清除密码和令牌。`sqflite` 原生数据库迁移（v1→v2 增加 password 列和 meta 表）需在真实手机首次升级后确认。
6. **未实现**：状态推送/订阅、离线队列、带参数的复杂服务（调光、温控模式等，自定义开关目前只发 `turn_on/off`）、控件拖拽排序、多中继实例。
7. **旧版本兼容**：服务器 2.0.0 只接受协议 v2 加载项，旧版 0.2.0 加载项会在握手时被拒绝（`unsupported_protocol`）；请先更新加载项和 App。

## 8. 相关文档

- [README](../README.md)：简化版安装、部署、接口与使用说明。
- [方案与实施路线](solution.md)：初版设计与路线（顶部已标注已被简化版取代的部分）。
- [网页监控台截图](images/dashboard.png)。
- [最新 Release](https://github.com/thedongcc/ha-relay/releases/latest)。
- [服务器镜像工作流](../.github/workflows/build-server.yml)、[加载项工作流](../.github/workflows/build-addon.yml)、[Android 发布工作流](../.github/workflows/build-app.yml)。
