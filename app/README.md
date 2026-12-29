# HA Relay Flutter App

这是 HA Relay 的 Android / Flutter 客户端。登录只需要**服务器地址 + 用户名 + 密码**：
服务器地址可直接填 `192.168.1.10:8080` 这类 `IP:端口` 或域名（默认使用 `http://`）。

```bash
flutter pub get
flutter run
# 或指定默认服务器地址
flutter run --dart-define=RELAY_BASE_URL=192.168.1.10:8080
```

部署步骤、默认账号、测试说明和验证记录见仓库根目录的 [README](../README.md)。
已构建的调试 APK 发布在 [GitHub Releases](https://github.com/thedongcc/ha-relay/releases/latest)。
