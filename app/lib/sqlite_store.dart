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

  Future<Database> _db() {
    return _databaseFuture ??= _open();
  }

  Future<Database> _open() async {
    final path =
        _customPath ?? p.join(await getDatabasesPath(), 'ha_relay_app.db');
    return openDatabase(
      path,
      version: 2,
      onConfigure: (db) async {
        await db.execute('PRAGMA foreign_keys = ON');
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
      },
      onCreate: (db, version) async {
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
          CREATE TABLE categories (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            name TEXT NOT NULL UNIQUE COLLATE NOCASE,
            sort_order INTEGER NOT NULL DEFAULT 0
          )
        ''');
        await db.execute('''
          CREATE TABLE controls (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            device_id TEXT NOT NULL,
            entity_id TEXT NOT NULL,
            title TEXT NOT NULL,
            kind TEXT NOT NULL,
            category_id INTEGER REFERENCES categories(id) ON DELETE SET NULL,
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
      },
    );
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
  Future<void> saveLastSyncedAt(DateTime time) async {
    final db = await _db();
    await db.insert('meta', {
      'key': 'last_synced_at',
      'value': time.toIso8601String(),
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  // ------------------------------------------------------------- categories
  static ControlCategory _categoryFromRow(Map<String, Object?> row) {
    return ControlCategory(
      id: row['id'] as int?,
      name: row['name'] as String? ?? '',
      sortOrder: row['sort_order'] as int? ?? 0,
    );
  }

  @override
  Future<List<ControlCategory>> listCategories() async {
    final db = await _db();
    final rows = await db.query(
      'categories',
      orderBy: 'sort_order ASC, id ASC',
    );
    return rows.map(_categoryFromRow).toList(growable: false);
  }

  @override
  Future<ControlCategory> saveCategory(ControlCategory category) async {
    final db = await _db();
    final name = category.name.trim();
    if (category.id == null) {
      final id = await db.insert('categories', {
        'name': name,
        'sort_order': category.sortOrder,
      });
      return ControlCategory(id: id, name: name, sortOrder: category.sortOrder);
    }
    await db.update(
      'categories',
      {'name': name, 'sort_order': category.sortOrder},
      where: 'id = ?',
      whereArgs: [category.id],
    );
    return category.copyWith(name: name);
  }

  @override
  Future<void> deleteCategory(int id) async {
    final db = await _db();
    await db.transaction((txn) async {
      await txn.update(
        'controls',
        {'category_id': null},
        where: 'category_id = ?',
        whereArgs: [id],
      );
      await txn.delete('categories', where: 'id = ?', whereArgs: [id]);
    });
  }

  // ---------------------------------------------------------------- controls
  static CustomControl _controlFromRow(Map<String, Object?> row) {
    final rawKind = row['kind'] as String? ?? '';
    return CustomControl(
      id: row['id'] as int?,
      deviceId: row['device_id'] as String? ?? '',
      entityId: row['entity_id'] as String? ?? '',
      title: row['title'] as String? ?? '',
      kind: rawKind == ControlKind.status.name
          ? ControlKind.status
          : ControlKind.toggle,
      categoryId: row['category_id'] as int?,
      sortOrder: row['sort_order'] as int? ?? 0,
    );
  }

  @override
  Future<List<CustomControl>> listControls() async {
    final db = await _db();
    final rows = await db.query(
      'controls',
      orderBy: 'sort_order ASC, id ASC',
    );
    return rows.map(_controlFromRow).toList(growable: false);
  }

  @override
  Future<CustomControl> saveControl(CustomControl control) async {
    final db = await _db();
    final values = {
      'device_id': control.deviceId,
      'entity_id': control.entityId,
      'title': control.title,
      'kind': control.kind.name,
      'category_id': control.categoryId,
      'sort_order': control.sortOrder,
    };
    if (control.id != null) {
      await db.update(
        'controls',
        values,
        where: 'id = ?',
        whereArgs: [control.id],
      );
      return control;
    }
    final existing = await db.query(
      'controls',
      columns: ['id'],
      where: 'device_id = ? AND entity_id = ?',
      whereArgs: [control.deviceId, control.entityId],
      limit: 1,
    );
    if (existing.isNotEmpty) {
      final id = existing.first['id'] as int;
      await db.update('controls', values, where: 'id = ?', whereArgs: [id]);
      return control.copyWith(id: id);
    }
    final id = await db.insert('controls', values);
    return control.copyWith(id: id);
  }

  @override
  Future<void> deleteControl(int id) async {
    final db = await _db();
    await db.delete('controls', where: 'id = ?', whereArgs: [id]);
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
        entities.putIfAbsent(row['device_id'] as String? ?? '', () => [])
            .add(entity);
      } catch (_) {
        // Ignore corrupt cache rows instead of failing the whole app start.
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
}
