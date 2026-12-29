// Data model, entity capability auto-matching, and error types.

import 'package:flutter/material.dart';

/// Entity domains that support direct on/off toggle control.
const Set<String> kToggleDomains = {
  'light',
  'switch',
  'fan',
  'input_boolean',
  'automation',
  'humidifier',
};

const Set<String> kButtonDomains = {'button', 'scene', 'script'};
const Set<String> kNumberDomains = {'number', 'input_number'};
const Set<String> kSelectDomains = {'select', 'input_select'};

/// Automatically inferred widget capability for an entity on the panel.
enum ControlKind { toggle, button, number, select, status }

String entityDomain(String entityId) {
  final dot = entityId.indexOf('.');
  return dot > 0 ? entityId.substring(0, dot) : entityId;
}

bool isToggleEntity(String entityId) =>
    kToggleDomains.contains(entityDomain(entityId));

/// Automatically matches an entity to either a switch control or status display
/// based on its Home Assistant domain, removing the need for manual choice.
ControlKind inferControlKind(String entityId) {
  final domain = entityDomain(entityId);
  if (kToggleDomains.contains(domain)) return ControlKind.toggle;
  if (kButtonDomains.contains(domain)) return ControlKind.button;
  if (kNumberDomains.contains(domain)) return ControlKind.number;
  if (kSelectDomains.contains(domain)) return ControlKind.select;
  return ControlKind.status;
}

String entityDomainLabel(String domain) {
  switch (domain) {
    case 'light':
      return '灯光';
    case 'switch':
      return '开关';
    case 'fan':
      return '风扇';
    case 'input_boolean':
      return '虚拟开关';
    case 'automation':
      return '自动化';
    case 'humidifier':
      return '加湿器';
    case 'button':
      return '按钮';
    case 'scene':
      return '场景';
    case 'script':
      return '脚本';
    case 'number':
    case 'input_number':
      return '数值';
    case 'select':
    case 'input_select':
      return '选项';
    case 'sensor':
      return '传感器';
    case 'binary_sensor':
      return '二值传感';
    case 'climate':
      return '温控空调';
    case 'weather':
      return '天气';
    case 'cover':
      return '窗帘门窗';
    case 'lock':
      return '门锁';
    case 'camera':
      return '摄像机';
    case 'person':
    case 'device_tracker':
      return '人员位置';
    default:
      return domain;
  }
}

String entityStateLabel(EntityState? state) {
  if (state == null) {
    return '状态未知';
  }
  switch (state.state) {
    case 'on':
      return '已开启';
    case 'off':
      return '已关闭';
    case 'unavailable':
      return '不可用';
    case 'unknown':
      return '未知';
    default:
      final unit = state.unit;
      return unit != null && unit.isNotEmpty
          ? '${state.state}$unit'
          : state.state;
  }
}

IconData domainIcon(String domain) {
  switch (domain) {
    case 'light':
      return Icons.wb_incandescent_outlined;
    case 'switch':
      return Icons.power_settings_new_rounded;
    case 'fan':
      return Icons.mode_fan_off_outlined;
    case 'input_boolean':
      return Icons.tune_rounded;
    case 'automation':
      return Icons.auto_awesome_outlined;
    case 'humidifier':
      return Icons.water_drop_outlined;
    case 'button':
      return Icons.touch_app_outlined;
    case 'scene':
      return Icons.auto_awesome_mosaic_outlined;
    case 'script':
      return Icons.play_circle_outline_rounded;
    case 'number':
    case 'input_number':
      return Icons.linear_scale_rounded;
    case 'select':
    case 'input_select':
      return Icons.list_alt_rounded;
    case 'sensor':
    case 'binary_sensor':
      return Icons.sensors_rounded;
    case 'climate':
      return Icons.thermostat_rounded;
    case 'weather':
      return Icons.wb_cloudy_outlined;
    case 'cover':
      return Icons.blinds_outlined;
    case 'lock':
      return Icons.lock_outline_rounded;
    case 'camera':
      return Icons.videocam_outlined;
    case 'person':
    case 'device_tracker':
      return Icons.person_pin_circle_outlined;
    default:
      return Icons.widgets_outlined;
  }
}

String defaultEntityTitle(String entityId, [EntityState? state]) {
  final friendly = state?.friendlyName;
  if (friendly != null && friendly.trim().isNotEmpty) {
    return friendly.trim();
  }
  final dot = entityId.indexOf('.');
  final objectId = dot >= 0 ? entityId.substring(dot + 1) : entityId;
  return objectId.replaceAll('_', ' ');
}

class RelayApiException implements Exception {
  const RelayApiException({
    required this.code,
    required this.message,
    this.statusCode,
    this.requestId,
    this.deviceCode,
    this.retryAfter,
  });

  final String code;
  final String message;
  final int? statusCode;
  final String? requestId;
  final String? deviceCode;
  final Duration? retryAfter;

