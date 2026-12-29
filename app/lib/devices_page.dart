import 'dart:async';

import 'package:flutter/material.dart';

import 'models.dart';
import 'relay_api.dart';

/// Entity domains that expose simple turn_on / turn_off services in the UI.
const Set<String> kToggleDomains = {
  'light',
  'switch',
  'fan',
  'input_boolean',
};

class DevicesPage extends StatefulWidget {
  const DevicesPage({
    super.key,
    required this.api,
    required this.initialListing,
    this.autoRefreshInterval = defaultAutoRefreshInterval,
  });

  static const Duration defaultAutoRefreshInterval = Duration(seconds: 10);

  final RelayApiClient api;
  final DeviceListing initialListing;
  /// Set to null to disable polling (for example in widget tests).
  final Duration? autoRefreshInterval;

  @override
  State<DevicesPage> createState() => _DevicesPageState();
}

class _FailedCommand {
  const _FailedCommand({
    required this.deviceId,
    required this.action,
    required this.entityId,
    required this.requestId,
    required this.message,
  });

  final String deviceId;
  final String action;
  final String entityId;
  final String requestId;
  final String message;
}

class _DevicesPageState extends State<DevicesPage> with WidgetsBindingObserver {
  late RelayUser _user;
  late List<RelayDevice> _devices;
  final Map<String, EntityState> _states = {};
  final Map<String, List<String>> _entityIds = {};
  final Set<String> _loadedDevices = {};
  final Set<String> _busyEntities = {};
  final Set<String> _loadingEntities = {};
  Timer? _autoRefreshTimer;
  DateTime? _lastSyncedAt;
  bool _refreshing = false;
  bool _autoRefreshEnabled = true;
  bool _paused = false;
  String? _listError;
  _FailedCommand? _lastFailed;

  RelayApiClient get _api => widget.api;

  String _stateKey(String deviceId, String entityId) => '$deviceId|$entityId';

  bool get _autoRefreshAvailable {
    final interval = widget.autoRefreshInterval;
    return interval != null && interval > Duration.zero;
  }

  int get _onlineDeviceCount => _devices.where((device) => device.online).length;

