import 'package:flutter/material.dart';

import '../models/photo_report_reason.dart';
import 'support_service.dart';

/// The reasons the report sheet offers, from GET /api/app/report-categories
/// (via [SupportService.reportCategories]): the enabled categories, in the
/// order admins set them.
///
/// Falls back to [kPhotoReportReasons] for any failure, because reporting a
/// photo must not depend on this call -- an empty sheet is a dead end the
/// traveller cannot act on, and the shipped six are what the server accepts
/// when no admin has changed anything. The same goes for a 200 with no
/// reasons in it: the admin route refuses to switch off the last enabled
/// category, so an empty list says far more about the answer than about the
/// admins' intentions.
///
/// Not cached. A report sheet is opened rarely enough that one request is
/// cheaper than wondering whether a renamed category has reached the phone.
Future<List<PhotoReportReason>> fetchReportReasons() async {
  const service = SupportService();
  final List<SupportCategory> categories;
  try {
    categories = await service.reportCategories();
  } on SupportFailure {
    return _shipped();
  }
  if (categories.isEmpty) return _shipped();
  return [for (final c in categories) _reasonFor(c)];
}

/// One server category as something the sheet can draw.
///
/// The label is the server's and the icon is ours: admins can rename a
/// category, so looking the whole [PhotoReportReason] up by key -- the
/// obvious implementation -- would quietly keep showing the shipped wording
/// long after it stopped being true. Only the icon is taken from the shipped
/// list, and a key this build has never heard of gets a plain flag rather
/// than being dropped, which is how a category added after this release still
/// reaches the sheet.
PhotoReportReason _reasonFor(SupportCategory category) =>
    PhotoReportReason(category.key, category.label, _iconFor(category.key));

/// The shipped reasons as a list of their own. A copy, because the success
/// path hands back a fresh list and a caller that sorted or appended to it
/// would otherwise throw on the failure path alone -- the one hardest to
/// reach by hand.
List<PhotoReportReason> _shipped() => List.of(kPhotoReportReasons);

IconData _iconFor(String key) {
  for (final shipped in kPhotoReportReasons) {
    if (shipped.key == key) return shipped.icon;
  }
  return Icons.flag_outlined;
}
