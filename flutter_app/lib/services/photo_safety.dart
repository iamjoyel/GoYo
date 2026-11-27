import 'dart:async';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:tflite_flutter/tflite_flutter.dart';

/// What the on-device check makes of a photo.
enum SafetyVerdict {
  /// Fine to upload.
  safe,

  /// Not sure. A spot photo still uploads but is held for an admin; a
  /// profile or Connect picture is refused.
  uncertain,

  /// Adult content: never uploaded.
  rejected,

  /// The check could not run (no model on this device, an unreadable file).
  /// The upload goes ahead and the server's own check decides.
  unchecked,
}

class SafetyResult {
  final SafetyVerdict verdict;

  /// drawings, hentai, neutral, porn, sexy; null when [unchecked].
  final Map<String, double>? scores;

  const SafetyResult(this.verdict, [this.scores]);

  /// What the upload tells the server it found: only ever a reason for the
  /// server to be stricter (it decides for itself either way).
  String? get clientVerdict => switch (verdict) {
        SafetyVerdict.uncertain => 'uncertain',
        SafetyVerdict.rejected => 'rejected',
        _ => null,
      };
}

/// Checks a photo for adult content on the phone, before it uploads (owner
/// request, 2026-11-27). Nothing leaves the device for the check, so it works
/// in airplane mode, and private gallery photos are never sent anywhere to be
/// judged.
///
/// The model is the MobileNetV2 NSFW classifier from GantMan/nsfw_model (MIT,
/// assets/models/NSFW_MODEL_LICENSE.txt), the same weights the server runs
/// (backend/image_safety.py) with the same rule ([verdictFor]). It covers
/// nudity and sexual content only: violence and gore are left to traveller
/// reports and admin review.
///
/// The work runs on a background isolate that holds the model, one photo at
/// a time, so the screen never stalls and full-size photos are never held in
/// memory together. Results are kept for this session only, in memory and
/// keyed by a hash of the bytes: nothing about a gallery photo is written to
/// disk.
abstract final class PhotoSafety {
  static const String asset =
      'assets/models/nsfw_mobilenet_v2_140_224_fp16.tflite';
  static const List<String> classes = [
    'drawings',
    'hentai',
    'neutral',
    'porn',
    'sexy',
  ];

  // The rule. Keep in step with backend/image_safety.py.
  static const double rejectExplicit = 0.80;
  static const double uncertainExplicit = 0.35;
  static const double uncertainSexy = 0.85;
  static const double uncertainSexyExplicit = 0.20;

  /// What a traveller is told when a photo is refused. The server says the
  /// same when it refuses one the app let through.
  static const String refusedMessage =
      "This photo goes against GoYo's content guidelines, so it can't be "
      'uploaded.';
  static const String unconfirmedMessage =
      "We couldn't confirm this photo meets GoYo's content guidelines. "
      'Choose a different photo.';

  /// What to tell the traveller when a profile or Connect picture can't be
  /// used, or null when it can. These have no hidden "waiting for review"
  /// state, so an unsure photo is refused too; an unchecked one goes up and
  /// the server's check decides.
  static String? refusalForOwnPicture(SafetyResult result) =>
      switch (result.verdict) {
        SafetyVerdict.rejected => refusedMessage,
        SafetyVerdict.uncertain => unconfirmedMessage,
        _ => null,
      };

  /// safe, uncertain or rejected from the model's scores. A high "sexy"
  /// score on its own is safe: that is swimwear and beachwear, which must
  /// not be blocked.
  static SafetyVerdict verdictFor(Map<String, double> s) {
    final explicit = (s['porn'] ?? 0) + (s['hentai'] ?? 0);
    final sexy = s['sexy'] ?? 0;
    if (explicit >= rejectExplicit) return SafetyVerdict.rejected;
    if (explicit >= uncertainExplicit) return SafetyVerdict.uncertain;
    if (sexy >= uncertainSexy && explicit >= uncertainSexyExplicit) {
      return SafetyVerdict.uncertain;
    }
    return SafetyVerdict.safe;
  }

  /// Stands in for the model in tests: the five scores, in [classes] order.
  @visibleForTesting
  static Future<List<double>> Function(Uint8List bytes)? classifierOverride;

  static final Map<String, SafetyResult> _cache = {};
  static Future<_Worker?>? _worker;

  @visibleForTesting
  static void resetForTest() {
    _cache.clear();
    classifierOverride = null;
  }

