import 'dart:convert';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

/// A downloaded area's metadata (its bounding box + how much it holds).
class OfflineArea {
  final String id; // stable key derived from the bounding box
  final String name;
  final double south, north, west, east;
  final int minZoom, maxZoom;
  final int tileCount;
  final int placeCount;
  final int sizeBytes; // cached map tiles on disk
  final String createdAt;

  OfflineArea({
    required this.id,
    required this.name,
    required this.south,
    required this.north,
    required this.west,
    required this.east,
    required this.minZoom,
    required this.maxZoom,
    required this.tileCount,
    required this.placeCount,
    required this.sizeBytes,
    required this.createdAt,
  });

  static String idFor(double s, double n, double w, double e) =>
      '${s.toStringAsFixed(3)}_${n.toStringAsFixed(3)}_'
      '${w.toStringAsFixed(3)}_${e.toStringAsFixed(3)}';

  factory OfflineArea.fromRow(Map<String, dynamic> r) => OfflineArea(
        id: r['id'] as String,
        name: r['name'] as String,
        south: r['south'] as double,
        north: r['north'] as double,
        west: r['west'] as double,
        east: r['east'] as double,
        minZoom: r['min_zoom'] as int,
        maxZoom: r['max_zoom'] as int,
        tileCount: r['tile_count'] as int,
        placeCount: r['place_count'] as int,
        sizeBytes: (r['size_bytes'] as int?) ?? 0,
        createdAt: r['created_at'] as String,
      );

  Map<String, dynamic> toRow() => {
        'id': id,
        'name': name,
        'south': south,
        'north': north,
        'west': west,
        'east': east,
        'min_zoom': minZoom,
        'max_zoom': maxZoom,
        'tile_count': tileCount,
        'place_count': placeCount,
        'size_bytes': sizeBytes,
        'created_at': createdAt,
      };
}

/// On-device store for offline areas and their POIs (SQLite). Map tiles live on
/// the filesystem (see TileCache); this holds the structured data so the app
/// can render spots and area lists with no network.
class OfflineStore {
  OfflineStore._();
  static final OfflineStore instance = OfflineStore._();

  Database? _db;

  Future<Database> get _database async {
    if (_db != null) return _db!;
    final dir = await getApplicationDocumentsDirectory();
    _db = await openDatabase(
      p.join(dir.path, 'goyo_offline.db'),
      version: 2,
      onCreate: (db, _) async {
        await db.execute('''
          CREATE TABLE offline_areas(
            id TEXT PRIMARY KEY, name TEXT, south REAL, north REAL,
            west REAL, east REAL, min_zoom INTEGER, max_zoom INTEGER,
            tile_count INTEGER, place_count INTEGER, size_bytes INTEGER,
            created_at TEXT
          )''');
        await db.execute('''
          CREATE TABLE offline_places(
            place_id INTEGER, area_id TEXT, latitude REAL, longitude REAL,
            json TEXT,
            PRIMARY KEY (place_id, area_id)
          )''');
        await db.execute(
            'CREATE INDEX ix_offline_places_area ON offline_places(area_id)');
        await _createMeshTable(db);
      },
      onUpgrade: (db, oldV, newV) async {
        if (oldV < 2) await _createMeshTable(db);
      },
    );
    return _db!;
  }

  Future<void> _createMeshTable(Database db) async {
    await db.execute('''
      CREATE TABLE mesh_messages(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        peer_node TEXT, peer_name TEXT, text TEXT, mine INTEGER, at TEXT
      )''');
    await db.execute(
        'CREATE INDEX ix_mesh_messages_node ON mesh_messages(peer_node)');
  }

  /// Persist an area and the places it contains (called after a download).
  Future<void> saveArea(
      OfflineArea area, List<Map<String, dynamic>> places) async {
    final db = await _database;
    await db.transaction((txn) async {
      await txn.insert('offline_areas', area.toRow(),
          conflictAlgorithm: ConflictAlgorithm.replace);
      await txn
          .delete('offline_places', where: 'area_id = ?', whereArgs: [area.id]);
      final batch = txn.batch();
      for (final pl in places) {
        final id = pl['id'];
        if (id == null) continue;
        batch.insert(
          'offline_places',
          {
            'place_id': id,
            'area_id': area.id,
            'latitude': (pl['latitude'] ?? 0).toDouble(),
            'longitude': (pl['longitude'] ?? 0).toDouble(),
            'json': jsonEncode(pl),
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      await batch.commit(noResult: true);
    });
  }

  Future<List<OfflineArea>> getAreas() async {
    final db = await _database;
    final rows = await db.query('offline_areas', orderBy: 'created_at DESC');
    return rows.map(OfflineArea.fromRow).toList();
  }

  Future<bool> hasAnyAreas() async {
    final db = await _database;
    final c = Sqflite.firstIntValue(
        await db.rawQuery('SELECT COUNT(*) FROM offline_areas'));
    return (c ?? 0) > 0;
  }

  /// Every offline place across all downloaded areas, de-duplicated by id.
  Future<List<Map<String, dynamic>>> allPlacesJson() async {
    final db = await _database;
    final rows = await db.rawQuery(
        'SELECT place_id, json FROM offline_places GROUP BY place_id');
    return rows
        .map((r) => Map<String, dynamic>.from(jsonDecode(r['json'] as String)))
        .toList();
  }

  Future<void> deleteArea(String id) async {
    final db = await _database;
    await db.delete('offline_places', where: 'area_id = ?', whereArgs: [id]);
    await db.delete('offline_areas', where: 'id = ?', whereArgs: [id]);
  }

  // ── Nearby-chat history (durable, keyed by the peer's stable node id) ────────
  Future<void> saveMeshMessage(String peerNode, String peerName, String text,
      bool mine, String at) async {
    final db = await _database;
    await db.insert('mesh_messages', {
      'peer_node': peerNode,
      'peer_name': peerName,
      'text': text,
      'mine': mine ? 1 : 0,
      'at': at,
    });
  }

  Future<List<Map<String, dynamic>>> meshHistory(String peerNode) async {
    final db = await _database;
    return db.query('mesh_messages',
        where: 'peer_node = ?', whereArgs: [peerNode], orderBy: 'id ASC');
  }

  /// One row per past conversation (latest message) — for a recent-chats list.
  Future<List<Map<String, dynamic>>> meshThreads() async {
    final db = await _database;
    return db.rawQuery('''
      SELECT peer_node, peer_name, text AS last_text, at AS last_at, mine
      FROM mesh_messages m
      WHERE id = (SELECT MAX(id) FROM mesh_messages WHERE peer_node = m.peer_node)
      ORDER BY id DESC
    ''');
  }

  Future<void> deleteMeshThread(String peerNode) async {
    final db = await _database;
    await db
        .delete('mesh_messages', where: 'peer_node = ?', whereArgs: [peerNode]);
  }
}
