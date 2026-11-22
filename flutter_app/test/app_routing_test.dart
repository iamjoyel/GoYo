// Covers where a tapped notification leads.
//
// The same notification can now be tapped in two places: the bell on the Home
// tab and the phone's own notification shade. If each kept its own idea of
// where "message" goes, one of them would eventually open the wrong screen,
// so both ask AppRouting.openFromNotification. Push data arrives from FCM as
// strings, which is why a match id of "42" has to count as 42.
import 'package:flutter_app/services/app_routing.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // The intents are static, so a value left behind by one case would make the
  // next one pass or fail for the wrong reason.
  void reset() {
    AppRouting.consumeChat();
    AppRouting.consumeChatsList();
    AppRouting.consumeTab();
  }

  setUp(reset);
  tearDown(reset);

  group('chat notifications open the conversation', () {
    test('a message with an int match id sets the chat', () {
      final target = AppRouting.openFromNotification('message', 7);

      expect(target, NotificationTarget.connect);
      expect(AppRouting.openChatMatchId.value, 7);
      expect(AppRouting.openChatsList.value, isFalse);
    });

    test('a new match goes to its conversation the same way', () {
      final target = AppRouting.openFromNotification('match', 12);

      expect(target, NotificationTarget.connect);
      expect(AppRouting.openChatMatchId.value, 12);
      expect(AppRouting.openChatsList.value, isFalse);
    });

    test('a match id sent as a string still opens that chat', () {
      // FCM data values are always strings.
      final target = AppRouting.openFromNotification('message', '42');

      expect(target, NotificationTarget.connect);
      expect(AppRouting.openChatMatchId.value, 42);
      expect(AppRouting.openChatsList.value, isFalse);
    });

    test('without a usable match id it falls back to the Chats list', () {
      for (final id in <Object?>[null, '', 'abc', 4.5]) {
        reset();
        final target = AppRouting.openFromNotification('message', id);

        expect(target, NotificationTarget.connect, reason: '$id');
        expect(AppRouting.openChatMatchId.value, isNull, reason: '$id');
        expect(AppRouting.openChatsList.value, isTrue, reason: '$id');
      }
    });
  });

  test('an intro sets the chats list', () {
    // There is no conversation yet, only a request waiting in the list.
    final target = AppRouting.openFromNotification('intro', 9);

    expect(target, NotificationTarget.connect);
    expect(AppRouting.openChatsList.value, isTrue);
    expect(AppRouting.openChatMatchId.value, isNull);
  });

  test('a rejected place goes to the profile and sets no chat intent', () {
    final target = AppRouting.openFromNotification('place_rejected', null);

    expect(target, NotificationTarget.profile);
    expect(AppRouting.openChatMatchId.value, isNull);
    expect(AppRouting.openChatsList.value, isFalse);
    expect(AppRouting.openTab.value, isNull);
  });

  test('team notices and unknown types stay put and set nothing', () {
    // A notice is the message itself; there is nowhere else to go. An unknown
    // type comes from a newer server than this app, and guessing is worse.
    for (final type in <String?>['admin', 'something_new', null]) {
      reset();
      final target = AppRouting.openFromNotification(type, 42);

      expect(target, NotificationTarget.stay, reason: '$type');
      expect(AppRouting.openChatMatchId.value, isNull, reason: '$type');
      expect(AppRouting.openChatsList.value, isFalse, reason: '$type');
      expect(AppRouting.openTab.value, isNull, reason: '$type');
    }
  });

  group('the open-tab intent', () {
    test('mapping a notification does not switch tabs by itself', () {
      // The bell already calls the shell directly; only a push tap, which
      // arrives with no page to call, publishes a tab.
      AppRouting.openFromNotification('message', 42);

      expect(AppRouting.openTab.value, isNull);
    });

    test('consumeTab clears it', () {
      AppRouting.openTab.value = NotificationTarget.connect;
      AppRouting.consumeTab();

      expect(AppRouting.openTab.value, isNull);
    });
  });

  test('no notification type leads to the share-link Explore target', () {
    for (final type in ['match', 'message', 'intro', 'place_rejected', 'team', 'explore', null]) {
      expect(AppRouting.openFromNotification(type, 1),
          isNot(NotificationTarget.explore), reason: '$type');
    }
    AppRouting.consumeChat();
    AppRouting.consumeChatsList();
  });
}
