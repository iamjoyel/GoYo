import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_app/app_theme.dart';
import 'package:flutter_app/services/photo_safety.dart';
import 'package:flutter_app/widgets/photo_check_popover.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

/// Several photos picked at once (owner request, 2026-11-27): each is checked
/// on the phone with the progress shown, the ones against GoYo's content
/// guidelines are left out and said so, and only the rest upload.
void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  // Each photo's bytes start with its own number, which the stand-in model
  // reads to decide: 1 safe, 2 rejected, 3 unsure.
  const verdicts = {
    1: [0.0, 0.0, 1.0, 0.0, 0.0],
    2: [0.0, 0.1, 0.0, 0.85, 0.05],
    3: [0.0, 0.1, 0.5, 0.3, 0.1],
  };

  PickedPhoto photo(int n) =>
      PickedPhoto(read: () async => Uint8List.fromList([n, 7, 7, 7]));

  late BuildContext host;
  late List<(int, SafetyVerdict)> uploads;

  Future<Future<int>> open(
    WidgetTester tester,
    List<int> which, {
    PhotoUploadResult Function(int n)? answer,
  }) async {
    PhotoSafety.classifierOverride = (bytes) async =>
        verdicts[bytes.first] ?? (throw StateError('no model'));
    uploads = [];
    await tester.pumpWidget(MaterialApp(
      theme: buildGoYoTheme(dark: false, systemBars: SystemUiOverlayStyle.dark),
      home: Scaffold(body: Builder(builder: (c) {
        host = c;
        return const SizedBox.expand();
      })),
    ));
    final result = PhotoCheckPopover.show(
      context: host,
      photos: [for (final n in which) photo(n)],
      upload: (bytes, safety) async {
        uploads.add((bytes.first, safety.verdict));
        return answer?.call(bytes.first) ?? const PhotoUploadResult(ok: true);
      },
    );
    await tester.pumpAndSettle();
    return result;
  }

  Finder thumb(int i) => find.byKey(ValueKey('photo-check-$i'));

  String label(WidgetTester tester, int i) =>
      tester.getSemantics(thumb(i)).label;

  testWidgets('each photo is checked, and the rejected one is left out',
      (tester) async {
    final done = await open(tester, [1, 2, 3]);
    expect(find.text('Ready to upload'), findsOneWidget);
    expect(find.text('2 photos ready to upload, 1 rejected'), findsOneWidget);
    expect(label(tester, 0), 'Photo 1, approved');
    expect(label(tester, 1), "Photo 2, can't be uploaded");
    expect(label(tester, 2), 'Photo 3, will be reviewed');
    expect(find.textContaining("against GoYo's content guidelines"),
        findsOneWidget);
    expect(find.textContaining('will be checked by GoYo'), findsOneWidget);
    expect(uploads, isEmpty, reason: 'nothing uploads before the traveller says');

    await tester.tap(find.text('Upload 2 photos'));
    await tester.pumpAndSettle();
    expect(uploads, [(1, SafetyVerdict.safe), (3, SafetyVerdict.uncertain)],
        reason: 'only the approved ones, each with what the check found');
    expect(find.text('Upload completed'), findsOneWidget);
    expect(find.text('2 photos uploaded'), findsOneWidget);
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(await done, 2);
  });

  testWidgets('progress is shown while the photos are checked', (tester) async {
    PhotoSafety.classifierOverride = (bytes) async {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      return verdicts[bytes.first]!;
    };
    uploads = [];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: Builder(builder: (c) {
        host = c;
        return const SizedBox.expand();
      })),
    ));
    PhotoCheckPopover.show(
      context: host,
      photos: [photo(1), photo(1), photo(3)],
      upload: (_, _) async => const PhotoUploadResult(ok: true),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Checking photos…'), findsOneWidget);
    expect(find.textContaining('of 3 checked'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(find.text('Ready to upload'), findsOneWidget);
  });

  testWidgets('when every photo is rejected there is nothing to upload',
      (tester) async {
    final done = await open(tester, [2, 2]);
    expect(find.text("These photos can't be uploaded"), findsOneWidget);
    expect(find.textContaining('Upload'), findsNothing);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    expect(await done, 0);
    expect(uploads, isEmpty);
  });

  testWidgets('Cancel uploads nothing', (tester) async {
    final done = await open(tester, [1, 3]);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(await done, 0);
    expect(uploads, isEmpty);
  });

  testWidgets('a photo the server refuses is shown as refused, not uploaded',
      (tester) async {
    final done = await open(tester, [1, 1], answer: (n) {
      return uploads.length == 1
          ? const PhotoUploadResult(ok: true)
          : const PhotoUploadResult(
              ok: false, error: PhotoSafety.refusedMessage);
    });
    await tester.tap(find.text('Upload 2 photos'));
    await tester.pumpAndSettle();
    expect(label(tester, 0), 'Photo 1, uploaded');
    expect(label(tester, 1), "Photo 2, can't be uploaded");
    expect(find.text('Some photos didn\'t upload'), findsOneWidget);
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(await done, 1);
  });

  testWidgets('a photo the phone could not check is never called approved',
      (tester) async {
    // Photo 4 has no scripted answer: the stand-in model fails on it.
    final done = await open(tester, [1, 4]);
    expect(label(tester, 0), 'Photo 1, approved');
    expect(label(tester, 1), 'Photo 2, will be reviewed',
        reason: 'unchecked: the server checks it and may hold it');
    expect(find.text('Upload 2 photos'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(await done, 0);
  });

  testWidgets('a photo the server holds is marked as waiting for review',
      (tester) async {
    await open(tester, [1],
        answer: (_) => const PhotoUploadResult(ok: true, held: true));
    await tester.tap(find.text('Upload 1 photo'));
    await tester.pumpAndSettle();
    expect(label(tester, 0), 'Photo 1, will be reviewed');
    expect(find.text('Upload completed'), findsOneWidget);
  });
}
