import 'package:flutter_app/services/mesh_blocks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The mesh block list is the only thing standing between a user and someone
/// they've blocked — there is no server in the loop to fall back on, so these
/// cover the guarantees the packet path depends on.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final blocks = MeshBlocks.instance;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    blocks.resetForTest();
    await blocks.load();
  });

  test('a node is not blocked until it is blocked', () async {
    expect(blocks.isBlocked('nodeA'), isFalse);
    await blocks.block('nodeA', 'Ada');
    expect(blocks.isBlocked('nodeA'), isTrue);
  });

  test('unblocking releases them again', () async {
    await blocks.block('nodeA', 'Ada');
    await blocks.unblock('nodeA');
    expect(blocks.isBlocked('nodeA'), isFalse);
    expect(blocks.blocked.value, isEmpty);
  });

  test('blocking one person does not block anyone else', () async {
    await blocks.block('nodeA', 'Ada');
    expect(blocks.isBlocked('nodeB'), isFalse);
  });

  test('a null or empty node id is never treated as blocked', () async {
    // Broadcasts from an older build carry no node id. They must not collide
    // with each other or be swept up by an unrelated block.
    await blocks.block('nodeA', 'Ada');
    expect(blocks.isBlocked(null), isFalse);
    expect(blocks.isBlocked(''), isFalse);
  });

  test('the block list survives a restart', () async {
    await blocks.block('nodeA', 'Ada');
    // Drop everything held in memory and re-read from disk, as a cold start
    // would. Node ids are stable across restarts, so blocks must be too.
    blocks.resetForTest();
    expect(blocks.isBlocked('nodeA'), isFalse, reason: 'sanity: state cleared');
    await blocks.load();
    expect(blocks.isBlocked('nodeA'), isTrue);
    expect(blocks.blocked.value.single.name, 'Ada');
  });

  test('the blocked list keeps the name for the unblock screen', () async {
    await blocks.block('nodeA', 'Ada');
    expect(blocks.blocked.value.single.nodeId, 'nodeA');
    expect(blocks.blocked.value.single.name, 'Ada');
  });

  test('a blank name falls back to a usable label', () async {
    await blocks.block('nodeA', '   ');
    expect(blocks.blocked.value.single.name, 'Traveller');
  });

  test('blocking the same node twice does not duplicate the entry', () async {
    await blocks.block('nodeA', 'Ada');
    await blocks.block('nodeA', 'Ada renamed');
    expect(blocks.blocked.value.length, 1);
    expect(blocks.blocked.value.single.name, 'Ada renamed');
  });
}
