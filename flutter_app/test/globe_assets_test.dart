import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter_app/services/globe_assets.dart';
import 'package:flutter_app/widgets/globe_config.dart';
import 'package:flutter_test/flutter_test.dart';

/// A source that counts its calls and can fail or stall on demand. The
/// program is the real one: flutter_tester compiles `shaders:` entries, and a
/// FragmentProgram cannot be faked (it is a `base` class).
class _Source implements GlobeAssetSource {
  _Source({this.fail = false, this.stall});

  final bool fail;
  final Completer<void>? stall;
  int programCalls = 0;
  int textureCalls = 0;
  final List<ui.Image> handedOut = [];

  @override
  Future<ui.FragmentProgram> program() async {
    programCalls++;
    if (fail) throw StateError('shader would not compile');
    return ui.FragmentProgram.fromAsset(GlobeConfig.shaderAsset);
  }

  @override
  Future<ui.Image> texture() async {
    textureCalls++;
    if (stall != null) await stall!.future;
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawRect(
        const Rect.fromLTWH(0, 0, 2, 1), Paint()..color = const Color(0xFF0B1F2A));
    final image = await recorder.endRecording().toImage(2, 1);
    handedOut.add(image);
    return image;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('GlobeAssets', () {
    test('warm loads the program and the texture once, and is ready', () async {
      final source = _Source();
      final assets = GlobeAssets(source: source, onFailure: (_) {});
      var notified = 0;
      assets.addListener(() => notified++);

      final results = await Future.wait([assets.warm(), assets.warm()]);

      expect(results, [true, true]);
      expect(assets.state, GlobeAssetState.ready);
      expect(assets.ready, isTrue);
      expect(assets.program, isNotNull);
      expect(assets.texture, isNotNull);
      expect(source.programCalls, 1, reason: 'two callers, one load');
      expect(source.textureCalls, 1);
      expect(notified, greaterThan(0));
      expect(await assets.warm(), isTrue);
      expect(source.textureCalls, 1, reason: 'already ready: no reload');
    });

    test('a failure is sticky, reported once, and never retried', () async {
      final source = _Source(fail: true);
      final reports = <String>[];
      final assets = GlobeAssets(source: source, onFailure: reports.add);

      expect(await assets.warm(), isFalse);
      expect(assets.state, GlobeAssetState.failed);
      expect(assets.failed, isTrue);
      expect(reports, hasLength(1));
      // The message, which survives obfuscation; a runtimeType would not.
      expect(reports.single, contains('shader would not compile'));

      expect(await assets.warm(), isFalse);
      expect(source.programCalls, 1, reason: 'the session does not retry');
      expect(reports, hasLength(1));
    });

    test('a load slower than the timeout fails, and its late texture is freed',
        () async {
      final stall = Completer<void>();
      final source = _Source(stall: stall);
      final reports = <String>[];
      final assets = GlobeAssets(
          source: source,
          onFailure: reports.add,
          timeout: const Duration(milliseconds: 50));

      expect(await assets.warm(), isFalse);
      expect(assets.failed, isTrue);
      expect(reports.single, contains('timed out'));

      stall.complete();
      await pumpEventQueue();
      expect(source.handedOut, hasLength(1));
      expect(source.handedOut.single.debugDisposed, isTrue,
          reason: '8 MB arriving after the verdict must not be kept');
      expect(assets.texture, isNull);
    });

    test('release frees the texture, keeps the program, and can warm again',
        () async {
      final source = _Source();
      final assets = GlobeAssets(source: source, onFailure: (_) {});
      await assets.warm();
      final first = assets.texture!;

      assets.release();

      expect(first.debugDisposed, isTrue);
      expect(assets.texture, isNull);
      expect(assets.program, isNotNull);
      expect(assets.state, GlobeAssetState.idle);

      expect(await assets.warm(), isTrue);
      expect(source.programCalls, 1, reason: 'the program is cheap and kept');
      expect(source.textureCalls, 2);
    });

    test('a release during a load drops what the load brings back', () async {
      final stall = Completer<void>();
      final source = _Source(stall: stall);
      final assets = GlobeAssets(source: source, onFailure: (_) {});

      final pending = assets.warm();
      await pumpEventQueue();
      assets.release();
      stall.complete();

      expect(await pending, isFalse);
      expect(assets.texture, isNull);
      expect(source.handedOut.single.debugDisposed, isTrue);
      expect(assets.state, GlobeAssetState.idle);
    });

    test('release after a failure stays failed', () async {
      final assets = GlobeAssets(source: _Source(fail: true), onFailure: (_) {});
      await assets.warm();
      assets.release();
      expect(assets.state, GlobeAssetState.failed);
    });

    test('fail() frees the texture and reports once', () async {
      final reports = <String>[];
      final assets = GlobeAssets(source: _Source(), onFailure: reports.add);
      await assets.warm();
      final texture = assets.texture!;

      assets.fail('paint threw');
      assets.fail('paint threw again');

      expect(assets.failed, isTrue);
      expect(texture.debugDisposed, isTrue);
      expect(reports, ['paint threw']);
    });

    test('dispose frees the texture', () async {
      final assets = GlobeAssets(source: _Source(), onFailure: (_) {});
      await assets.warm();
      final texture = assets.texture!;
      assets.dispose();
      expect(texture.debugDisposed, isTrue);
    });
  });

  group('the bundled assets', () {
    test('the real shader and texture load', () async {
      const source = BundledGlobeAssets();
      final program = await source.program();
      final texture = await source.texture();
      expect(program.fragmentShader(), isNotNull);
      expect((texture.width, texture.height), (2048, 1024));
      texture.dispose();
    });

    test('the shader declares no matrix uniform', () {
      // Impeller's GLES backend cannot bind a mat2 or mat3 uniform: on the
      // first draw it aborts the whole app ("Invalid member size binding:
      // 36"), past any try/catch. flutter_tester's renderer binds them fine,
      // so no widget test can see it; it took the emulator to.
      final source = File(GlobeConfig.shaderAsset).readAsStringSync();
      expect(RegExp(r'uniform\s+mat[234]').hasMatch(source), isFalse);
    });

    test('the texture stays 2048x1024 and small', () {
      // 4096x2048 would be 32 MB on the GPU and ~1.3 MB of APK; the owner
      // chose 2048 (2026-12-06). This stops a bigger one slipping in.
      final file = File(GlobeConfig.textureAsset);
      final bytes = file.readAsBytesSync();
      expect(bytes.length, lessThan(600 * 1024));
      expect(_jpegSize(bytes), (2048, 1024));
    });
  });
}

/// Width and height from a JPEG's start-of-frame segment.
(int, int)? _jpegSize(List<int> b) {
  var i = 2; // past SOI
  while (i + 9 < b.length) {
    if (b[i] != 0xFF) return null;
    final marker = b[i + 1];
    final length = (b[i + 2] << 8) | b[i + 3];
    final isSof = marker >= 0xC0 && marker <= 0xCF &&
        marker != 0xC4 && marker != 0xC8 && marker != 0xCC;
    if (isSof) {
      final height = (b[i + 5] << 8) | b[i + 6];
      final width = (b[i + 7] << 8) | b[i + 8];
      return (width, height);
    }
    i += 2 + length;
  }
  return null;
}
