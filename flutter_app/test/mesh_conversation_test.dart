import 'package:flutter_app/services/mesh_conversations.dart';
import 'package:flutter_test/flutter_test.dart';

/// One person, one conversation: the merge rules the Nearby chat relies on so
/// that history loaded from disk, messages arriving live and messages still
/// waiting to send all end up as one ordered thread with nothing twice.
void main() {
  final t0 = DateTime(2026, 10, 21, 12);
  ChatMessage msg(String id, int minute, {bool mine = false, bool pending = false}) =>
      ChatMessage(id, 'text $id', mine, t0.add(Duration(minutes: minute)),
          pending: pending);

  test('merging orders by time and keeps each id once', () {
    final merged = mergeMessages(
      [msg('b', 2), msg('d', 4)],
      [msg('a', 1), msg('b', 2), msg('c', 3)],
    );
    expect(merged.map((m) => m.id), ['a', 'b', 'c', 'd']);
  });

  test('equal times keep the order they were first seen in', () {
    final merged = mergeMessages([msg('x', 5), msg('y', 5)], [msg('w', 5)]);
    expect(merged.map((m) => m.id), ['x', 'y', 'w']);
  });

  test('loading the same history twice adds nothing', () {
    final c = MeshConversation('node1', 'Asha');
    final rows = [msg('a', 1), msg('b', 2)];
    c.mergeHistory(rows);
    c.mergeHistory(rows);
    expect(c.messages.value.map((m) => m.id), ['a', 'b']);
  });

  test('a live message arriving before history loads is kept, in order', () {
    final c = MeshConversation('node1', 'Asha');
    expect(c.add(msg('live', 10)), isTrue);
    c.mergeHistory([msg('old1', 1), msg('old2', 2)]);
    expect(c.messages.value.map((m) => m.id), ['old1', 'old2', 'live']);
  });

  test('add refuses an id it already holds', () {
    final c = MeshConversation('node1', 'Asha');
    expect(c.add(msg('a', 1)), isTrue);
    expect(c.add(msg('a', 1)), isFalse);
    expect(c.messages.value, hasLength(1));
  });

  test('markSent clears pending on that message only', () {
    final c = MeshConversation('node1', 'Asha');
    c.add(msg('a', 1, mine: true, pending: true));
    c.add(msg('b', 2, mine: true, pending: true));
    expect(c.pending.map((m) => m.id), ['a', 'b']);
    expect(c.markSent('a'), isTrue);
    expect(c.pending.map((m) => m.id), ['b']);
    expect(c.messages.value.first.pending, isFalse);
    expect(c.markSent('a'), isFalse, reason: 'already sent');
    expect(c.markSent('zzz'), isFalse, reason: 'unknown id');
  });

  test('a received message is never pending', () {
    final c = MeshConversation('node1', 'Asha');
    c.add(msg('in', 1));
    expect(c.pending, isEmpty);
  });
}
