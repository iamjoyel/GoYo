import 'dart:convert';

import 'package:latlong2/latlong.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

import 'offline_router.dart';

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
      version: 3,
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
        await _createRoadTables(db);
      },
      onUpgrade: (db, oldV, newV) async {
        if (oldV < 2) await _createMeshTable(db);
        if (oldV < 3) await _createRoadTables(db);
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

  /// The downloaded road network for a routable offline map (see OfflineRouter).
  Future<void> _createRoadTables(Database db) async {
    await db.execute('''
      CREATE TABLE road_nodes(
        area_id TEXT, node_id INTEGER, lat REAL, lon REAL,
        PRIMARY KEY (area_id, node_id)
      )''');
    await db.execute('''
      CREATE TABLE road_edges(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        area_id TEXT, from_node INTEGER, to_node INTEGER,
        length_m REAL, oneway INTEGER, poly TEXT
      )''');
    await db.execute('CREATE INDEX ix_road_nodes_area ON road_nodes(area_id)');
    await db.execute('CREATE INDEX ix_road_edges_area ON road_edges(area_id)');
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
    await db.delete('road_nodes', where: 'area_id = ?', whereArgs: [id]);
    await db.delete('road_edges', where: 'area_id = ?', whereArgs: [id]);
    await db.delete('offline_areas', where: 'id = ?', whereArgs: [id]);
  }

  // ── Offline road graph (for OfflineRouter) ───────────────────────────────────
  /// Persist a downloaded road network for [areaId], replacing any existing one.
  Future<void> saveRoadGraph(
      String areaId, List<RoadNode> nodes, List<RoadEdge> edges) async {
    final db = await _database;
    await db.transaction((txn) async {
      await txn.delete('road_nodes', where: 'area_id = ?', whereArgs: [areaId]);
      await txn.delete('road_edges', where: 'area_id = ?', whereArgs: [areaId]);
      final nb = txn.batch();
      for (final n in nodes) {
        nb.insert(
          'road_nodes',
          {'area_id': areaId, 'node_id': n.id, 'lat': n.lat, 'lon': n.lon},
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      await nb.commit(noResult: true);
      final eb = txn.batch();
      for (final e in edges) {
        eb.insert('road_edges', {
          'area_id': areaId,
          'from_node': e.from,
          'to_node': e.to,
          'length_m': e.lengthM,
          'oneway': e.oneway ? 1 : 0,
          'poly': _encodePoly(e.poly),
        });
      }
      await eb.commit(noResult: true);
    });
  }

  /// Load the stored road network for [areaId] as (nodes, edges).
  Future<(List<RoadNode>, List<RoadEdge>)> loadRoadGraph(String areaId) async {
    final db = await _database;
    final nrows = await db
        .query('road_nodes', where: 'area_id = ?', whereArgs: [areaId]);
    final erows = await db
        .query('road_edges', where: 'area_id = ?', whereArgs: [areaId]);
    final nodes = nrows
        .map((r) =>
            RoadNode(r['node_id'] as int, r['lat'] as double, r['lon'] as double))
        .toList();
    final edges = erows
        .map((r) => RoadEdge(
              r['from_node'] as int,
              r['to_node'] as int,
              (r['length_m'] as num).toDouble(),
              (r['oneway'] as int) == 1,
              _decodePoly(r['poly'] as String),
            ))
        .toList();
    return (nodes, edges);
  }

  Future<bool> hasRoadGraph(String areaId) async {
    final db = await _database;
    final c = Sqflite.firstIntValue(await db.rawQuery(
        'SELECT COUNT(*) FROM road_edges WHERE area_id = ?', [areaId]));
    return (c ?? 0) > 0;
  }

  /// The id of a downloaded area whose bbox contains (lat, lon) AND has a road
  /// graph, preferring the smallest such area (tightest, fastest to route).
  Future<String?> areaCoveringGraph(double lat, double lon) async {
    final db = await _database;
    final rows = await db.rawQuery('''
      SELECT a.id FROM offline_areas a
      WHERE a.south <= ? AND a.north >= ? AND a.west <= ? AND a.east >= ?
        AND EXISTS (SELECT 1 FROM road_edges e WHERE e.area_id = a.id)
      ORDER BY (a.north - a.south) * (a.east - a.west) ASC
      LIMIT 1
    ''', [lat, lat, lon, lon]);
    return rows.isEmpty ? null : rows.first['id'] as String;
  }

  static String _encodePoly(List<LatLng> poly) => poly
      .map((pt) =>
          '${pt.latitude.toStringAsFixed(6)},${pt.longitude.toStringAsFixed(6)}')
      .join(';');

  static List<LatLng> _decodePoly(String s) {
    if (s.isEmpty) return const [];
    return s.split(';').map((pair) {
      final c = pair.split(',');
      return LatLng(double.parse(c[0]), double.parse(c[1]));
    }).toList();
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
