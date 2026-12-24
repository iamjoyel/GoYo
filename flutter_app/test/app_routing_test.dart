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
    AppRouting.consumeSupport();
    AppRouting.consumeGroup();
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

  group('a notification that says more in its kind', () {
    /// As a push has it, whose type is one that older apps know, and as a bell
    /// row has it.
    for (final type in ['intro', 'admin']) {
      test('$type: a message in a group opens the group', () {
        expect(AppRouting.openFromNotification(type, null,
            kind: 'group_message', ref: 'g-1'), NotificationTarget.connect);
        expect(AppRouting.openGroupRef.value, 'g-1');
        expect(AppRouting.openChatsList.value, isFalse);
        AppRouting.consumeGroup();
        expect(AppRouting.openGroupRef.value, isNull);
      });

      test('$type: with no usable ref it opens the Chats list', () {
        for (final ref in <Object?>[null, '', 7, true]) {
          reset();
          expect(AppRouting.openFromNotification(type, null,
              kind: 'group_message', ref: ref), NotificationTarget.connect);
          expect(AppRouting.openGroupRef.value, isNull, reason: '$ref');
          expect(AppRouting.openChatsList.value, isTrue, reason: '$ref');
        }
      });

      test('$type: an invitation or a request opens the Chats list', () {
        // Not the group: they are not in it yet.
        for (final kind in ['group_invite', 'connection_request']) {
          reset();
          expect(AppRouting.openFromNotification(type, null,
              kind: kind, ref: 'g-1'), NotificationTarget.connect);
          expect(AppRouting.openGroupRef.value, isNull, reason: kind);
          expect(AppRouting.openChatsList.value, isTrue, reason: kind);
        }
      });
    }

    test('a shared trip opens its chat', () {
      expect(AppRouting.openFromNotification('message', '42', kind: 'trip'),
          NotificationTarget.connect);
      expect(AppRouting.openChatMatchId.value, 42);
    });

    test('an intro of a kind from a newer server is still an intro', () {
      expect(AppRouting.openFromNotification('intro', null, kind: 'new'),
          NotificationTarget.connect);
      expect(AppRouting.openChatsList.value, isTrue);
    });
  });

  group('a notification about a conversation with us', () {
    // One destination, two entry shapes. A push says so in its type; a bell
    // row cannot, because its type has to stay 'admin' for older builds that
    // would otherwise not show it at all (backend/main.py:7838).
    test('a push carries the ref in its data', () {
      final target = AppRouting.openFromNotification('support', null,
          ref: 'c-9');

      expect(target, NotificationTarget.support);
      expect(AppRouting.openSupportRef.value, 'c-9');
      expect(AppRouting.openChatMatchId.value, isNull);
      expect(AppRouting.openChatsList.value, isFalse);
    });

    test('a bell row says so in its payload kind', () {
      final target = AppRouting.openFromNotification('admin', null,
          kind: 'support_message', ref: 'general');

      expect(target, NotificationTarget.support);
      expect(AppRouting.openSupportRef.value, 'general');
      expect(AppRouting.openChatsList.value, isFalse);
    });

    test('a plain team notice still stays put and sets no ref', () {
      // The path that has shipped for months: an admin row with no kind at
      // all is the message itself. Sending it to a chat with us would be the
      // regression this whole discriminator exists to avoid.
      final target = AppRouting.openFromNotification('admin', 42);

      expect(target, NotificationTarget.stay);
      expect(AppRouting.openSupportRef.value, isNull);
      expect(AppRouting.openChatMatchId.value, isNull);
      expect(AppRouting.openChatsList.value, isFalse);
      expect(AppRouting.openTab.value, isNull);

      // Even one that happens to carry a ref: it is the kind that says this
      // row is a conversation, and a newer server may well put a ref on an
      // admin row of its own that this build knows nothing about.
      reset();
      expect(AppRouting.openFromNotification('admin', 42, ref: 'c-9'),
          NotificationTarget.stay);
      expect(AppRouting.openSupportRef.value, isNull);
    });

    test('an admin kind from a newer server stays put as well', () {
      // A ref is even present, so this is a refusal and not a lack of data.
      final target = AppRouting.openFromNotification('admin', null,
          kind: 'something_new', ref: 'c-9');

      expect(target, NotificationTarget.stay);
      expect(AppRouting.openSupportRef.value, isNull);
    });

    test('without a usable ref it stays put rather than guessing general', () {
      // Absent, null, empty, or not a string at all. Falling back to the
      // general conversation would put a reply about a case where nobody is
      // looking for it, so nothing is published and the notice stays open.
      for (final ref in <Object?>[null, '', 7, 4.5, true]) {
        reset();
        expect(AppRouting.openFromNotification('support', null, ref: ref),
            NotificationTarget.stay, reason: '$ref');
        expect(AppRouting.openSupportRef.value, isNull, reason: '$ref');

        reset();
        expect(
            AppRouting.openFromNotification('admin', null,
                kind: 'support_message', ref: ref),
            NotificationTarget.stay,
            reason: '$ref');
        expect(AppRouting.openSupportRef.value, isNull, reason: '$ref');
      }
    });

    test('the intent is consumed once', () {
      AppRouting.openFromNotification('support', null, ref: 'c-9');
      expect(AppRouting.openSupportRef.value, 'c-9');

      AppRouting.consumeSupport();

      // A rebuild reads the same notifier, so a ref left behind here would
      // send somebody back into the conversation they just left.
      expect(AppRouting.openSupportRef.value, isNull);
    });

    test('every other notification leaves the support intent alone', () {
      for (final type in <String?>[
        'match', 'message', 'intro', 'place_rejected', 'something_new', null
      ]) {
        reset();
        AppRouting.openFromNotification(type, 42);

        expect(AppRouting.openSupportRef.value, isNull, reason: '$type');
      }
    });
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

  test('a connection that began with a link to a trip opens the trip', () {
    addTearDown(AppRouting.takeTrip);
    expect(AppRouting.openFromNotification('match', '7', tripRef: 't-1'),
        NotificationTarget.sharedTrip);
    expect(AppRouting.openChatMatchId.value, isNull);
    expect(AppRouting.takeTrip(), 't-1');
    expect(AppRouting.takeTrip(), isNull);
    for (final odd in [null, '', 7]) {
      expect(AppRouting.openFromNotification('match', '7', tripRef: odd),
          NotificationTarget.connect);
      expect(AppRouting.openChatMatchId.value, 7);
      AppRouting.consumeChat();
    }
    // Only a new connection carries one.
    expect(AppRouting.openFromNotification('message', '7', tripRef: 't-1'),
        NotificationTarget.connect);
    AppRouting.consumeChat();
    expect(AppRouting.takeTrip(), isNull);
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
