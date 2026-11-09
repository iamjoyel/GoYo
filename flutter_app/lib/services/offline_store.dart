
import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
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

/// One account's saved conversations: a SQLite file of its own.
abstract class MeshHistoryFile implements MeshHistory {
  Future<void> deleteMeshThread(String peerNode);
  Future<void> close();
}

/// On-device store for Offline Connect (Nearby Chat) history, **one file per
/// account**.
///
/// History used to live in one file, `goyo_offline.db`, with no account on
/// its rows, and sign-out left it alone. So on a phone two people shared,
/// whoever signed in next read the last account's conversations. Every call
/// now finds the signed-in account itself (prefs `user_email`, the way
/// `SessionGuard` compares accounts) and goes to that account's file. Signed
/// out, there is nothing to read and nothing is written. Nothing has to bind
/// it at sign-in or let go at sign-out: `prefs.clear()`, a session the server
/// ended and a restart all land on the right file by themselves.
///
/// The old shared file is deleted ([dropLegacy]), not handed to anyone. Its
/// rows say nothing about whose they are, so giving them to the account
/// signed in at upgrade would give account A's conversations to account B
/// in exactly the case this fixes.
class OfflineStore implements MeshHistory {
  OfflineStore._(this._openFile, this._deleteFile);
  static final OfflineStore instance =
      OfflineStore._(_SqliteHistory.open, _SqliteHistory.delete);

  /// A store over files kept in memory, opened and deleted by name.
  @visibleForTesting
  factory OfflineStore.forTest({
    required Future<MeshHistoryFile> Function(String name) open,
    required Future<void> Function(String name) delete,
  }) =>
      OfflineStore._(open, delete);

  final Future<MeshHistoryFile> Function(String name) _openFile;
  final Future<void> Function(String name) _deleteFile;

  /// The one file every account shared, until account history existed.
  static const legacyFile = 'goyo_offline.db';

  /// The file [email]'s history lives in, or null for nobody. A hash, so the
  /// address is never written into a file name. Synchronous, so reading the
  /// account and switching files happen with no await between them: a call
  /// that read the previous account cannot resume later and close the file
  /// a newer call opened.
  static String? fileForAccount(String? email) {
    final account = (email ?? '').trim().toLowerCase();
    if (account.isEmpty) return null;
    final hex = sha256.convert(utf8.encode(account)).toString().substring(0, 32);
    return 'goyo_nearby_$hex.db';
  }

  String? _openName;
  Future<MeshHistoryFile>? _open;

  /// Files of accounts deleted in this run. Never opened again: a save that
  /// was already on its way would otherwise recreate one after deletion.
  final Set<String> _deleted = {};

  /// The signed-in account's file, or null when nobody is signed in. A
  /// different account than last time closes the file that was open.
  Future<MeshHistoryFile?> _current() async {
    final prefs = await SharedPreferences.getInstance();
    var name = fileForAccount(prefs.getString('user_email'));
    if (_deleted.contains(name)) name = null;
    if (name != _openName) _close();
    if (name == null) return null;
    final opening = _open ??= _openFile(name);
    _openName = name;
    try {
      return await opening;
    } catch (_) {
      // Not left cached, so the next call tries again.
      if (identical(_open, opening)) {
        _open = null;
        _openName = null;
      }
      rethrow;
    }
  }

  void _close() {
    final open = _open;
    _open = null;
    _openName = null;
    if (open != null) {
      unawaited(open.then((f) => f.close()).catchError((_) {}));
    }
  }

  /// Delete the shared file from before account history. Once at launch.
  Future<void> dropLegacy() async {
    try {
      await _deleteFile(legacyFile);
    } catch (_) {/* tried again next launch */}
  }

  /// Delete the signed-in account's history, for account deletion: before
  /// the wipe, while prefs still say whose it is.
  Future<void> deleteAccountHistory() async {
    final prefs = await SharedPreferences.getInstance();
    final name = fileForAccount(prefs.getString('user_email'));
    if (name == null) return;
    _deleted.add(name);
    final open = _open;
    if (name == _openName && open != null) {
      _open = null;
      _openName = null;
      try {
        await (await open).close();
      } catch (_) {}
    }
    try {
      await _deleteFile(name);
    } catch (_) {/* nobody can reach it once the account is gone */}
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
  }) async =>
      (await _current())?.saveMeshMessage(
        peerNode: peerNode,
        peerName: peerName,
        msgId: msgId,
        text: text,
        mine: mine,
        at: at,
        pending: pending,
      );

  @override
  Future<void> markMeshMessageSent(String peerNode, String msgId) async =>
      (await _current())?.markMeshMessageSent(peerNode, msgId);

  @override
  Future<List<Map<String, dynamic>>> meshHistory(String peerNode) async =>
      await (await _current())?.meshHistory(peerNode) ?? const [];

  /// One row per past conversation (latest message) — for a recent-chats list.
  @override
  Future<List<Map<String, dynamic>>> meshThreads() async =>
      await (await _current())?.meshThreads() ?? const [];

  @override
  Future<List<String>> meshPendingNodes() async =>
      await (await _current())?.meshPendingNodes() ?? const [];

  Future<void> deleteMeshThread(String peerNode) async =>
      (await _current())?.deleteMeshThread(peerNode);

  /// The version 5 table. Every account file is created at version 5: none
  /// existed before it, so there is nothing older to upgrade.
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
}

/// One account's history file.
///
/// Version 5 gives every message an id and a pending flag. Without an id the
/// same message could be stored twice (a routed packet re-delivered, history
/// reloaded on a second handshake), and a message typed before the other
/// phone had identified itself was never stored at all.
class _SqliteHistory implements MeshHistoryFile {
  _SqliteHistory(this._db);
  final Database _db;

  static Future<String> _path(String name) async =>
      p.join((await getApplicationDocumentsDirectory()).path, name);

  static Future<MeshHistoryFile> open(String name) async =>
      _SqliteHistory(await openDatabase(
        await _path(name),
        version: 5,
        onCreate: (db, _) async {
          for (final s in OfflineStore.meshV5Create) {
            await db.execute(s);
          }
        },
      ));

  static Future<void> delete(String name) async =>
      deleteDatabase(await _path(name));

  @override
  Future<void> close() => _db.close();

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
    await _db.insert(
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
    await _db.update('mesh_messages', {'pending': 0},
        where: 'peer_node = ? AND msg_id = ?', whereArgs: [peerNode, msgId]);
  }

  @override
  Future<List<Map<String, dynamic>>> meshHistory(String peerNode) =>
      _db.query('mesh_messages',
          where: 'peer_node = ?', whereArgs: [peerNode], orderBy: 'id ASC');

  @override
  Future<List<Map<String, dynamic>>> meshThreads() => _db.rawQuery('''
      SELECT peer_node, peer_name, text AS last_text, at AS last_at, mine
      FROM mesh_messages m
      WHERE id = (SELECT MAX(id) FROM mesh_messages WHERE peer_node = m.peer_node)
      ORDER BY id DESC
    ''');

  @override
  Future<List<String>> meshPendingNodes() async {
    final rows = await _db.rawQuery(
        'SELECT DISTINCT peer_node FROM mesh_messages WHERE pending = 1');
    return [for (final r in rows) r['peer_node'] as String];
  }

  @override
  Future<void> deleteMeshThread(String peerNode) async {
    await _db
        .delete('mesh_messages', where: 'peer_node = ?', whereArgs: [peerNode]);
  }
}
