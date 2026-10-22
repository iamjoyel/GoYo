
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

/// What the Nearby service needs from saved history: the database here, and
/// an in-memory copy in the tests.
abstract class MeshHistory {
  /// Save one message. A second save of the same [msgId] for the same person
  /// is ignored, which is what keeps a re-delivered packet from being stored
  /// twice.
  Future<void> saveMeshMessage({
    required String peerNode,
    required String peerName,
    required String msgId,
    required String text,
    required bool mine,
    required String at,
    bool pending = false,
  });

  /// The message has left this phone.
  Future<void> markMeshMessageSent(String peerNode, String msgId);

  Future<List<Map<String, dynamic>>> meshHistory(String peerNode);

  /// One row per past conversation (its latest message).
  Future<List<Map<String, dynamic>>> meshThreads();

  /// People with messages still waiting to send, so a restart re-queues them.
  Future<List<String>> meshPendingNodes();
}

/// On-device SQLite store for Nearby Chat history.
///
/// It also held downloaded offline areas, their POIs and their road graphs
/// until that feature was removed; version 4 drops those four tables. The file
/// itself stays, because `mesh_messages` is where every offline mesh
/// conversation lives.
///
/// Version 5 gives every message an id and a pending flag. Without an id the
/// same message could be stored twice (a routed packet re-delivered, history
/// reloaded on a second handshake), and a message typed before the other
/// phone had identified itself was never stored at all.
class OfflineStore implements MeshHistory {
  OfflineStore._();
  static final OfflineStore instance = OfflineStore._();

  Database? _db;

  /// Brings a version 2–4 `mesh_messages` up to version 5. Rows saved before
  /// ids existed get `legacy-<row id>`, unique by construction, so the unique
  /// index can be built over existing history.
  @visibleForTesting
  static const List<String> meshV5Upgrade = [
    'ALTER TABLE mesh_messages ADD COLUMN msg_id TEXT',
    'ALTER TABLE mesh_messages ADD COLUMN pending INTEGER NOT NULL DEFAULT 0',
    "UPDATE mesh_messages SET msg_id = 'legacy-' || id WHERE msg_id IS NULL",
    'CREATE UNIQUE INDEX IF NOT EXISTS ux_mesh_messages_msg '
        'ON mesh_messages(peer_node, msg_id)',
  ];

  /// The version 5 table, for a fresh install or one older than version 2.
  @visibleForTesting
  static const List<String> meshV5Create = [
    '''
      CREATE TABLE mesh_messages(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        peer_node TEXT, peer_name TEXT, text TEXT, mine INTEGER, at TEXT,
        msg_id TEXT, pending INTEGER NOT NULL DEFAULT 0
      )''',
    'CREATE INDEX ix_mesh_messages_node ON mesh_messages(peer_node)',
    'CREATE UNIQUE INDEX ux_mesh_messages_msg '
        'ON mesh_messages(peer_node, msg_id)',
  ];

  Future<Database> get _database async {
    if (_db != null) return _db!;
    final dir = await getApplicationDocumentsDirectory();
    _db = await openDatabase(
      p.join(dir.path, 'goyo_offline.db'),
      version: 5,
      onCreate: (db, _) async {
        await _createMeshTable(db);
      },
      onUpgrade: (db, oldV, newV) async {
        // Created here at version 5 already, so the v5 step below must not
        // run for it ("duplicate column").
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
        if (oldV >= 2 && oldV < 5) {
          for (final s in meshV5Upgrade) {
            await db.execute(s);
          }
        }
      },
    );
    return _db!;
  }

  Future<void> _createMeshTable(Database db) async {
    for (final s in meshV5Create) {
      await db.execute(s);
    }
  }

  // ── Nearby-chat history (durable, keyed by the peer's stable node id) ────────
  @override
  Future<void> saveMeshMessage({
    required String peerNode,
    required String peerName,
    required String msgId,
    required String text,
    required bool mine,
    required String at,
    bool pending = false,
  }) async {
    final db = await _database;
    await db.insert(
      'mesh_messages',
      {
        'peer_node': peerNode,
        'peer_name': peerName,
        'text': text,
        'mine': mine ? 1 : 0,
        'at': at,
        'msg_id': msgId,
        'pending': pending ? 1 : 0,
      },
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
  }

  @override
  Future<void> markMeshMessageSent(String peerNode, String msgId) async {
    final db = await _database;
    await db.update('mesh_messages', {'pending': 0},
        where: 'peer_node = ? AND msg_id = ?', whereArgs: [peerNode, msgId]);
  }

  @override
  Future<List<Map<String, dynamic>>> meshHistory(String peerNode) async {
    final db = await _database;
    return db.query('mesh_messages',
        where: 'peer_node = ?', whereArgs: [peerNode], orderBy: 'id ASC');
  }

  /// One row per past conversation (latest message) — for a recent-chats list.
  @override
  Future<List<Map<String, dynamic>>> meshThreads() async {
    final db = await _database;
    return db.rawQuery('''
      SELECT peer_node, peer_name, text AS last_text, at AS last_at, mine
      FROM mesh_messages m
      WHERE id = (SELECT MAX(id) FROM mesh_messages WHERE peer_node = m.peer_node)
      ORDER BY id DESC
    ''');
  }

  @override
  Future<List<String>> meshPendingNodes() async {
    final db = await _database;
    final rows = await db.rawQuery(
        'SELECT DISTINCT peer_node FROM mesh_messages WHERE pending = 1');
    return [for (final r in rows) r['peer_node'] as String];
  }

  Future<void> deleteMeshThread(String peerNode) async {
    final db = await _database;
    await db
        .delete('mesh_messages', where: 'peer_node = ?', whereArgs: [peerNode]);
  }
}
