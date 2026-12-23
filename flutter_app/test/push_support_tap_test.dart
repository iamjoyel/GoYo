// Covers what a tapped phone push does with the data block the server built.
//
// A push tap and a bell tap both go through AppRouting.openFromNotification,
// but only the push has to read FCM's data map first, and that map is the one
// place a support conversation's ref can be dropped on the floor. The
// fixtures here are the exact shapes `build_message` can produce
// (backend/push_service.py:130-159): `type` always, `match_id` only when the
// payload has one, and `ref` only for a support push whose `_support_ref`
// found one -- so a support push with no ref is a shape production really
// sends, not a hypothetical.
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter_app/services/app_routing.dart';
import 'package:flutter_app/services/push_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final push = PushService.instance;

  // Both the intents and the tab live on statics, so a value one tap left
  // behind would let the next pass for the wrong reason -- which is also the
  // bug the "two taps in a row" case below is looking for.
  void reset() {
    AppRouting.consumeChat();
    AppRouting.consumeChatsList();
    AppRouting.consumeTab();
    AppRouting.consumeSupport();
    AppRouting.consumeGroup();
  }

  setUp(reset);
  tearDown(reset);

  /// A tap on a push whose data block is [data]. Nothing but `data` is read,
  /// and the notification itself is drawn by the system, so the rest of the
  /// message is left off rather than filled in with invented values.
  void tap(Map<String, dynamic> data) =>
      push.openTappedForTest(RemoteMessage(data: data));

  test('a group push opens the group, whatever its type says', () {
    tap({'type': 'intro', 'kind': 'group_message', 'ref': 'g-1'});

    expect(AppRouting.openGroupRef.value, 'g-1');
    expect(AppRouting.openTab.value, NotificationTarget.connect);
  });

  test('a push for an invitation or a request opens the Chats list', () {
    for (final kind in ['group_invite', 'connection_request']) {
      reset();
      tap({'type': 'intro', 'kind': kind});

      expect(AppRouting.openChatsList.value, isTrue, reason: kind);
      expect(AppRouting.openTab.value, NotificationTarget.connect,
          reason: kind);
    }
  });

  group('a support push', () {
    test('opens the conversation it names', () {
      tap({'type': 'support', 'ref': 'c-9'});

      expect(AppRouting.openSupportRef.value, 'c-9');
      expect(AppRouting.openTab.value, NotificationTarget.support);
      // Support is its own target precisely so it cannot be served by the
      // chat intents; a ref arriving as a match id would open a traveller's
      // conversation instead of ours.
      expect(AppRouting.openChatMatchId.value, isNull);
      expect(AppRouting.openChatsList.value, isFalse);
    });

    test('with no ref it asks for nothing at all', () {
      // `_support_ref` returning None leaves `ref` out of the data block
      // (backend/push_service.py:155-159). There is nothing to open, and falling
      // back to the general thread would file a reply about somebody's own
      // case where nobody is looking for it.
      tap({'type': 'support'});

      expect(AppRouting.openSupportRef.value, isNull);
      expect(AppRouting.openTab.value, isNull);
    });

    test('a ref that is not a string is refused, not stringified', () {
      // Not a shape FCM can deliver -- it rejects a message whose data holds
      // a non-string with a 400 -- so this pins the pass-through itself: the
      // ref is handed over untouched, leaving AppRouting's guard able to tell
      // an opaque name from a value this build cannot make sense of. A
      // `.toString()` here would quietly turn 9 into the ref 'c-9' is not.
      tap({'type': 'support', 'ref': 9});

      expect(AppRouting.openSupportRef.value, isNull);
      expect(AppRouting.openTab.value, isNull);
    });
  });

  group('the pushes that already worked', () {
    test('a message still opens its chat', () {
      // The regression adding `ref` could most easily cause: the match id is
      // read from the same map, two lines up.
      tap({'type': 'message', 'match_id': '42'});

      expect(AppRouting.openChatMatchId.value, 42);
      expect(AppRouting.openTab.value, NotificationTarget.connect);
      expect(AppRouting.openSupportRef.value, isNull);
    });

    test('a team notice changes nothing', () {
      tap({'type': 'team'});

      expect(AppRouting.openTab.value, isNull);
      expect(AppRouting.openSupportRef.value, isNull);
      expect(AppRouting.openChatMatchId.value, isNull);
      expect(AppRouting.openChatsList.value, isFalse);
    });
  });

  test('a second tap cannot inherit the first tap ref', () {
    tap({'type': 'support', 'ref': 'c-9'});
    expect(AppRouting.openSupportRef.value, 'c-9');
    // The shell clears the intent when it arrives; a tap behind it must not
    // find the old ref waiting.
    AppRouting.consumeSupport();
    AppRouting.consumeTab();

    tap({'type': 'message', 'match_id': '42'});

    expect(AppRouting.openSupportRef.value, isNull);
    expect(AppRouting.openChatMatchId.value, 42);
    expect(AppRouting.openTab.value, NotificationTarget.connect);
  });
}
