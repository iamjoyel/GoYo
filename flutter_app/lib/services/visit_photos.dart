import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:image_picker/image_picker.dart';

import '../api_config.dart';
import 'json_body.dart';
import 'photo_crop.dart';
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

/// Pick, crop and add a photo of [placeId].
Future<bool> addVisitPhoto(
  int placeId,
  String userEmail,
  void Function(String message) snack,
) async {
  final bytes = await _pickCropped(snack);
  if (bytes == null) return false;
  final request = http.MultipartRequest(
    'POST',
    Uri.parse('${ApiConfig.baseUrl}/api/app/places/$placeId/photos'),
  )..fields['user_email'] = userEmail;
  final body = await _send(
    request,
    bytes,
    snack,
    done: 'Photo added!',
    failed: "Couldn't add that photo. Check your connection and try again.",
  );
  return body != null;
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
  final request = http.MultipartRequest(
    'PUT',
    Uri.parse('${ApiConfig.baseUrl}/api/app/places/$placeId/photos/$photoId'),
  );
  final body = await _send(
    request,
    bytes,
    snack,
    done: 'Photo replaced',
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
  required String done,
  required String failed,
}) async {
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
      snack(done);
      return decodeJsonMap(res.body) ?? const {};
    }
    final detail = detailFrom(res.body);
    snack(detail.isNotEmpty ? detail : failed);
  } catch (_) {
    snack(failed);
  }
  return null;
}