  String _clockLabel(DateTime time) {
    String twoDigits(int value) => value.toString().padLeft(2, '0');
    return '${twoDigits(time.hour)}:${twoDigits(time.minute)}:${twoDigits(time.second)}';
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _user = widget.initialListing.user;
    _devices = widget.initialListing.devices;
    _scheduleAutoRefreshTimer();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(_loadInitialStates());
      }
    });
  }

  @override
  void dispose() {
    _autoRefreshTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final paused = state != AppLifecycleState.resumed;
    if (paused == _paused) {
      return;
    }
    _paused = paused;
    if (paused) {
      _autoRefreshTimer?.cancel();
      _autoRefreshTimer = null;
    } else if (_autoRefreshEnabled) {
      _scheduleAutoRefreshTimer();
      unawaited(_refresh(automatic: true));
    }
  }

  void _scheduleAutoRefreshTimer() {
    _autoRefreshTimer?.cancel();
    _autoRefreshTimer = null;
    final interval = widget.autoRefreshInterval;
    if (!_autoRefreshEnabled ||
        _paused ||
        interval == null ||
        interval <= Duration.zero) {
      return;
    }
    _autoRefreshTimer = Timer.periodic(interval, (_) {
      if (mounted) {
        unawaited(_refresh(automatic: true));
      }
    });
  }

  void _toggleAutoRefresh(bool enabled) {
    if (!_autoRefreshAvailable) {
      return;
    }
    setState(() => _autoRefreshEnabled = enabled);
    if (enabled) {
      _scheduleAutoRefreshTimer();
      if (!_paused) {
        unawaited(_refresh(automatic: true));
      }
    } else {
      _autoRefreshTimer?.cancel();
      _autoRefreshTimer = null;
    }
  }

  Future<void> _loadInitialStates() async {
    await _loadAllStates();
    if (mounted) {
      setState(() => _lastSyncedAt = DateTime.now());
    }
  }

  Future<void> _refresh({bool automatic = false}) async {
    if (_refreshing) {
      return;
    }
    setState(() {
      _refreshing = true;
      if (!automatic) {
        _listError = null;
      }
    });
    try {
      final listing = await _api.listDevices();
      if (!mounted) {
        return;
      }
      setState(() {
        _user = listing.user;
        _devices = listing.devices;
        _listError = null;
        if (!automatic) {
          _lastFailed = null;
        }
      });
      await _loadAllStates(silent: automatic);
      if (mounted) {
        setState(() => _lastSyncedAt = DateTime.now());
      }
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _listError = _describe(error);
      });
    } finally {
      if (mounted) {
        setState(() => _refreshing = false);
      }
    }
  }

  Future<void> _loadAllStates({bool silent = false}) async {
    for (final device in _devices) {
      if (!device.online) {
        continue;
      }
      try {
        final entities = await _api.listEntities(device.deviceId);
        if (!mounted) {
          return;
        }
        setState(() {
          _loadedDevices.add(device.deviceId);
          _entityIds[device.deviceId] = entities
              .map((entity) => entity.entityId)
              .toList(growable: false);
          for (final entity in entities) {
            _states[_stateKey(device.deviceId, entity.entityId)] = entity;
          }
        });
      } catch (error) {
        _handleFailure(error, deviceId: device.deviceId, quiet: silent);
      }
    }
  }

  Future<void> _loadState(
    String deviceId,
    String entityId, {
    bool quiet = false,
  }) async {
    final key = _stateKey(deviceId, entityId);
    if (_loadingEntities.contains(key) || _busyEntities.contains(key)) {
      return;
    }
    setState(() => _loadingEntities.add(key));
    try {
      final state = await _api.execute(
        deviceId: deviceId,
        action: 'state.get',
        entityId: entityId,
      );
      if (!mounted) {
        return;
      }
      setState(() => _states[key] = state);
    } catch (error) {
      _handleFailure(
        error,
        deviceId: deviceId,
        entityId: entityId,
        quiet: quiet,
      );
    } finally {
      if (mounted) {
        setState(() => _loadingEntities.remove(key));
      }
    }
  }

  Future<void> _toggle(RelayDevice device, String entityId, bool turnOn) async {
    final domain = entityId.split('.').first;
    if (!kToggleDomains.contains(domain)) {
      return;
    }
    final action = '$domain.${turnOn ? 'turn_on' : 'turn_off'}';
    await _sendAction(
      deviceId: device.deviceId,
      entityId: entityId,
      action: action,
      requestId: generateRequestId(),
    );
  }

  Future<void> _retryFailed() async {
    final failed = _lastFailed;
    if (failed == null) {
      return;
    }
    await _sendAction(
      deviceId: failed.deviceId,
      entityId: failed.entityId,
      action: failed.action,
      requestId: failed.requestId,
      isRetry: true,
    );
  }

  Future<void> _sendAction({
    required String deviceId,
    required String entityId,
    required String action,
    required String requestId,
    bool isRetry = false,
  }) async {
    final key = _stateKey(deviceId, entityId);
    if (_busyEntities.contains(key) || _loadingEntities.contains(key)) {
      return;
    }
    setState(() {
      _busyEntities.add(key);
      if (!isRetry) {
        _lastFailed = null;
      }
    });
    try {
      final state = await _api.execute(
        deviceId: deviceId,
        action: action,
        entityId: entityId,
        requestId: requestId,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _states[key] = state;
        _lastFailed = null;
      });
    } catch (error) {
      _handleFailure(
        error,
        deviceId: deviceId,
        entityId: entityId,
        action: action,
        requestId: requestId,
      );
    } finally {
      if (mounted) {
        setState(() => _busyEntities.remove(key));
      }
    }
  }

  void _handleFailure(
    Object error, {
    String? deviceId,
    String? entityId,
    String? action,
    String? requestId,
    bool quiet = false,
  }) {
    if (!mounted) {
      return;
    }
    final code = error is RelayApiException ? error.code : 'unknown_error';
    final message = error is RelayApiException
        ? error.message
        : error is FormatException
        ? error.message
        : error.toString();
    final canRetry =
        error is RelayApiException &&
        error.isRetryable &&
        deviceId != null &&
        entityId != null &&
        action != null &&
        requestId != null;
    setState(() {
      if (code == 'device_offline' && deviceId != null) {
        _devices = [
          for (final device in _devices)
            if (device.deviceId == deviceId)
              device.copyWith(online: false)
            else
              device,
        ];
      }
      if (canRetry) {
        _lastFailed = _FailedCommand(
          deviceId: deviceId,
          action: action,
          entityId: entityId,
          requestId: requestId,
          message: message,
        );
      }
      if (quiet) {
        _listError = message;
      }
    });
    if (!quiet) {
      _showSnack(code == 'unknown_error' ? message : '$message（$code）');
    }
  }

  String _describe(Object error) {
    if (error is RelayApiException) {
      return '${error.message}（${error.code}）';
    }
    if (error is FormatException) {
      return error.message;
    }
    return error.toString();
  }

  void _showSnack(String message) {
    if (!mounted) {
      return;
    }
    final messenger = ScaffoldMessenger.of(context);
    messenger.clearSnackBars();
    messenger.showSnackBar(
      SnackBar(
        content: Text(message),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 4),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        backgroundColor: const Color(0xFFF4F7FB),
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        titleSpacing: 20,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'HA Relay',
              style: TextStyle(
                fontSize: 21,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.3,
                color: Color(0xFF10233F),
              ),
            ),
            const SizedBox(height: 2),
            Text(
              '${_user.displayName} · ${_devices.length} 台设备',
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: Color(0xFF64748B),
              ),
            ),
          ],
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: IconButton(
              key: const Key('refresh-list-button'),
              tooltip: '刷新设备',
              onPressed: _refreshing ? null : _refresh,
              icon: _refreshing
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2.2),
                    )
                  : const Icon(Icons.sync_rounded),
            ),
          ),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(3),
          child: _refreshing
              ? const LinearProgressIndicator(minHeight: 2.5)
              : const SizedBox(height: 2.5),
        ),
      ),
      body: RefreshIndicator(onRefresh: () => _refresh(), child: _buildBody()),
    );
  }

  Widget _buildBody() {
    if (_devices.isEmpty) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(28, 72, 28, 28),
        children: [
          if (_listError != null) ...[
            _buildListErrorBanner(),
            const SizedBox(height: 16),
          ],
          Center(
            child: Container(
              width: 84,
              height: 84,
              decoration: BoxDecoration(
                color: const Color(0xFFE8EFF9),
                borderRadius: BorderRadius.circular(26),
              ),
              child: const Icon(
                Icons.devices_other_rounded,
                size: 40,
                color: Color(0xFF64748B),
              ),
            ),
          ),
          const SizedBox(height: 20),
          Text(
            '还没有可访问的设备',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w700,
              color: const Color(0xFF10233F),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            '请确认 HAOS 中的 HA Relay Bridge 加载项已填写本服务器地址并启动；加载项连接后会自动出现在这里，然后下拉刷新。',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: const Color(0xFF64748B),
              height: 1.6,
            ),
          ),
        ],
      );
    }

    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
      children: [
        if (_listError != null) ...[
          _buildListErrorBanner(),
          const SizedBox(height: 10),
        ],
        if (_lastFailed != null) ...[
          _buildRetryBanner(_lastFailed!),
          const SizedBox(height: 10),
        ],
        _buildSyncSummary(),
        const SizedBox(height: 12),
        if (_quickDemoLight != null) ...[
          _buildQuickDemo(_quickDemoLight!),
          const SizedBox(height: 12),
        ],
        for (final device in _devices) ...[
          _buildDeviceCard(device),
          const SizedBox(height: 12),
        ],
      ],
    );
  }

  /// First online device with a light entity, used by the one-tap example.
  ({RelayDevice device, String entityId})? get _quickDemoLight {
    for (final device in _devices) {
      if (!device.online) {
        continue;
      }
      for (final entityId in _entityIds[device.deviceId] ?? const <String>[]) {
        if (entityId.startsWith('light.')) {
          return (device: device, entityId: entityId);
        }
      }
    }
    return null;
  }

  Widget _buildSyncSummary() {
    final interval = widget.autoRefreshInterval;
    final available = _autoRefreshAvailable;
    final enabled = available && _autoRefreshEnabled;
    final syncedAt = _lastSyncedAt;
    final syncLabel = _refreshing
        ? '正在同步设备状态…'
        : syncedAt == null
        ? '等待首次同步…'
        : '最近同步 ${_clockLabel(syncedAt)}';
    final autoLabel = !available
        ? '自动刷新未启用'
        : !_autoRefreshEnabled
        ? '自动刷新已暂停'
        : '每 ${interval!.inSeconds} 秒自动刷新';

    return Container(
      key: const Key('sync-summary-card'),
      padding: const EdgeInsets.fromLTRB(14, 12, 6, 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: const Color(0xFFE3E9F1)),
      ),
      child: Row(
        children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              color: const Color(0xFFEAF2FF),
              borderRadius: BorderRadius.circular(13),
            ),
            child: Icon(
              _refreshing ? Icons.sync_rounded : Icons.cloud_done_outlined,
              color: const Color(0xFF2563EB),
              size: 22,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '在线设备 $_onlineDeviceCount / ${_devices.length}',
                  key: const Key('online-device-summary'),
                  style: const TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w800,
                    color: Color(0xFF10233F),
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  syncLabel,
                  key: const Key('last-sync-label'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: Color(0xFF475569),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  autoLabel,
                  key: const Key('auto-refresh-label'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 11,
                    color: Color(0xFF7C8BA1),
                  ),
                ),
              ],
            ),
          ),
          Switch(
            key: const Key('auto-refresh-switch'),
            value: enabled,
            onChanged: available ? _toggleAutoRefresh : null,
          ),
        ],
      ),
    );
  }

  Widget _buildQuickDemo(({RelayDevice device, String entityId}) target) {
    final device = target.device;
    final entityId = target.entityId;
    final key = _stateKey(device.deviceId, entityId);
    final state = _states[key];
    final busy = _busyEntities.contains(key);
    final loading = _loadingEntities.contains(key);
    final isOn = state?.isOn ?? false;
    final ready = state != null && !busy && !loading;
    final lightName =
        state?.friendlyName ??
        entityId.split('.').last.replaceAll('_', ' ');
    final stateLabel = busy
        ? '发送中…'
        : loading || state == null
        ? '读取中…'
        : isOn
        ? '已开启'
        : '已关闭';
    final buttonLabel = busy
        ? '正在发送指令…'
        : loading || state == null
        ? '正在读取示例灯…'
        : isOn
        ? '一键关灯'
        : '一键开灯';

    return Container(
      key: const Key('quick-demo-card'),
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 17),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(22),
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF102A4C), Color(0xFF1D4ED8)],
        ),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF1D4ED8).withValues(alpha: 0.22),
            blurRadius: 24,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: const Color(0x29FFFFFF),
                  borderRadius: BorderRadius.circular(11),
                ),
                child: const Icon(
                  Icons.lightbulb_rounded,
                  size: 20,
                  color: Color(0xFFFDE68A),
                ),
              ),
              const SizedBox(width: 10),
              const Expanded(
                child: Text(
                  '快捷示例 · 一键开关灯',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 14.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              Container(
                key: const Key('quick-demo-state'),
                padding: const EdgeInsets.symmetric(
                  horizontal: 9,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: const Color(0x26FFFFFF),
                  borderRadius: BorderRadius.circular(99),
                ),
                child: Text(
                  stateLabel,
                  style: const TextStyle(
                    color: Color(0xFFE0F2FE),
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 13),
          Text(
            lightName,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 20,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.2,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '${device.name} · $entityId',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: Color(0xBDE0F2FE),
              fontSize: 12,
            ),
          ),
          const SizedBox(height: 14),
          SizedBox(
            width: double.infinity,
            height: 46,
            child: FilledButton.icon(
              key: const Key('quick-demo-toggle'),
              onPressed: ready
                  ? () => _toggle(device, entityId, !isOn)
                  : null,
              style: FilledButton.styleFrom(
                backgroundColor: Colors.white,
                foregroundColor: const Color(0xFF10233F),
                disabledBackgroundColor: const Color(0x2EFFFFFF),
                disabledForegroundColor: const Color(0xB3FFFFFF),
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(13),
                ),
                textStyle: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w800,
                ),
              ),
              icon: Icon(
                isOn
                    ? Icons.lightbulb_outline_rounded
                    : Icons.lightbulb_rounded,
                size: 19,
              ),
              label: Text(buttonLabel),
            ),
          ),
          const SizedBox(height: 8),
          const Text(
            '点击按钮即可切换这盏示例灯，结果会回写到下方的设备状态。',
            style: TextStyle(color: Color(0xBDE0F2FE), fontSize: 11.5),
          ),
        ],
      ),
    );
  }

  Widget _buildListErrorBanner() {
    final colors = Theme.of(context).colorScheme;
    return Container(
      key: const Key('list-error-banner'),
      padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
      decoration: BoxDecoration(
        color: colors.errorContainer,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          Icon(
            Icons.cloud_off_rounded,
            size: 18,
            color: colors.onErrorContainer,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '刷新失败：$_listError',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: colors.onErrorContainer,
                height: 1.4,
              ),
            ),
          ),
          TextButton(
            onPressed: _refreshing ? null : _refresh,
            child: const Text('重试'),
          ),
        ],
      ),
    );
  }

  Widget _buildRetryBanner(_FailedCommand failed) {
    return Container(
      key: const Key('retry-command-banner'),
      padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF7ED),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFFED7AA)),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.sync_problem_rounded,
            size: 20,
            color: Color(0xFFC2410C),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  '指令结果未确认',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF9A3412),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '${failed.message}。重试会复用同一请求 ID。',
                  style: const TextStyle(
                    fontSize: 12,
                    height: 1.4,
                    color: Color(0xFF9A3412),
                  ),
                ),
              ],
            ),
          ),
          TextButton(
            key: const Key('retry-command-button'),
            onPressed: _retryFailed,
            child: const Text('重试'),
          ),
        ],
      ),
    );
  }

  Widget _buildDeviceCard(RelayDevice device) {
    final entities = _entityIds[device.deviceId] ?? const <String>[];
    final loaded = _loadedDevices.contains(device.deviceId);
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          key: PageStorageKey<String>('device-${device.deviceId}'),
          initiallyExpanded: true,
          tilePadding: const EdgeInsets.fromLTRB(16, 6, 10, 6),
          childrenPadding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
          leading: CircleAvatar(
            backgroundColor: device.online
                ? const Color(0xFFE0EAFF)
                : const Color(0xFFF1F5F9),
            child: Icon(
              Icons.home_work_rounded,
              color: device.online
                  ? const Color(0xFF2563EB)
                  : const Color(0xFF94A3B8),
            ),
          ),
          title: Row(
            children: [
              Flexible(
                child: Text(
                  device.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF10233F),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              _StatusPill(online: device.online),
            ],
          ),
          subtitle: Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              device.online
                  ? '${device.deviceId} · ${entities.length} 个实体'
                  : '${device.deviceId} · 设备离线，等待加载项重连',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12, color: Color(0xFF64748B)),
            ),
          ),
          children: [
            if (!device.online)
              Container(
                width: double.infinity,
                margin: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFFF1F5F9),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Row(
                  children: [
                    Icon(
                      Icons.wifi_off_rounded,
                      size: 16,
                      color: Color(0xFF64748B),
                    ),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '暂时无法控制。加载项会自动重连，也可以点击右上角手动刷新。',
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.4,
                          color: Color(0xFF64748B),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            if (entities.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 14),
                child: Text(
                  !device.online
                      ? '设备离线，暂无实体信息'
                      : !loaded
                      ? '正在读取实体…'
                      : '未读取到实体',
                  style: const TextStyle(
                    fontSize: 13,
                    color: Color(0xFF64748B),
                  ),
                ),
              )
            else
              for (final entityId in entities)
                EntityTile(
                  entityId: entityId,
                  state: _states[_stateKey(device.deviceId, entityId)],
                  online: device.online,
                  busy: _busyEntities.contains(
                    _stateKey(device.deviceId, entityId),
                  ),
                  loading: _loadingEntities.contains(
                    _stateKey(device.deviceId, entityId),
                  ),
                  onRefresh: () => _loadState(device.deviceId, entityId),
                  onToggle: (value) => _toggle(device, entityId, value),
                ),
          ],
        ),
      ),
    );
  }
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.online});

  final bool online;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: online ? const Color(0xFFDCFCE7) : const Color(0xFFF1F5F9),
        borderRadius: BorderRadius.circular(99),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: online ? const Color(0xFF16A34A) : const Color(0xFF94A3B8),
            ),
          ),
          const SizedBox(width: 5),
          Text(
            online ? '在线' : '离线',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: online ? const Color(0xFF166534) : const Color(0xFF64748B),
            ),
          ),
        ],
      ),
    );
  }
}

