import 'dart:io';

import 'package:flutter_app/personal_info_page.dart';
import 'package:flutter_test/flutter_test.dart';

/// A date of birth is the account's for good once set (report, 2026-11-09:
/// clearing it let an under-18 account into Connect). Personal information
/// shows it with a "?" that opens Help with the request already written, so a
/// genuine mistake goes to support instead of an edit.
void main() {
  String read(String path) =>
      File(path).readAsStringSync().replaceAll('\r\n', '\n');

  group('the request Help opens with', () {
    test('names the account and the date to change', () {
      final draft = dobChangeRequestDraft(
          email: 'ada@example.com', currentDob: '2010-04-12');
      expect(draft, contains('ada@example.com'));
      expect(draft, contains('2010-04-12'));
      expect(draft.toLowerCase(), contains('date of birth'));
      expect(draft, contains('Correct date of birth:'));
    });

    test('says so when there is no date on the account', () {
      final draft =
          dobChangeRequestDraft(email: 'ada@example.com', currentDob: '');
      expect(draft, contains('not set'));
    });
  });

  group('Personal information', () {
    final src = read('lib/personal_info_page.dart');
    final dob = src.substring(src.indexOf('Widget _buildDobSection()'),
        src.indexOf('Widget _buildGenderSection()'));

    test('the date of birth has no picker and no edit or add button', () {
      expect(dob, isNot(contains('showDatePicker')));
      expect(dob, isNot(contains("'Edit'")));
      expect(dob, isNot(contains("'Add'")));
      expect(src, isNot(contains('_isEditingDob')));
    });

    test('its "?" opens Help with the request written', () {
      expect(dob, contains('Icons.help_outline_rounded'));
      expect(dob, contains('HelpPage('));
      expect(dob, contains('draft: dobChangeRequestDraft('));
    });

    test('the other fields keep their own editors', () {
      expect(src, contains('_isEditingPhone'));
      expect(src, contains('_isEditingGender'));
    });
  });

  /// This used to read `_input.text = widget.draft`, the line that filled the
  /// composer Get help drew itself. That composer is gone: the hand-rolled
  /// support thread under the FAQ became GoYo Chat Support, and the draft is
  /// now carried to the chat's own composer instead. The intent is unchanged
  /// and so is what is pinned -- that a "?" beside a date of birth reaches
  /// support with the request already written -- so the assertion moved to
  /// the line that carries it today: the hand-over that passes `draft` into
  /// SupportChatPage. Drop `draft:` there and the request arrives as an empty
  /// box. The behaviour itself is pumped in help_page_support_test.dart,
  /// which reads the words back out of the chat's field.
  test('Help hands the draft to the support chat', () {
    final help = read('lib/help_page.dart');
    expect(help, contains('this.draft'));
    expect(help, contains("SupportChatPage(ref: 'general', draft: draft)"));
  });
}
