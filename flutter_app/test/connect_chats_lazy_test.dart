import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Connect built its Chats sub-tab with the page, and the Chats view sent
/// three GETs one after another (matches, intros, likes) the moment Connect
/// opened, for someone who may only ever swipe Discover. It is now built the
/// first time Chats is shown, and the three go out side by side.
void main() {
  final src = File('lib/connect_page.dart')
      .readAsStringSync()
      .replaceAll('\r\n', '\n');

  String slice(String from, String to) {
    final start = src.indexOf(from);
    expect(start, isNonNegative, reason: '$from not found');
    final end = src.indexOf(to, start);
    expect(end, isNonNegative, reason: '$to not found after $from');
    return src.substring(start, end);
  }

  test('the Chats view is built only once Chats has been shown', () {
    final views = RegExp(r'_ChatsView\(key: _chatsKey').allMatches(src);
    expect(views.length, 1);
    final at = views.single.start;
    final before = src.substring(at - 120, at);
    expect(before, contains('_chatsOpened'),
        reason: 'behind the sticky flag, not built with the page');
    // Set where the sub-page is read for the stack, as the shell does for
    // its tabs, so every way into Chats (tap, match, push) counts.
    expect(src, contains('if (_subPage == 1) _chatsOpened = true;'));
  });

  test("the three lists are asked for side by side", () {
    final refresh =
        slice('class _ChatsViewState', 'Widget build(BuildContext context)');
    final body = refresh.substring(refresh.indexOf('Future<void> refresh()'));
    expect(body, contains('Future.wait('));
    expect('await http.get('.allMatches(body).length, 0,
        reason: 'one after another, the list waited on the sum of three');
  });
}