class EntityTile extends StatelessWidget {
  const EntityTile({
    super.key,
    required this.entityId,
    required this.state,
    required this.online,
    required this.busy,
    required this.loading,
    this.onRefresh,
    this.onToggle,
  });

  final String entityId;
  final EntityState? state;
  final bool online;
  final bool busy;
  final bool loading;
  final VoidCallback? onRefresh;
  final ValueChanged<bool>? onToggle;

  String get _domain => entityId.split('.').first;

  bool get _controllable => kToggleDomains.contains(_domain);

  IconData get _icon {
    switch (_domain) {
      case 'light':
        return Icons.lightbulb_outline_rounded;
      case 'switch':
        return Icons.toggle_on_outlined;
      case 'fan':
        return Icons.air_rounded;
      case 'input_boolean':
        return Icons.check_box_outlined;
      case 'sensor':
      case 'binary_sensor':
        return Icons.sensors_rounded;
      case 'climate':
        return Icons.thermostat_rounded;
      case 'cover':
        return Icons.curtains_outlined;
      case 'lock':
        return Icons.lock_outline_rounded;
      case 'camera':
        return Icons.videocam_outlined;
      default:
        return Icons.devices_other_rounded;
    }
  }

  String get _title {
    final friendly = state?.friendlyName;
    if (friendly != null) {
      return friendly;
    }
    final dot = entityId.indexOf('.');
    final objectId = dot >= 0 ? entityId.substring(dot + 1) : entityId;
    return objectId.replaceAll('_', ' ');
  }

