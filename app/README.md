# HA Relay Flutter App

这是 HA Relay 的 Android / Flutter 客户端。登录只需要**服务器地址 + 用户名 + 密码**：
服务器地址可直接填 `192.168.1.10:8080` 这类 `IP:端口` 或域名（默认使用 `http://`）。

主要功能：

- **我的面板**：自建分类（客厅/卧室等），把实体添加为“开关”或“状态显示”并设置显示名称；可按分类筛选和搜索。
- **全部实体**：默认不铺开全部实体，可按设备筛选，或搜索实体名称、`entity_id`、设备名，再添加到面板。
- **本地数据库（SQLite / sqflite）**：保存服务器地址、用户名、登录会话、分类、控件以及设备/实体缓存，重启后自动恢复配置并尝试自动登录。
- 自动刷新、离线/超时重试提示；已移除单独的“快捷示例 · 一键开关灯”卡片。

```bash
flutter pub get
flutter run
# 或指定默认服务器地址
flutter run --dart-define=RELAY_BASE_URL=192.168.1.10:8080
```

部署步骤、默认账号、测试说明和验证记录见仓库根目录的 [README](../README.md)。
已构建的调试 APK 发布在 [GitHub Releases](https://github.com/thedongcc/ha-relay/releases/latest)。
