import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image_cropper/image_cropper.dart';
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_app/app_theme.dart';
import 'package:flutter_app/profile_page.dart';
import 'package:flutter_app/services/app_sync.dart';
import 'package:flutter_app/services/avatar_cache.dart';
import 'package:flutter_app/services/photo_crop.dart';
import 'package:flutter_app/services/photo_safety.dart';
import 'package:flutter_app/services/profile_cache.dart';
import 'package:flutter_app/services/saved_spots_store.dart';

import 'support/contrast.dart';

/// Photos went up exactly as picked: no framing, no EXIF rotation (the
/// server never applies it, so some cameras' portraits landed sideways),
/// HEIC to a server that takes only JPEG/PNG/GIF/WebP, and nothing keeping
/// the file under its 8 MB limit. Profile then swallowed every failure, so a
/// refused photo simply never appeared (owner report 2, 2026-10-21).
///
/// Every photo now goes through a crop step that re-encodes it as an upright
/// JPEG at the size it is shown, and Profile says when an upload fails.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final realPick = PhotoCrop.pickSeam;
  final realCrop = PhotoCrop.cropSeam;

  /// What the cropper was last asked for.
  late Map<String, Object?> asked;

  /// Calls to each step, in order.
  late List<String> steps;

  /// A file holding [bytes], standing in for the cropper's output.
  Future<String> fileWith(List<int> bytes) async {
    final dir = await Directory.systemTemp.createTemp('photo_crop_test');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/cropped.jpg');
    await file.writeAsBytes(bytes);
    return file.path;
  }

  /// The picker answers with [picked] (null: cancelled), and the cropper
  /// with the file at [cropped], or [croppedBytes] held in memory -- real
  /// file I/O never completes inside a widget test's fake clock -- or with
  /// nothing (cancelled) when both are null.
  void fakeSteps({
    String? picked = '/photos/IMG_0001.HEIC',
    String? cropped,
    List<int>? croppedBytes,
  }) {
    steps = [];
    asked = {};
    PhotoCrop.pickSeam = ({required ImageSource source}) async {
      steps.add('pick ${source.name}');
      return picked == null ? null : XFile(picked);
    };
    PhotoCrop.cropSeam =
        ({
          required String sourcePath,
          int? maxWidth,
          int? maxHeight,
          CropAspectRatio? aspectRatio,
          ImageCompressFormat compressFormat = ImageCompressFormat.jpg,
          int compressQuality = 90,
          List<PlatformUiSettings>? uiSettings,
        }) async {
          steps.add('crop');
          asked = {
            'sourcePath': sourcePath,
            'maxWidth': maxWidth,
            'maxHeight': maxHeight,
            'aspectRatio': aspectRatio,
            'compressFormat': compressFormat,
            'compressQuality': compressQuality,
            'uiSettings': uiSettings,
          };
          if (croppedBytes != null) return _InMemoryCrop(croppedBytes);
          return cropped == null ? null : CroppedFile(cropped);
        };
  }

  tearDown(() {
    PhotoCrop.pickSeam = realPick;
    PhotoCrop.cropSeam = realCrop;
    GoYo.dark = false;
  });

  group('shapes', () {
    test('a profile picture is square, framed by a circle, ≤1080 px', () {
      final s = PhotoCrop.spec(PhotoShape.avatar);
      expect(s.ratioX / s.ratioY, 1.0);
      expect(s.circle, isTrue);
      expect(s.maxWidth, 1080);
      expect(s.maxHeight, 1080);
    });

    test('a Connect photo is a 3:4 portrait card, ≤1200×1600 at 85', () {
      // The deck card fills the deck, about 0.54–0.72 wide for its height,
      // and the profile hero shows a 260 px strip of the same photo. 3:4
      // sits inside the first and keeps a face in the second.
      final s = PhotoCrop.spec(PhotoShape.card);
      expect(s.ratioX / s.ratioY, closeTo(0.75, 1e-9));
      expect(s.circle, isFalse);
      expect(s.maxWidth, 1200);
      expect(s.maxHeight, 1600);
      expect(s.quality, 85);
    });

    test('a visit photo is any shape the traveller frames, ≤1600 px', () {
      // Shown square on the spot card and whole when opened: no one ratio
      // is right for a landscape and a portrait both.
      final s = PhotoCrop.spec(PhotoShape.visit);
      expect(s.locked, isFalse);
      expect(s.circle, isFalse);
      expect(s.maxWidth, 1600);
      expect(s.maxHeight, 1600);
      expect(PhotoCrop.spec(PhotoShape.avatar).locked, isTrue);
      expect(PhotoCrop.spec(PhotoShape.card).locked, isTrue);
    });

    test('a visit photo asks the cropper for no fixed ratio', () async {
      fakeSteps(cropped: await fileWith([1, 2, 3]));
      await PhotoCrop.pick(source: ImageSource.gallery, shape: PhotoShape.visit);
      expect(asked['aspectRatio'], isNull);
      final android = PhotoCrop.uiSettings(PhotoShape.visit)
          .whereType<AndroidUiSettings>()
          .single;
      expect(android.lockAspectRatio, isFalse);
      final ios =
          PhotoCrop.uiSettings(PhotoShape.visit).whereType<IOSUiSettings>().single;
      expect(ios.aspectRatioLockEnabled, isFalse);
    });
  });

  group('pick', () {
    test(
      'cancelling the picker returns nothing and never opens the cropper',
      () async {
        fakeSteps(picked: null);
        final bytes = await PhotoCrop.pick(
          source: ImageSource.gallery,
          shape: PhotoShape.avatar,
        );
        expect(bytes, isNull);
        expect(steps, ['pick gallery']);
      },
    );

    test('cancelling the cropper returns nothing', () async {
      fakeSteps(cropped: null);
      final bytes = await PhotoCrop.pick(
        source: ImageSource.camera,
        shape: PhotoShape.card,
      );
      expect(bytes, isNull);
      expect(steps, ['pick camera', 'crop']);
    });

    test("the cropper's output is what comes back, untouched", () async {
      final out = List<int>.generate(64, (i) => (i * 37) % 256);
      fakeSteps(cropped: await fileWith(out));
      final bytes = await PhotoCrop.pick(
        source: ImageSource.gallery,
        shape: PhotoShape.avatar,
      );
      expect(bytes, out);
    });

    test('the cropper gets the picked file and the shape, as a JPEG', () async {
      // JPEG whatever went in: re-encoding is what turns a HEIC or a GIF
      // into something the server takes, and what applies EXIF rotation.
      fakeSteps(cropped: await fileWith([1, 2, 3]));
      await PhotoCrop.pick(source: ImageSource.gallery, shape: PhotoShape.card);
      final s = PhotoCrop.spec(PhotoShape.card);
      expect(asked['sourcePath'], '/photos/IMG_0001.HEIC');
      expect(asked['maxWidth'], s.maxWidth);
      expect(asked['maxHeight'], s.maxHeight);
      expect(
        asked['aspectRatio'],
        CropAspectRatio(ratioX: s.ratioX, ratioY: s.ratioY),
      );
      expect(asked['compressFormat'], ImageCompressFormat.jpg);
      expect(asked['compressQuality'], s.quality);
    });

    test(
      'a cropper that fails says so rather than returning nothing',
      () async {
        fakeSteps();
        PhotoCrop.cropSeam =
            ({
              required String sourcePath,
              int? maxWidth,
              int? maxHeight,
              CropAspectRatio? aspectRatio,
              ImageCompressFormat compressFormat = ImageCompressFormat.jpg,
              int compressQuality = 90,
              List<PlatformUiSettings>? uiSettings,
            }) async => throw StateError('uCrop failed');
        expect(
          PhotoCrop.pick(source: ImageSource.gallery, shape: PhotoShape.card),
          throwsStateError,
          reason: 'null means cancelled; a failure must not look like one',
        );
      },
    );

    test('a refused permission points at Settings, not at another photo', () {
      for (final code in ['camera_access_denied', 'photo_access_denied']) {
        expect(
          PhotoCrop.failureMessage(PlatformException(code: code)),
          contains('Settings'),
        );
      }
      expect(
        PhotoCrop.failureMessage(StateError('uCrop failed')),
        "Couldn't open that photo. Try another one.",
      );
    });
  });

  group('cropper chrome', () {
    AndroidUiSettings android(PhotoShape shape) =>
        PhotoCrop.uiSettings(shape).whereType<AndroidUiSettings>().single;
    IOSUiSettings ios(PhotoShape shape) =>
        PhotoCrop.uiSettings(shape).whereType<IOSUiSettings>().single;

    for (final dark in [false, true]) {
      final theme = dark ? 'dark' : 'light';
      test('the Android toolbar is legible in $theme', () {
        GoYo.dark = dark;
        for (final shape in PhotoShape.values) {
          final a = android(shape);
          expect(
            contrast(a.toolbarWidgetColor!, a.toolbarColor!),
            greaterThanOrEqualTo(4.5),
            reason: '$shape: the title and the done tick sit on this',
          );
          // Edge to edge, the status bar sits on the toolbar: its icons
          // have to be the opposite of it, or the clock vanishes.
          final lightToolbar = luminance(a.toolbarColor!) > 0.5;
          expect(a.statusBarLight, lightToolbar, reason: '$shape');
        }
      });
    }

    test('the avatar and the card keep their ratio, only the avatar is round', () {
      expect(android(PhotoShape.avatar).cropStyle, CropStyle.circle);
      expect(android(PhotoShape.card).cropStyle, CropStyle.rectangle);
      expect(ios(PhotoShape.avatar).cropStyle, CropStyle.circle);
      expect(ios(PhotoShape.card).cropStyle, CropStyle.rectangle);
      expect(android(PhotoShape.visit).cropStyle, CropStyle.rectangle);
      for (final shape in PhotoShape.values) {
        // A visit photo alone is framed freely (its own test, above).
        final locked = shape != PhotoShape.visit;
        expect(android(shape).lockAspectRatio, locked);
        // Its white control strip cannot be themed (see photo_crop.dart).
        expect(android(shape).hideBottomControls, isTrue);
        expect(ios(shape).aspectRatioLockEnabled, locked);
        expect(ios(shape).resetAspectRatioEnabled, isFalse);
        expect(ios(shape).aspectRatioPickerButtonHidden, isTrue);
      }
    });

    test('the iOS buttons say what they do', () {
      for (final shape in PhotoShape.values) {
        expect(ios(shape).doneButtonTitle, 'Use photo');
        expect(ios(shape).cancelButtonTitle, 'Cancel');
      }
    });
  });

  group('Profile picture', () {
    const email = 'ada@example.com';
    final cache = ProfileCache.instance;
    final avatars = AvatarCache.instance;
    final realReadDisk = avatars.readDisk;
    final realDownload = avatars.download;
    late http.Client realUpload;
    late http.Client realClient;
    late http.Client realProgressClient;

    /// Uploads that reached the client.
    late List<http.Request> uploads;

    /// How the upload is answered.
    late Future<http.Response> Function() answer;

    setUpAll(() {
      realUpload = ProfilePage.uploadClient;
      realClient = cache.client;
      realProgressClient = ProgressSync.instance.client;
    });

    setUp(() {
      SharedPreferences.setMockInitialValues({
        'user_email': email,
        'user_name': 'Ada',
      });
      ProgressSync.instance.clear();
      // Everything Profile loads on open fails at once: only the upload is
      // under test here.
      final down = MockClient((_) async => http.Response('error', 500));
      cache.client = down;
      ProgressSync.instance.client = down;
      SavedSpotsStore.instance.resetForTest();
      SavedSpotsStore.instance.client = down;
      avatars.readDisk = (_) async => null;
      avatars.download = (url) async => throw StateError('offline: $url');
      uploads = [];
      answer = () async =>
          http.Response(jsonEncode({'url': '/uploads/new-avatar.jpg'}), 200);
      ProfilePage.uploadClient = MockClient((req) async {
        uploads.add(req);
        return answer();
      });
    });

    tearDown(() {
      cache.client = realClient;
      ProgressSync.instance.client = realProgressClient;
      SavedSpotsStore.instance.resetForTest();
      avatars.readDisk = realReadDisk;
      avatars.download = realDownload;
      ProfilePage.uploadClient = realUpload;
      ProgressSync.instance.clear();
    });

    Future<void> pumpFrames(WidgetTester tester) async {
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    /// Opens Profile as Ada, then Change photo → Choose from gallery.
    Future<void> chooseFromGallery(WidgetTester tester) async {
      // Wider than a phone: the test font's glyphs are a full em each.
      tester.view.physicalSize = const Size(2400, 6000);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: ProfilePage(onLogout: () {})),
        ),
      );
      await pumpFrames(tester);
      await tester.tap(find.byTooltip('Change profile photo'));
      await pumpFrames(tester);
      await tester.tap(find.text('Choose from gallery'));
      // The action runs once the popover has closed.
      await pumpFrames(tester);
    }

    String snack(WidgetTester tester) {
      final bars = find.byType(SnackBar);
      expect(bars, findsOneWidget);
      return (tester.widget<SnackBar>(bars).content as Text).data!;
    }

    testWidgets('cancelling the picker uploads nothing, and says nothing', (
      tester,
    ) async {
      fakeSteps(picked: null);
      await chooseFromGallery(tester);
      expect(steps, ['pick gallery']);
      expect(uploads, isEmpty);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('cancelling the cropper uploads nothing, and says nothing', (
      tester,
    ) async {
      fakeSteps(cropped: null);
      await chooseFromGallery(tester);
      expect(steps, ['pick gallery', 'crop']);
      expect(uploads, isEmpty);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('the cropped JPEG is what goes up, as a round avatar', (
      tester,
    ) async {
      fakeSteps(croppedBytes: utf8.encode('cropped-avatar-jpeg-bytes'));
      await chooseFromGallery(tester);

      expect(asked['aspectRatio'], const CropAspectRatio(ratioX: 1, ratioY: 1));
      expect(uploads, hasLength(1));
      final req = uploads.single;
      expect(req.url.path, '/api/app/user/profile-image');
      final body = latin1.decode(req.bodyBytes);
      expect(body, contains('filename="avatar.jpg"'));
      expect(body, contains('cropped-avatar-jpeg-bytes'));
      expect(body, contains(email));
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('profile_image_url'), '/uploads/new-avatar.jpg');
      expect(find.byType(SnackBar), findsNothing);
    });

    // The photo safety check (owner request, 2026-11-27): a profile picture
    // has no "waiting for review", so rejected and unsure never go up.
    for (final (name, scores, message) in [
      ('rejected', [0.0, 0.1, 0.0, 0.85, 0.05], PhotoSafety.refusedMessage),
      ('unsure', [0.0, 0.1, 0.5, 0.3, 0.1], PhotoSafety.unconfirmedMessage),
    ]) {
      testWidgets('a photo the check finds $name is never uploaded', (
        tester,
      ) async {
        PhotoSafety.classifierOverride = (_) async => scores;
        fakeSteps(croppedBytes: utf8.encode('cropped-$name'));
        await chooseFromGallery(tester);
        expect(uploads, isEmpty);
        expect(snack(tester), message);
      });
    }

    testWidgets('a photo the check cannot judge still goes up (the server '
        'checks it)', (tester) async {
      PhotoSafety.classifierOverride = (_) async => throw StateError('no model');
      fakeSteps(croppedBytes: utf8.encode('cropped-unchecked'));
      await chooseFromGallery(tester);
      expect(uploads, hasLength(1));
    });

    testWidgets("a refused photo shows the server's reason", (tester) async {
      fakeSteps(croppedBytes: [1, 2, 3]);
      answer = () async => http.Response(
        jsonEncode({'detail': 'Image too large (8 MB max)'}),
        400,
      );
      await chooseFromGallery(tester);
      expect(uploads, hasLength(1));
      expect(snack(tester), 'Image too large (8 MB max)');
    });

    testWidgets('a refusal with no reason still says it failed', (
      tester,
    ) async {
      fakeSteps(croppedBytes: [1, 2, 3]);
      answer = () async => http.Response('<html>Bad gateway</html>', 502);
      await chooseFromGallery(tester);
      expect(snack(tester), 'Upload failed (502).');
    });

    testWidgets('no connection is named, not swallowed', (tester) async {
      fakeSteps(croppedBytes: [1, 2, 3]);
      answer = () async =>
          throw const SocketException('Failed host lookup: api.goyonders.com');
      await chooseFromGallery(tester);
      expect(snack(tester), "You're offline — connect and try again.");
    });
  });
}

/// A crop result held in memory, for the widget tests.
class _InMemoryCrop implements CroppedFile {
  _InMemoryCrop(List<int> bytes) : _bytes = Uint8List.fromList(bytes);
  final Uint8List _bytes;

  @override
  String get path => '/cache/image_cropper_test.jpg';

  @override
  Future<Uint8List> readAsBytes() async => _bytes;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
