import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:image_picker/image_picker.dart';

import '../api_config.dart';
import '../widgets/photo_check_popover.dart';
import 'json_body.dart';
import 'photo_crop.dart';
import 'photo_safety.dart';
import 'secure_http.dart' as http;

/// The most visit photos one traveller can hold at one spot. The server
/// enforces it (400 past it); the spot card hides its add button here.
const int kVisitPhotoLimit = 3;

/// How long an upload may take. Longer than a plain request: a phone photo
/// on a weak connection is several hundred kilobytes going up.
const Duration _uploadTimeout = Duration(seconds: 60);

/// Visit photos: the pictures a traveller adds to a spot they completed, and
/// can then replace or delete. One implementation for every host of the spot
/// card (Explore's and the standalone deps used to carry a copy each).
///
/// Every change reports its own outcome through `snack` and returns whether
/// the server said yes. A cancelled pick is a change of mind: false, and
/// nothing said.

/// The spot's visit photos, newest first, or null when they could not be
/// loaded. Null is not "none": the card keeps what it already shows.
Future<List<Map<String, dynamic>>?> fetchVisitPhotos(int placeId) async {
  try {
    final res = await http.get(
      Uri.parse('${ApiConfig.baseUrl}/api/app/places/$placeId/photos'),
    );
    if (res.statusCode == 200) {
      final decoded = json.decode(res.body);
      // Built here, inside the try: a lazy cast would throw later, in build.
      if (decoded is List) {
        return decoded.whereType<Map<String, dynamic>>().toList();
      }
    }
  } catch (_) {}
  return null;
}

/// Whether [photo] is the traveller's own, and so theirs to replace or
/// delete. The server says so in `mine`; a server from before that field
/// echoed the address on the caller's own photos only.
bool isOwnVisitPhoto(Map<String, dynamic> photo, String userEmail) {
  final mine = photo['mine'];
  if (mine is bool) return mine;
  return userEmail.isNotEmpty && photo['user_email'] == userEmail;
}

/// What the traveller is told when a photo went up but waits for review.
const String _heldMessage =
    'Photo added. Other travellers will see it once GoYo has checked it.';

/// Pick, crop, check and add a photo of [placeId].
Future<bool> addVisitPhoto(
  int placeId,
  String userEmail,
  void Function(String message) snack,
) async {
  final bytes = await _pickCropped(snack);
  if (bytes == null) return false;
  final safety = await PhotoSafety.check(bytes);
  if (safety.verdict == SafetyVerdict.rejected) {
    snack(PhotoSafety.refusedMessage);
    return false;
  }
  final request = http.MultipartRequest(
    'POST',
    Uri.parse('${ApiConfig.baseUrl}/api/app/places/$placeId/photos'),
  )..fields['user_email'] = userEmail;
  final body = await _send(
    request,
    bytes,
    snack,
    safety: safety,
    done: 'Photo added!',
    held: _heldMessage,
    failed: "Couldn't add that photo. Check your connection and try again.",
  );
  return body != null;
}

/// The gallery's multi-pick, as a seam tests stand in for. Resized and
/// re-encoded by the picker (there is no crop step for several at once), so
/// what uploads is a JPEG under the server's size limit.
///
/// Deliberately not `@visibleForTesting`: the report page picks its evidence
/// through this too (photo_report_page.dart), so the annotation would be a
/// false statement about who may call it, and the one `ignore` in lib/ that
/// silences a real analyzer diagnostic rather than one of our own token
/// tests. What keeps a real `ImagePicker` out of a test run is the field
/// being lazy, not the annotation.
Future<List<XFile>> Function({required int limit}) multiPickSeam =
    ({required int limit}) => ImagePicker().pickMultiImage(
          limit: limit,
          maxWidth: 1600,
          maxHeight: 1600,
          imageQuality: 85,
        );

