import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Group chats and shared trips in the Privacy Policy and the Terms, in the
/// words the owner approved on 2026-12-24. Each passage must be in the app's
/// copy (legal_pages.dart) and the website's (legalContent.js), word for word,
/// because a traveller can read either.
void main() {
  String read(String path) => File(path)
      .readAsStringSync()
      .replaceAll('\r\n', '\n')
      .replaceAll('’', "'");

  final app = read('lib/legal_pages.dart');
  final site = read('../GoYo website/frontend/src/lib/legalContent.js');

  const both = [
    // Voice notes
    'It is encrypted on your device before it is sent. As with your messages, '
        'we hold the key, so we are technically able to play it back, and we do '
        'so only where we must, such as investigating a report or complying with '
        'a legal obligation.',
    // Privacy, what we collect
    'Group chats: if you create or join a group, we store its name and photo, '
        'who is in it and who runs it, the invitations sent and how they were '
        'answered, and the messages sent in it. Everyone in a group sees your '
        'first name and your profile or Connect photo. Group messages are '
        'encrypted with a key that belongs to the group, and we hold that key in '
        'the same way as for your other chats. The name and photo of a group are '
        'not encrypted.',
    'Trips you share: when you share a trip in a chat, we store a copy of it '
        'as it was at that moment: its title, dates, places and route. The copy '
        'is not encrypted, so that we can show it to the people in that chat. It '
        'never includes your budget, your dietary or accessibility needs, who you '
        'travel with or your interests, and it includes where you are staying and '
        'the time of each stop only if you choose so. You can stop sharing at any '
        'time, but a copy that somebody has already saved on their phone stays '
        'with them.',
    // Privacy, data retention
    'When you leave a group, the messages you sent and the trips you shared '
        'stay in it. Delete a message or stop sharing a trip first if you do not '
        'want that. A group that has been closed is erased, with its messages and '
        'photo, 30 days later. A trip you stop sharing is deleted 30 days later. '
        'If a group, a message or a shared trip was reported, the report is kept, '
        'with a copy of what was reported, so that our moderators can deal with '
        'it.',
    // Added with kept chats and links to trips, approved the same day
    'If you leave a group, or are removed from it, you keep a '
        'read-only copy of the chat up to that moment until you delete '
        'it. Others who leave keep theirs. When the last person leaves, '
        'the group and its messages are erased 30 days later.',
    'You can also make a link to a trip and send it outside GoYo. '
        'The link and its page show nothing about the trip. A GoYo '
        'member who opens it sees your first name and photo and can ask '
        'to connect; the trip opens only for people you are connected '
        'with. A link works for 30 days or until you stop it.',
    // Added with the picture that goes with a link, approved the same day
    'On Android the app sends a picture of the trip card along with the link. '
        'It shows the title, place, dates and photo of the trip to anyone who '
        'receives it, and they can pass it on.',
    // Terms, Connect
    'You can chat in groups of up to 50 people. Only the people who run a '
        'group can invite others, and you decide whether to join. The people who '
        'run a group can remove members and delete messages. We may rename or '
        'close a group, or remove its photo, if it breaks our community rules. Do '
        'not use a name that suggests a group is run by GoYo.',
  ];

  for (final s in both) {
    test('both say: ${s.substring(0, 40)}…', () {
      expect(app, contains(s), reason: 'legal_pages.dart');
      expect(site, contains(s), reason: 'legalContent.js');
    });
  }

  test('the account deletion page says what happens to groups', () {
    expect(
        site,
        contains('Your groups: you are removed from every group, the messages you sent '
            'in them are emptied, any group photo you added is removed, and the '
            'trips you shared are deleted. The groups themselves stay for the '
            'other people in them. A trip that somebody saved on their phone '
            'before then stays with them.'));
  });

  test('neither says that a voice note cannot be played back', () {
    for (final doc in [app, site]) {
      expect(doc, isNot(contains('cannot play back')));
    }
  });
}
