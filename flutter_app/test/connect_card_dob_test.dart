import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Since 2026-11-09 the server ignores the date of birth on a Connect card
/// whenever the account has one: the card's age always comes from the
/// account. So the card form shows the account's date read-only, with the
/// same "?" as Personal information, instead of a picker whose choice would
/// be thrown away. Accounts with no date yet keep the picker.
void main() {
  final src = File('lib/connect_page.dart')
      .readAsStringSync()
      .replaceAll('\r\n', '\n');
  final form = src.substring(src.indexOf('class _ProfileSetupFormState'));
  final dobBlock = form.substring(form.indexOf('// 6. DOB & Gender'),
      form.indexOf("_label('Gender')"));

  test('the card form reads the account date of birth', () {
    expect(form, contains("/api/app/user/"));
    expect(form, contains('_accountDob'));
  });

  test('with an account date the row is read-only with a "?" to Help', () {
    expect(dobBlock, contains('_accountDob != null'));
    expect(dobBlock, contains('Icons.help_outline_rounded'));
    expect(dobBlock, contains('HelpPage('));
    expect(dobBlock, contains('draft: dobChangeRequestDraft('));
  });

  test('the picker is only for accounts with no date yet', () {
    final picker = dobBlock.indexOf('showDatePicker');
    final guard = dobBlock.indexOf('_accountDob != null');
    expect(picker, greaterThan(guard),
        reason: 'the picker sits in the no-account-date branch');
  });

  test('the picker waits until the account date has been checked', () {
    final tap = dobBlock.substring(dobBlock.indexOf('onTap:'));
    expect(tap.indexOf('if (!_accountDobChecked) return;'),
        lessThan(tap.indexOf('showDatePicker')));
    expect(form, contains('_accountDobChecked = true'));
  });

  test("a card's stale date never replaces the account's", () {
    final latest = form.substring(form.indexOf('Future<void> _fetchLatest()'),
        form.indexOf('Future<void> _loadDp()'));
    expect(latest, contains("_accountDob == null && e['dob'] != null"));
  });
}
