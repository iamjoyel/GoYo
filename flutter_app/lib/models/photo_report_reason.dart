import 'package:flutter/material.dart';

/// One reason a traveller can give for reporting someone else's spot photo.
class PhotoReportReason {
  /// What the server stores (PHOTO_REPORT_REASONS in backend/main.py). Never
  /// renamed once it has shipped.
  final String key;
  final String label;
  final IconData icon;

  const PhotoReportReason(this.key, this.label, this.icon);
}

/// The whole list, in the order it is shown (owner request, 2026-12-03). The
/// server refuses a reason that is not on its own copy; a test on each side
/// pins the keys.
const List<PhotoReportReason> kPhotoReportReasons = [
  PhotoReportReason('wrong_place', 'Wrong place', Icons.wrong_location_rounded),
  PhotoReportReason(
      'poor_quality', 'Poor image quality', Icons.blur_on_rounded),
  PhotoReportReason('explicit', 'Pornography or explicit content',
      Icons.no_adult_content_rounded),
  PhotoReportReason('hate_violence', 'Hate speech or graphic violence',
      Icons.gpp_bad_rounded),
  PhotoReportReason('spam', 'Spam', Icons.report_gmailerrorred_rounded),
  PhotoReportReason(
      'legal', 'Copyright or legal issue', Icons.copyright_rounded),
];