  bool get isRetryable {
    if (code == 'network_error' ||
        code == 'client_timeout' ||
        code == 'device_timeout' ||
        code == 'device_offline' ||
        code == 'internal_error') {
      return true;
    }
    return statusCode != null && statusCode! >= 500;
  }

  @override
  String toString() => 'RelayApiException($code, $message)';
}

String _requireString(Map<String, dynamic> json, String key) {
  final value = json[key];
  if (value is! String) {
    throw FormatException('missing or invalid "$key"');
  }
  return value;
}

class RelayUser {
  const RelayUser({required this.userId, required this.displayName});

  final String userId;
  final String displayName;

  factory RelayUser.fromJson(Map<String, dynamic> json) {
    return RelayUser(
      userId: _requireString(json, 'user_id'),
      displayName: _requireString(json, 'display_name'),
    );
  }
}

class RelayDevice {
  const RelayDevice({
    required this.deviceId,
    required this.name,
    required this.online,
    this.lastSeenAt,
  });

  final String deviceId;
  final String name;
  final bool online;
  final String? lastSeenAt;

  factory RelayDevice.fromJson(Map<String, dynamic> json) {
    final online = json['online'];
    if (online is! bool) {
      throw const FormatException('missing or invalid "online"');
    }
    final lastSeen = json['last_seen_at'];
    if (lastSeen != null && lastSeen is! String) {
      throw const FormatException('invalid "last_seen_at"');
    }
    return RelayDevice(
      deviceId: _requireString(json, 'device_id'),
      name: _requireString(json, 'name'),
      online: online,
      lastSeenAt: lastSeen as String?,
    );
  }

  RelayDevice copyWith({
    String? name,
    bool? online,
    String? lastSeenAt,
  }) {
    return RelayDevice(
      deviceId: deviceId,
      name: name ?? this.name,
      online: online ?? this.online,
      lastSeenAt: lastSeenAt ?? this.lastSeenAt,
    );
  }
}

class DeviceListing {
  const DeviceListing({required this.user, required this.devices});

  final RelayUser user;
  final List<RelayDevice> devices;

  factory DeviceListing.fromJson(Map<String, dynamic> json) {
    final rawUser = json['user'];
    final rawDevices = json['devices'];
    if (rawUser is! Map<String, dynamic>) {
      throw const FormatException('missing or invalid "user"');
    }
    if (rawDevices is! List) {
      throw const FormatException('missing or invalid "devices"');
    }
    return DeviceListing(
      user: RelayUser.fromJson(rawUser),
      devices: rawDevices
          .map((item) {
            if (item is! Map<String, dynamic>) {
              throw const FormatException('invalid device entry');
            }
            return RelayDevice.fromJson(item);
          })
          .toList(growable: false),
    );
  }
}

class EntityState {
  const EntityState({
    required this.entityId,
    required this.state,
    required this.attributes,
    this.lastChanged,
    this.lastUpdated,
  });

  final String entityId;
  final String state;
  final Map<String, dynamic> attributes;
  final String? lastChanged;
  final String? lastUpdated;

  bool get isOn => state == 'on';

  bool get isUnavailable => state == 'unavailable' || state == 'unknown';

  int? get brightness {
    final value = attributes['brightness'];
    if (value is num) return value.round().clamp(0, 255).toInt();
    return null;
  }

  double? get numericValue => double.tryParse(state);

  double? numericAttribute(String key) {
    final value = attributes[key];
    return value is num ? value.toDouble() : null;
  }

  String? get currentOption {
    final value = attributes['current_option'];
    if (value is String && value.isNotEmpty) return value;
    return state.isEmpty || isUnavailable ? null : state;
  }

  List<String> get options {
    final value = attributes['options'];
    if (value is List) {
      return value.whereType<String>().where((item) => item.isNotEmpty).toList();
    }
    return const [];
  }

  String? get friendlyName {
    final value = attributes['friendly_name'];
    return value is String && value.isNotEmpty ? value : null;
  }

  String? get unit {
    final value = attributes['unit_of_measurement'];
    return value is String && value.isNotEmpty ? value : null;
  }

  factory EntityState.fromJson(Map<String, dynamic> json) {
    final rawAttributes = json['attributes'];
    if (rawAttributes is! Map) {
      throw const FormatException('missing or invalid "attributes"');
    }
    final lastChanged = json['last_changed'];
    final lastUpdated = json['last_updated'];
    if ((lastChanged != null && lastChanged is! String) ||
        (lastUpdated != null && lastUpdated is! String)) {
      throw const FormatException('invalid state timestamps');
    }
    return EntityState(
      entityId: _requireString(json, 'entity_id'),
      state: _requireString(json, 'state'),
      attributes: Map<String, dynamic>.from(rawAttributes),
      lastChanged: lastChanged as String?,
      lastUpdated: lastUpdated as String?,
    );
  }
}
