import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Explore's typo-tolerant search is a few lines of wiring around two pure
/// helpers (tested in explore_search_test.dart). Nothing else would notice if
/// one of these lines went: the clear button once left old ranks ordering the
/// full list, and was caught only by reading the code.
void main() {
  final s = File('lib/explore_page.dart')
      .readAsStringSync()
      .replaceAll('\r\n', '\n');

  /// The body of `name`, from its signature to the closing brace.
  String body(String name) {
    final start = s.indexOf(name);
    expect(start, isNonNegative, reason: '$name not found');
    final open = s.indexOf('{', start);
    var depth = 0;
    for (var i = open; i < s.length; i++) {
      if (s[i] == '{') depth++;
      if (s[i] == '}' && --depth == 0) return s.substring(start, i + 1);
    }
    fail('$name is never closed');
  }

  test('typing asks the server once typing pauses', () {
    expect(s, contains('_scheduleFuzzySearch(value);'),
        reason: 'onChanged no longer requests typo-tolerant matches');
    expect(body('void _scheduleFuzzySearch('), contains('_searchDebounce?.cancel()'),
        reason: 'every keystroke would send its own request');
  });

  test('every way of clearing the search drops the old ranks', () {
    final clears = RegExp(r"_searchQuery = ''").allMatches(s).length;
    final drops = RegExp(r'_searchRanks = null').allMatches(s).length;
    expect(clears, greaterThan(0));
    expect(drops, greaterThanOrEqualTo(clears),
        reason: 'a cleared search kept ordering the whole list by old scores');
  });

  test('a reply to text no longer in the field is dropped', () {
    expect(body('Future<void> _fuzzySearch('),
        contains('isStaleAreaResponse(term, _searchController.text)'));
  });

  test('the request asks for every match the list can show', () {
    expect(body('Future<void> _fuzzySearch('), contains("'limit'"),
        reason: 'the server default (50) would cap the list and the pins');
  });

  test('a failed typo check is not reported as "no match"', () {
    // Offline, "calt hlil" found nothing by prefix and the screen said
    // "No places match your search." -- a network failure stated as a fact
    // about the spots (recurring bug shape 2).
    final fetch = body('Future<void> _fuzzySearch(');
    expect(RegExp(r'_fuzzyFailed = true').allMatches(fetch).length, 2,
        reason: 'both a refused reply and an exception must mark it');
    expect(s, contains("couldn't check for typos"));
    expect(s, contains('_fuzzyFailed = false; // a new question'));
  });

  test('Enter and dispose cancel a pending request', () {
    expect(body('Future<void> _searchNearby('),
        contains('_searchDebounce?.cancel()'));
    expect(body('void dispose()'), contains('_searchDebounce?.cancel()'));
  });
}
