import 'dart:convert';

import 'package:flutter_app/services/connect_service.dart';
import 'package:flutter_test/flutter_test.dart';

/// What a frame from the server does: every one reaches the pages that listen,
/// and only a message for this traveller to read counts towards the badge.
void main() {
  final service = ConnectService.instance;

  setUp(() => service.unreadCount.value = 0);

  Future<List<Map<String, dynamic>>> hear(List<Object?> frames) async {
    final heard = <Map<String, dynamic>>[];
    final sub = service.events.listen(heard.add);
    for (final frame in frames) {
      service.receive(frame is String ? frame : jsonEncode(frame));
    }
    await pumpEventQueue();
    await sub.cancel();
    return heard;
  }

  Map<String, Object?> said(
          {String kind = 'text', bool mine = false, bool hidden = false,
          bool quiet = false}) =>
      {
        'type': 'group_message',
        'ref': 'g-1',
        'quiet': quiet,
        'message': {'id': 1, 'kind': kind, 'mine': mine, 'hidden': hidden},
      };

  test('a message counts, in a chat and in a group', () async {
    final frames = [
      {'type': 'message', 'match_id': 7, 'message': {'id': 1}},
      said(),
    ];
    expect(await hear(frames), frames);
    expect(service.unreadCount.value, 2);
  });

  test('one in a chat they muted arrives, and does not count', () async {
    final frames = [
      {'type': 'message', 'match_id': 7, 'quiet': true, 'message': {'id': 1}},
      {'type': 'message', 'match_id': 8, 'quiet': false, 'message': {'id': 2}},
    ];
    expect(await hear(frames), frames);
    expect(service.unreadCount.value, 1);
  });

  test('what is not one to read is passed on and does not count', () async {
    final frames = [
      {'type': 'match', 'match_id': 7},
      {'type': 'intro'},
      {'type': 'message_changed', 'match_id': 7, 'message_id': 1},
      {'type': 'group_message_changed', 'ref': 'g-1', 'message': {'id': 1}},
      {'type': 'group_changed', 'ref': 'g-1'},
      {'type': 'group_invite', 'ref': 'g-1'},
      {'type': ConnectService.ready},
      {'type': 'from a newer server'},
      said(mine: true),
      said(hidden: true),
      said(quiet: true),
      said(kind: 'system'),
      {'type': 'group_message', 'ref': 'g-1', 'message': 'odd'},
    ];
    expect(await hear(frames), frames);
    expect(service.unreadCount.value, 0);
  });

  test('a frame that is not one is dropped, and the next still arrives',
      () async {
    expect(await hear(['', 'x', '[]', '1', {'type': 'message'}]),
        [{'type': 'message'}]);
  });
}