/// Add photos of [placeId], as many at once as [slotsLeft] allows (owner
/// request, 2026-11-27). One slot left is the usual pick, crop and check;
/// more lets the traveller pick several, which [PhotoCheckPopover] checks
/// one by one on the phone before uploading the ones that pass.
Future<bool> addVisitPhotos(
  BuildContext context,
  int placeId,
  int slotsLeft,
  String userEmail,
  void Function(String message) snack,
) async {
  if (slotsLeft < 2 || kIsWeb) return addVisitPhoto(placeId, userEmail, snack);
  final List<XFile> picked;
  try {
    picked = await multiPickSeam(limit: slotsLeft);
  } catch (e) {
    snack(PhotoCrop.failureMessage(e));
    return false;
  }
  if (picked.isEmpty || !context.mounted) return false;
  // Some pickers ignore the limit; the spot still holds only so many.
  if (picked.length > slotsLeft) {
    snack('Only $slotsLeft more ${slotsLeft == 1 ? 'photo fits' : 'photos fit'} '
        'at this spot, so the first $slotsLeft were kept.');
  }
  final files = picked.take(slotsLeft).toList();
  final uploaded = await PhotoCheckPopover.show(
    context: context,
    photos: [
      for (final f in files)
        PickedPhoto(
          read: f.readAsBytes,
          thumbnail: f.path.isEmpty
              ? null
              : ResizeImage(FileImage(File(f.path)), width: 160),
        ),
    ],
    upload: (bytes, safety) =>
        uploadCheckedVisitPhoto(placeId, userEmail, bytes, safety),
  );
  return uploaded > 0;
}

/// Upload one photo the check let through, saying nothing: the popover
/// shows how it went.
Future<PhotoUploadResult> uploadCheckedVisitPhoto(
  int placeId,
  String userEmail,
  Uint8List bytes,
  SafetyResult safety,
) async {
  final request = http.MultipartRequest(
    'POST',
    Uri.parse('${ApiConfig.baseUrl}/api/app/places/$placeId/photos'),
  )..fields['user_email'] = userEmail;
  final verdict = safety.clientVerdict;
  if (verdict != null) request.fields['client_verdict'] = verdict;
  request.files
      .add(http.MultipartFile.fromBytes('file', bytes, filename: 'visit.jpg'));
  try {
    final streamed =
        await http.pinnedClient.send(request).timeout(_uploadTimeout);
    final res =
        await http.Response.fromStream(streamed).timeout(_uploadTimeout);
    if (res.statusCode == 200) {
      final body = decodeJsonMap(res.body) ?? const {};
      return PhotoUploadResult(ok: true, held: body['review'] == true);
    }
    final detail = detailFrom(res.body);
    return PhotoUploadResult(
        ok: false, error: detail.isNotEmpty ? detail : null);
  } catch (_) {
    return const PhotoUploadResult(
        ok: false,
        error: "Couldn't upload. Check your connection and try again.");
  }
}

/// Pick, crop and put a new file in place of photo [photoId]. The old photo
/// stays until the server has the new one. Returns the new image path, or
/// null when nothing was replaced (cancelled, refused or failed); the card
/// shows the new path at once rather than waiting on a reload that may fail.
Future<String?> replaceVisitPhoto(
  int placeId,
  int photoId,
  void Function(String message) snack,
) async {
  final bytes = await _pickCropped(snack);
  if (bytes == null) return null;
  final safety = await PhotoSafety.check(bytes);
  if (safety.verdict == SafetyVerdict.rejected) {
    snack(PhotoSafety.refusedMessage);
    return null;
  }
  final request = http.MultipartRequest(
    'PUT',
    Uri.parse('${ApiConfig.baseUrl}/api/app/places/$placeId/photos/$photoId'),
  );
  final body = await _send(
    request,
    bytes,
    snack,
    safety: safety,
    done: 'Photo replaced',
    held: 'Photo replaced. Other travellers will see it once GoYo has '
        'checked it.',
    failed: "Couldn't replace that photo. Check your connection and try "
        'again.',
  );
  if (body == null) return null;
  final url = body['image_url'];
  return url is String ? url : '';
}

/// Delete photo [photoId]. The caller has already asked for confirmation.
Future<bool> deleteVisitPhoto(
  int placeId,
  int photoId,
  void Function(String message) snack,
) async {
  try {
    final res = await http.delete(
      Uri.parse('${ApiConfig.baseUrl}/api/app/places/$placeId/photos/$photoId'),
    );
    if (res.statusCode == 200) {
      snack('Photo deleted');
      return true;
    }
    final detail = detailFrom(res.body);
    snack(detail.isNotEmpty ? detail : "Couldn't delete that photo.");
  } catch (_) {
    snack("Couldn't delete that photo. Check your connection and try again.");
  }
  return false;
}

/// What the server gives back when a report is in: the case the traveller
/// can follow, the GoYo Chat Support conversation it opened, and where the
/// case stands.
///
/// A photo already reported is a report that is in too, but the server says
/// nothing then about the case holding it, so every ref is null. A receipt
/// therefore means "the report is in"; the refs are what the caller can show
/// on top of that.
class PhotoReportReceipt {
  /// The reference the traveller sees and can quote, e.g. `GY-7K2M4Q`.
  final String? caseRef;

  /// The conversation to open in GoYo Chat Support, or null when the case
  /// has none yet.
  final String? conversationRef;

