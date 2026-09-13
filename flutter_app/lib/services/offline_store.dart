
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

/// On-device SQLite store for Nearby Chat history.
///
/// It also held downloaded offline areas, their POIs and their road graphs
/// until that feature was removed; version 4 drops those four tables. The file
/// itself stays, because `mesh_messages` is where every offline mesh
/// conversation lives.
class OfflineStore {
  OfflineStore._();
  static final OfflineStore instance = OfflineStore._();

  Database? _db;

  Future<Database> get _database async {
    if (_db != null) return _db!;
    final dir = await getApplicationDocumentsDirectory();
    _db = await openDatabase(
      p.join(dir.path, 'goyo_offline.db'),
      version: 4,
      onCreate: (db, _) async {
        await _createMeshTable(db);
      },
      onUpgrade: (db, oldV, newV) async {
        if (oldV < 2) await _createMeshTable(db);
        // v4 removed the offline-area downloader. Drop its tables so an
        // upgraded install reclaims the space; mesh_messages is untouched,
        // because Nearby Chat history lives there and predates all of this.
        if (oldV < 4) {
          for (final t in const ['offline_places', 'offline_areas',
                                 'road_edges', 'road_nodes']) {
            await db.execute('DROP TABLE IF EXISTS $t');
          }
        }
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
