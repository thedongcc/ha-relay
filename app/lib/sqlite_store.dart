import 'dart:convert';

import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import 'models.dart';
import 'store.dart';

/// SQLite-backed [AppStore] persisted on the device.
class SqliteAppStore implements AppStore {
  SqliteAppStore({String? databasePath}) : _customPath = databasePath;

  final String? _customPath;
  Future<Database>? _databaseFuture;

  Future<Database> _db() => _databaseFuture ??= _open();

  Future<Database> _open() async {
    final path =
        _customPath ?? p.join(await getDatabasesPath(), 'ha_relay_app.db');
    return openDatabase(
      path,
      version: 3,
      onConfigure: (db) async {
        await db.execute('PRAGMA foreign_keys = ON');
      },
      onCreate: (db, version) async {
        await _createV3Tables(db);
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          await db.execute(
            "ALTER TABLE connection ADD COLUMN password TEXT NOT NULL DEFAULT ''",
          );
          await db.execute('''
            CREATE TABLE IF NOT EXISTS meta (
              key TEXT PRIMARY KEY,
              value TEXT NOT NULL
            )
          ''');
        }
        if (oldVersion < 3) {
          await db.execute('''
            CREATE TABLE IF NOT EXISTS panel_items (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              device_id TEXT NOT NULL,
              entity_id TEXT NOT NULL,
              title TEXT NOT NULL,
              sort_order INTEGER NOT NULL DEFAULT 0,
              UNIQUE(device_id, entity_id)
            )
          ''');
          final hasControls = await _tableExists(db, 'controls');
          if (hasControls) {
            await db.execute('''
              INSERT OR IGNORE INTO panel_items(device_id, entity_id, title, sort_order)
              SELECT device_id, entity_id, title, sort_order
              FROM controls
              ORDER BY sort_order ASC, id ASC
            ''');
          }
        }
      },
    );
  }

  static Future<bool> _tableExists(Database db, String name) async {
    final rows = await db.rawQuery(
      "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ? LIMIT 1",
      [name],
    );
    return rows.isNotEmpty;
  }

  static Future<void> _createV3Tables(Database db) async {
    await db.execute('''
      CREATE TABLE connection (
        id INTEGER PRIMARY KEY CHECK (id = 1),
        base_url TEXT NOT NULL,
        username TEXT NOT NULL,
        password TEXT NOT NULL DEFAULT '',
        token TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE meta (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE panel_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        device_id TEXT NOT NULL,
        entity_id TEXT NOT NULL,
        title TEXT NOT NULL,
        sort_order INTEGER NOT NULL DEFAULT 0,
        UNIQUE(device_id, entity_id)
      )
    ''');
    await db.execute('''
      CREATE TABLE cache_devices (
        device_id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        online INTEGER NOT NULL,
        last_seen_at TEXT
      )
    ''');
    await db.execute('''
      CREATE TABLE cache_entities (
        device_id TEXT NOT NULL,
        entity_id TEXT NOT NULL,
        position INTEGER NOT NULL,
        state_json TEXT NOT NULL,
        PRIMARY KEY (device_id, entity_id)
      )
    ''');
  }

  // ------------------------------------------------------------ connection
  @override
  Future<SavedConnection?> loadConnection() async {
    final db = await _db();
    final rows = await db.query('connection', where: 'id = 1', limit: 1);
    if (rows.isEmpty) {
      return null;
    }
    final row = rows.first;
    return SavedConnection(
      baseUrl: row['base_url'] as String? ?? '',
      username: row['username'] as String? ?? '',
      password: row['password'] as String? ?? '',
      token: row['token'] as String? ?? '',
    );
  }

  @override
  Future<void> saveConnection(SavedConnection connection) async {
    final db = await _db();
    await db.insert('connection', {
      'id': 1,
      'base_url': connection.baseUrl,
      'username': connection.username,
      'password': connection.password,
      'token': connection.token,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  // --------------------------------------------------------- selected device
  @override
  Future<String?> loadSelectedDeviceId() async {
    final db = await _db();
    final rows = await db.query(
      'meta',
      columns: ['value'],
      where: 'key = ?',
      whereArgs: ['selected_device_id'],
      limit: 1,
    );
    if (rows.isEmpty) {
      return null;
    }
    final value = (rows.first['value'] as String? ?? '').trim();
    return value.isEmpty ? null : value;
  }

  @override
  Future<void> saveSelectedDeviceId(String? deviceId) async {
    final db = await _db();
    if (deviceId == null || deviceId.trim().isEmpty) {
      await db.delete(
        'meta',
        where: 'key = ?',
        whereArgs: ['selected_device_id'],
      );
      return;
    }
    await db.insert('meta', {
      'key': 'selected_device_id',
      'value': deviceId.trim(),
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  // ------------------------------------------------------------ panel items
  static PanelItem _panelItemFromRow(Map<String, Object?> row) {
    return PanelItem(
      id: row['id'] as int?,
      deviceId: row['device_id'] as String? ?? '',
      entityId: row['entity_id'] as String? ?? '',
      title: row['title'] as String? ?? '',
      sortOrder: row['sort_order'] as int? ?? 0,
    );
  }

  @override
  Future<List<PanelItem>> listPanelItems({String? deviceId}) async {
    final db = await _db();
    final rows = deviceId == null
        ? await db.query('panel_items', orderBy: 'sort_order ASC, id ASC')
        : await db.query(
            'panel_items',
            where: 'device_id = ?',
            whereArgs: [deviceId],
            orderBy: 'sort_order ASC, id ASC',
          );
    return rows.map(_panelItemFromRow).toList(growable: false);
  }

  @override
  Future<PanelItem> savePanelItem(PanelItem item) async {
    final db = await _db();
    final title = item.title.trim();
    final values = {
      'device_id': item.deviceId,
      'entity_id': item.entityId,
      'title': title,
      'sort_order': item.sortOrder,
    };
    if (item.id != null) {
      await db.update(
        'panel_items',
        values,
        where: 'id = ?',
        whereArgs: [item.id],
      );
      return item.copyWith(title: title);
    }
    final existing = await db.query(
      'panel_items',
      columns: ['id'],
      where: 'device_id = ? AND entity_id = ?',
      whereArgs: [item.deviceId, item.entityId],
      limit: 1,
    );
    if (existing.isNotEmpty) {
      final id = existing.first['id'] as int;
      await db.update('panel_items', values, where: 'id = ?', whereArgs: [id]);
      return item.copyWith(id: id, title: title);
    }
    final id = await db.insert('panel_items', values);
    return item.copyWith(id: id, title: title);
  }

  @override
  Future<void> removePanelItem({
    required String deviceId,
    required String entityId,
  }) async {
    final db = await _db();
    await db.delete(
      'panel_items',
      where: 'device_id = ? AND entity_id = ?',
      whereArgs: [deviceId, entityId],
    );
  }

  @override
  Future<void> deletePanelItem(int id) async {
    final db = await _db();
    await db.delete('panel_items', where: 'id = ?', whereArgs: [id]);
  }

  // ------------------------------------------------------------------- cache
  @override
  Future<CachedSnapshot> loadSnapshot() async {
    final db = await _db();
    final deviceRows = await db.query('cache_devices');
    final devices = deviceRows
        .map(
          (row) => RelayDevice(
            deviceId: row['device_id'] as String? ?? '',
            name: row['name'] as String? ?? '',
            online: (row['online'] as int? ?? 0) != 0,
            lastSeenAt: row['last_seen_at'] as String?,
          ),
        )
        .toList(growable: false);
    final entityRows = await db.query(
      'cache_entities',
      orderBy: 'device_id ASC, position ASC',
    );
    final entities = <String, List<EntityState>>{};
    for (final row in entityRows) {
      try {
        final decoded = jsonDecode(row['state_json'] as String? ?? '');
        if (decoded is! Map<String, dynamic>) {
          continue;
        }
        final entity = EntityState.fromJson(decoded);
        entities
            .putIfAbsent(row['device_id'] as String? ?? '', () => [])
            .add(entity);
      } catch (_) {
        // Ignore malformed cache rows.
      }
    }
    return CachedSnapshot(devices: devices, entities: entities);
  }

  @override
  Future<void> saveSnapshot(
    List<RelayDevice> devices,
    Map<String, List<EntityState>> entities,
  ) async {
    final db = await _db();
    await db.transaction((txn) async {
      await txn.delete('cache_devices');
      await txn.delete('cache_entities');
      for (final device in devices) {
        await txn.insert('cache_devices', {
          'device_id': device.deviceId,
          'name': device.name,
          'online': device.online ? 1 : 0,
          'last_seen_at': device.lastSeenAt,
        });
      }
      for (final entry in entities.entries) {
        var position = 0;
        for (final entity in entry.value) {
          await txn.insert('cache_entities', {
            'device_id': entry.key,
            'entity_id': entity.entityId,
            'position': position++,
            'state_json': jsonEncode({
              'entity_id': entity.entityId,
              'state': entity.state,
              'attributes': entity.attributes,
              'last_changed': entity.lastChanged,
              'last_updated': entity.lastUpdated,
            }),
          });
        }
      }
    });
  }

  @override
  Future<void> clearSnapshot() async {
    final db = await _db();
    await db.transaction((txn) async {
      await txn.delete('cache_devices');
      await txn.delete('cache_entities');
      await txn.delete(
        'meta',
        where: 'key = ?',
        whereArgs: ['last_synced_at'],
      );
    });
  }

  @override
  Future<DateTime?> loadLastSyncedAt() async {
    final db = await _db();
    final rows = await db.query(
      'meta',
      columns: ['value'],
      where: 'key = ?',
      whereArgs: ['last_synced_at'],
      limit: 1,
    );
    if (rows.isEmpty) {
      return null;
    }
    return DateTime.tryParse(rows.first['value'] as String? ?? '');
  }

  @override
  Future<void> saveLastSyncedAt(DateTime? time) async {
    final db = await _db();
    if (time == null) {
      await db.delete(
        'meta',
        where: 'key = ?',
        whereArgs: ['last_synced_at'],
      );
      return;
    }
    await db.insert('meta', {
      'key': 'last_synced_at',
      'value': time.toIso8601String(),
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }
}