  /// The verdict for one photo's bytes. Never throws: whatever goes wrong is
  /// [SafetyVerdict.unchecked].
  static Future<SafetyResult> check(Uint8List bytes) async {
    final key = sha256.convert(bytes).toString();
    final known = _cache[key];
    if (known != null) return known;
    SafetyResult result;
    try {
      final List<double>? raw;
      final override = classifierOverride;
      if (override != null) {
        raw = await override(bytes);
      } else {
        final worker = await (_worker ??= _Worker.start());
        // A start that failed is not kept: the next photo tries again.
        if (worker == null) _worker = null;
        raw = worker == null ? null : await worker.classify(bytes);
      }
      if (raw == null || raw.length != classes.length || raw.any((v) => v.isNaN)) {
        result = const SafetyResult(SafetyVerdict.unchecked);
      } else {
        final scores = {
          for (var i = 0; i < classes.length; i++) classes[i]: raw[i],
        };
        result = SafetyResult(verdictFor(scores), scores);
      }
    } catch (e) {
      debugPrint('PhotoSafety: check failed ($e)');
      result = const SafetyResult(SafetyVerdict.unchecked);
    }
    // An unchecked result is not kept: the next try may well work.
    if (result.verdict != SafetyVerdict.unchecked) _cache[key] = result;
    return result;
  }

  /// The model's input for one photo: upright, 224 × 224, RGB scaled to 0..1,
  /// as the model was trained (GantMan's predict.py). Null when the bytes are
  /// not an image this can read.
  @visibleForTesting
  static Float32List? inputFor(Uint8List bytes) {
    img.Image? decoded;
    try {
      decoded = img.decodeImage(bytes);
    } catch (_) {
      decoded = null;    // a truncated or unknown file: not something to judge
    }
    if (decoded == null) return null;
    final upright = img.bakeOrientation(decoded);
    final small = img.copyResize(upright,
        width: 224, height: 224, interpolation: img.Interpolation.linear);
    final out = Float32List(224 * 224 * 3);
    var i = 0;
    for (final p in small) {
      out[i++] = p.r / 255.0;
      out[i++] = p.g / 255.0;
      out[i++] = p.b / 255.0;
    }
    return out;
  }
}

/// The background isolate that holds the model. Started on the first check
/// and kept for the app's life: loading the model costs more than a check.
class _Worker {
  final SendPort _port;

  _Worker(this._port);

  static Future<_Worker?> start() async {
    try {
      final model = (await rootBundle.load(PhotoSafety.asset))
          .buffer
          .asUint8List();
      final ready = ReceivePort();
      await Isolate.spawn(_main, [
        ready.sendPort,
        TransferableTypedData.fromList([model]),
      ]);
      final reply = await ready.first;
      if (reply is SendPort) return _Worker(reply);
      debugPrint('PhotoSafety: model unavailable ($reply)');
    } catch (e) {
      debugPrint('PhotoSafety: model unavailable ($e)');
    }
    return null;
  }

  Future<List<double>?> classify(Uint8List bytes) async {
    final reply = ReceivePort();
    _port.send([
      TransferableTypedData.fromList([bytes]),
      reply.sendPort,
    ]);
    final answer = await reply.first.timeout(const Duration(seconds: 20),
        onTimeout: () => null);
    reply.close();
    return answer is List ? answer.cast<double>() : null;
  }

  static void _main(List<Object> args) {
    final ready = args[0] as SendPort;
    final Interpreter interpreter;
    try {
      final model = (args[1] as TransferableTypedData).materialize().asUint8List();
      interpreter = Interpreter.fromBuffer(model);
    } catch (e) {
      ready.send('$e');
      return;
    }
    final inbox = ReceivePort();
    ready.send(inbox.sendPort);
    inbox.listen((message) {
      final request = message as List;
      final reply = request[1] as SendPort;
      try {
        final bytes =
            (request[0] as TransferableTypedData).materialize().asUint8List();
        final input = PhotoSafety.inputFor(bytes);
        if (input == null) {
          reply.send(null);
          return;
        }
        final output = [List<double>.filled(PhotoSafety.classes.length, 0)];
        interpreter.run(input.reshape([1, 224, 224, 3]), output);
        reply.send(List<double>.from(output[0]));
      } catch (e) {
        reply.send(null);
      }
    });
  }
}