  /// Where the case stands, in the server's own words ('Received').
  final String? statusLabel;

  const PhotoReportReceipt({
    this.caseRef,
    this.conversationRef,
    this.statusLabel,
  });
}

/// What a photo report is sent through. Swappable for tests; in production
/// the one pinned client, so the Bearer token and API telemetry still apply.
/// A library field is built on first read, so a test that swaps it first
/// never builds the real one.
@visibleForTesting
http.Client reportClient = http.pinnedClient;

/// Report someone else's photo [photoId] to GoYo's admins, for [reason] (a
/// [PhotoReportReason.key]), with whatever the traveller wrote in
/// [description] and the evidence they attached as [fileTokens]. An admin
/// can answer: the reply arrives in the traveller's bell.
///
/// [clientRef] names this attempt. The server hands the same receipt back
/// for a second report carrying the same one, so an answer lost on a weak
/// connection costs the traveller nothing; without it the retry would come
/// back 409 and the case it opened would be out of reach.
///
/// The receipt when the report is in (or was already), or null when nothing
/// was reported -- which is said either way. A field the caller left out is
/// left out of the body, so a one-tap report still sends a reason alone.
Future<PhotoReportReceipt?> reportVisitPhoto(
  int placeId,
  int photoId,
  String reason,
  void Function(String message) snack, {
  String? description,
  List<String>? fileTokens,
  String? clientRef,
}) async {
  try {
    final res = await reportClient.post(
      Uri.parse(
          '${ApiConfig.baseUrl}/api/app/places/$placeId/photos/$photoId/report'),
      headers: {'Content-Type': 'application/json'},
      body: json.encode({
        'reason': reason,
        // Null-aware entries: a field the caller left out is left out of
        // the body, rather than sent as a null the server has to read.
        'description': ?description,
        'file_tokens': ?fileTokens,
        'client_ref': ?clientRef,
      }),
    ).timeout(http.kRequestTimeout);
    if (res.statusCode == 200) {
      snack('Thanks. An admin will take a look.');
      final body = decodeJsonMap(res.body) ?? const {};
      return PhotoReportReceipt(
        caseRef: _stringOrNull(body['case_ref']),
        conversationRef: _stringOrNull(body['conversation_ref']),
        statusLabel: _stringOrNull(body['status_label']),
      );
    }
    if (res.statusCode == 401) {
      snack('Sign in to report a photo.');
      return null;
    }
    final detail = detailFrom(res.body);
    snack(detail.isNotEmpty ? detail : "Couldn't send that report.");
    // Already reported: it is in, with no case of its own to point at.
    if (res.statusCode == 409) return const PhotoReportReceipt();
  } catch (_) {
    snack("Couldn't send that report. Check your connection and try again.");
  }
  return null;
}

/// One field of the server's answer as a string, or null when it is not one
/// -- `conversation_ref` is null for a case with no conversation yet.
String? _stringOrNull(Object? value) => value is String ? value : null;

/// JPEG bytes from the gallery through the cropper, or null when the
/// traveller cancelled or a plugin failed (which is said).
Future<Uint8List?> _pickCropped(void Function(String message) snack) async {
  try {
    return await PhotoCrop.pick(
      source: ImageSource.gallery,
      shape: PhotoShape.visit,
    );
  } catch (e) {
    snack(PhotoCrop.failureMessage(e));
    return null;
  }
}

/// The server's answer on a 200, or null (and the failure said).
Future<Map<String, dynamic>?> _send(
  http.MultipartRequest request,
  Uint8List bytes,
  void Function(String message) snack, {
  required SafetyResult safety,
  required String done,
  required String held,
  required String failed,
}) async {
  // What the phone's check found goes with it; the server checks again and
  // takes this only as a reason to be stricter.
  final verdict = safety.clientVerdict;
  if (verdict != null) request.fields['client_verdict'] = verdict;
  // Always a JPEG, whatever was picked: the cropper re-encodes it.
  request.files.add(
    http.MultipartFile.fromBytes('file', bytes, filename: 'visit.jpg'),
  );
  try {
    final streamed =
        await http.pinnedClient.send(request).timeout(_uploadTimeout);
    final res = await http.Response.fromStream(streamed)
        .timeout(_uploadTimeout);
    if (res.statusCode == 200) {
      final body = decodeJsonMap(res.body) ?? const {};
      snack(body['review'] == true ? held : done);
      return body;
    }
    final detail = detailFrom(res.body);
    snack(detail.isNotEmpty ? detail : failed);
  } catch (_) {
    snack(failed);
  }
  return null;
}
