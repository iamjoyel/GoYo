import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_app/api_config.dart';
import 'package:flutter_app/connect_page.dart';

/// The deck only began downloading a card's photo when that card came to the
/// front, so every swipe waited on the network. It now puts the next two
/// cards' photos on disk ahead of them, as the medium copy the card paints.
void main() {
  final cdn = ApiConfig.mediaBase;

  Map<String, dynamic> card(String? main) => {
        'images': {'main': main},
      };

  test('the next two cards, as the medium copy the card reads', () {
    final deck = [
      card('/uploads/a.jpg'),
      card('/uploads/b.jpg'),
      card('/uploads/c.jpg'),
      card('/uploads/d.jpg'),
    ];
    expect(ProfileCard.aheadUrls(deck, 0),
        ['$cdn/b_md.webp', '$cdn/c_md.webp']);
    expect(ProfileCard.aheadUrls(deck, 2), ['$cdn/d_md.webp'],
        reason: 'the end of the deck');
    expect(ProfileCard.aheadUrls(deck, 3), isEmpty);
  });

  test('a card with no photo, or an odd shape, is skipped', () {
    final deck = [
      card('/uploads/a.jpg'),
      card(null),
      {'images': null},
      card('/uploads/d.jpg'),
    ];
    expect(ProfileCard.aheadUrls(deck, 0), isEmpty);
    expect(ProfileCard.aheadUrls(deck, 1), ['$cdn/d_md.webp']);
  });

  test('every change to the deck warms what comes next', () {
    final src = File('lib/connect_page.dart')
        .readAsStringSync()
        .replaceAll('\r\n', '\n');
    final start = src.indexOf('class _DiscoverViewState');
    final end = src.indexOf('\nclass ', start + 1);
    final deck = src.substring(start, end);
    // Loaded, swiped, undone, blocked, reported: five places.
    expect('_warmAhead();'.allMatches(deck).length, greaterThanOrEqualTo(5));
    final advances = '_index++;'.allMatches(deck).length;
    expect(advances, 3);
  });
}
