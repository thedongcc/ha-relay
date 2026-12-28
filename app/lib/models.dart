// Data model and error types shared by the REST client and the UI.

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
    required this.allowedEntities,
    this.lastSeenAt,
  });

  final String deviceId;
  final String name;
  final bool online;
  final String? lastSeenAt;
  final List<String> allowedEntities;

  factory RelayDevice.fromJson(Map<String, dynamic> json) {
    final rawEntities = json['allowed_entities'];
    if (rawEntities is! List || rawEntities.any((item) => item is! String)) {
      throw const FormatException('missing or invalid "allowed_entities"');
    }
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
      allowedEntities: rawEntities.cast<String>().toList(growable: false),
    );
  }

  RelayDevice copyWith({
    String? name,
    bool? online,
    String? lastSeenAt,
    List<String>? allowedEntities,
  }) {
    return RelayDevice(
      deviceId: deviceId,
      name: name ?? this.name,
      online: online ?? this.online,
      lastSeenAt: lastSeenAt ?? this.lastSeenAt,
      allowedEntities: allowedEntities ?? this.allowedEntities,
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