  String get _subtitle {
    final current = state;
    if (current == null) {
      return loading ? '$entityId · 正在读取状态…' : '$entityId · 状态未知';
    }
    final String value;
    if (current.state == 'on') {
      value = '已开启';
    } else if (current.state == 'off') {
      value = '已关闭';
    } else {
      value = '${current.state}${current.unit ?? ''}';
    }
    return '$entityId · $value';
  }

  @override
  Widget build(BuildContext context) {
    final canToggle =
        online && state != null && !busy && !loading && onToggle != null;
    final canRefresh = online && !busy && !loading && onRefresh != null;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: ListTile(
        dense: true,
        contentPadding: const EdgeInsets.only(left: 6, right: 0),
        horizontalTitleGap: 10,
        minLeadingWidth: 0,
        leading: Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: const Color(0xFFF1F5F9),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Icon(
            _icon,
            size: 21,
            color: online ? const Color(0xFF475569) : const Color(0xFF94A3B8),
          ),
        ),
        title: Text(
          _title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 14.5,
            fontWeight: FontWeight.w600,
            color: online ? const Color(0xFF12253F) : const Color(0xFF94A3B8),
          ),
        ),
        subtitle: Text(
          _subtitle,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 12, color: Color(0xFF64748B)),
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (busy || loading)
              const Padding(
                padding: EdgeInsets.only(right: 4),
                child: SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            IconButton(
              key: ValueKey<String>('entity-refresh-$entityId'),
              tooltip: '刷新状态',
              visualDensity: VisualDensity.compact,
              onPressed: canRefresh ? onRefresh : null,
              icon: const Icon(Icons.refresh_rounded, size: 20),
            ),
            if (_controllable)
              Switch(
                key: ValueKey<String>('entity-switch-$entityId'),
                value: state?.isOn ?? false,
                onChanged: canToggle ? onToggle : null,
              ),
          ],
        ),
      ),
    );
  }
}
