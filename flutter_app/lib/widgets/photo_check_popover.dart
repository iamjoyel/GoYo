import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_theme.dart';
import '../services/photo_safety.dart';
import 'soft.dart';

/// One photo picked from the gallery, read only when it is needed: the check
/// and the upload each read it again rather than holding every full-size
/// photo in memory at once.
class PickedPhoto {
  final Future<Uint8List> Function() read;

  /// A small preview (already sized down), or null for a plain placeholder.
  final ImageProvider? thumbnail;

  const PickedPhoto({required this.read, this.thumbnail});
}

/// What one upload came to.
class PhotoUploadResult {
  final bool ok;

  /// Stored, but held for review: others see it once an admin has.
  final bool held;

  /// What went wrong, when it did (the server's own words if it gave any).
  final String? error;

  const PhotoUploadResult({required this.ok, this.held = false, this.error});
}

enum _State { checking, approved, review, rejected, uploading, uploaded, failed }

/// Several photos picked at once (owner request, 2026-11-27): each is checked
/// on the phone, one at a time, with the progress shown; the ones that go
/// against GoYo's content guidelines are left out and said so; the rest
/// upload together, one after another, when the traveller says so.
///
/// The house popover: blurred scrim, translucent card. It cannot be
/// dismissed while photos are uploading. Returns how many were uploaded.
class PhotoCheckPopover {
  PhotoCheckPopover._();

  static Future<int> show({
    required BuildContext context,
    required List<PickedPhoto> photos,
    required Future<PhotoUploadResult> Function(
            Uint8List bytes, SafetyResult safety)
        upload,
  }) async {
    HapticFeedback.selectionClick();
    var uploaded = 0;
    await showGeneralDialog<void>(
      context: context,
      barrierDismissible: false,
      barrierLabel: 'Dismiss',
      barrierColor: Colors.transparent,
      transitionDuration: GoYoMotion.quick,
      pageBuilder: (ctx, _, _) => const SizedBox.shrink(),
      transitionBuilder: (ctx, anim, _, _) => _Layer(
        anim: anim,
        card: _CheckCard(
          photos: photos,
          upload: upload,
          onUploaded: (n) => uploaded = n,
        ),
      ),
    );
    return uploaded;
  }
}

class _Layer extends StatelessWidget {
  final Animation<double> anim;
  final Widget card;

  const _Layer({required this.anim, required this.card});

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final calm = media.disableAnimations;
    final curved = CurvedAnimation(
      parent: anim,
      curve: calm ? Curves.easeOut : Curves.easeOutBack,
      reverseCurve: Curves.easeInCubic,
    );
    final width = media.textScaler.scale(340).clamp(0.0, media.size.width - 24);
    final maxHeight =
        media.size.height - media.padding.top - media.padding.bottom - 24;
    return Material(
      type: MaterialType.transparency,
      child: Stack(
        children: [
          Positioned.fill(
            child: AnimatedBuilder(
              animation: anim,
              builder: (_, _) => BackdropFilter(
                filter: ImageFilter.blur(
                    sigmaX: 18 * anim.value, sigmaY: 18 * anim.value),
                child: Container(
                    color: Colors.black.withValues(alpha: 0.28 * anim.value)),
              ),
            ),
          ),
          Center(
            child: SizedBox(
              width: width,
              child: FadeTransition(
                opacity: anim,
                child: ScaleTransition(
                  scale: calm ? const AlwaysStoppedAnimation(1.0) : curved,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: maxHeight),
                    child: card,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CheckCard extends StatefulWidget {
  final List<PickedPhoto> photos;
  final Future<PhotoUploadResult> Function(Uint8List, SafetyResult) upload;
  final ValueChanged<int> onUploaded;

  const _CheckCard(
      {required this.photos, required this.upload, required this.onUploaded});

  @override
  State<_CheckCard> createState() => _CheckCardState();
}

enum _Phase { checking, ready, uploading, done }

class _CheckCardState extends State<_CheckCard> {
  late final List<_State> _states =
      List.filled(widget.photos.length, _State.checking);
  late final List<SafetyResult?> _results =
      List.filled(widget.photos.length, null);
  _Phase _phase = _Phase.checking;
  int _checked = 0;
  int _uploadedCount = 0;
  int _uploadIndex = 0;
  // How many were sent: a photo the server then refuses is marked rejected,
  // and must not shrink the count that "completed" is measured against.
  int _planned = 0;
  String? _uploadError;

  @override
  void initState() {
    super.initState();
    _checkAll();
  }

  Future<void> _checkAll() async {
    for (var i = 0; i < widget.photos.length; i++) {
      SafetyResult result;
      try {
        result = await PhotoSafety.check(await widget.photos[i].read());
      } catch (_) {
        result = const SafetyResult(SafetyVerdict.unchecked);
      }
      if (!mounted) return;
      setState(() {
        _results[i] = result;
        _states[i] = switch (result.verdict) {
          SafetyVerdict.safe => _State.approved,
          SafetyVerdict.rejected => _State.rejected,
          SafetyVerdict.uncertain => _State.review,
          // Never "approved": the phone could not check it. It uploads, the
          // server checks it, and holds it for review if it cannot.
          SafetyVerdict.unchecked => _State.review,
        };
        _checked = i + 1;
      });
    }
    if (mounted) setState(() => _phase = _Phase.ready);
  }

  List<int> get _toUpload => [
        for (var i = 0; i < _states.length; i++)
          if (_states[i] != _State.rejected) i,
      ];

  Future<void> _uploadAll() async {
    final todo = _toUpload;
    setState(() {
      _phase = _Phase.uploading;
      _uploadIndex = 0;
      _planned = todo.length;
    });
    for (final i in todo) {
      if (!mounted) return;
      setState(() {
        _uploadIndex++;
        _states[i] = _State.uploading;
      });
      PhotoUploadResult outcome;
      try {
        outcome = await widget.upload(await widget.photos[i].read(),
            _results[i] ?? const SafetyResult(SafetyVerdict.unchecked));
      } catch (_) {
        outcome = const PhotoUploadResult(ok: false);
      }
      if (!mounted) return;
      setState(() {
        if (outcome.ok) {
          _uploadedCount++;
          _states[i] = outcome.held ? _State.review : _State.uploaded;
        } else {
          _states[i] = _State.failed;
          _uploadError ??= outcome.error;
          // The server refused it on content grounds: say so on the photo.
          if (outcome.error == PhotoSafety.refusedMessage) {
            _states[i] = _State.rejected;
          }
        }
      });
    }
    widget.onUploaded(_uploadedCount);
    if (mounted) setState(() => _phase = _Phase.done);
  }

  int _count(_State s) => _states.where((e) => e == s).length;

  static String _photos(int n) => n == 1 ? '1 photo' : '$n photos';

  String get _title => switch (_phase) {
        _Phase.checking => 'Checking photos…',
        _Phase.ready => _toUpload.isEmpty
            ? "These photos can't be uploaded"
            : 'Ready to upload',
        _Phase.uploading => 'Uploading approved photos…',
        _Phase.done => _uploadedCount == _planned
            ? 'Upload completed'
            : (_uploadedCount == 0
                ? "Photos didn't upload"
                : 'Some photos didn\'t upload'),
      };

  String get _subtitle => switch (_phase) {
        _Phase.checking => '$_checked of ${widget.photos.length} checked',
        _Phase.ready => '${_photos(_toUpload.length)} ready to upload'
            '${_count(_State.rejected) > 0 ? ', ${_count(_State.rejected)} rejected' : ''}',
        _Phase.uploading => '$_uploadIndex of $_planned',
        _Phase.done => '${_photos(_uploadedCount)} uploaded',
      };

  @override
  Widget build(BuildContext context) {
    final translucent = !MediaQuery.of(context).highContrast;
    final hairline =
        (GoYo.dark ? Colors.white : Colors.black).withValues(alpha: 0.09);
    final rejected = _count(_State.rejected);
    final review = _count(_State.review);
    final busy = _phase == _Phase.checking || _phase == _Phase.uploading;

    return PopScope(
      // Uploads finish what they started: Back waits until they are done.
      canPop: _phase != _Phase.uploading,
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(GoYoRadius.control),
          boxShadow: GoYo.floatShadow,
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(GoYoRadius.control),
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
            child: Container(
              decoration: BoxDecoration(
                color:
                    GoYo.floatSurface.withValues(alpha: translucent ? 0.9 : 1.0),
                borderRadius: BorderRadius.circular(GoYoRadius.control),
                border: Border.all(
                    color: (GoYo.dark ? Colors.white : Colors.black)
                        .withValues(alpha: 0.08)),
              ),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
                      child: Semantics(
                        liveRegion: true,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(Icons.verified_user_rounded,
                                    size: GoYoIconSize.small,
                                    color: GoYo.accent),
                                const SizedBox(width: GoYoSpace.sm),
                                Expanded(
                                  child: Text(_title,
                                      style: GoYoType.strong.copyWith(
                                          fontWeight: FontWeight.w800)),
                                ),
                                if (busy)
                                  SizedBox.square(
                                    dimension: GoYoIconSize.small,
                                    child: CircularProgressIndicator(
                                        strokeWidth: 2, color: GoYo.accent),
                                  ),
                              ],
                            ),
                            const SizedBox(height: GoYoSpace.xs),
                            Text(_subtitle, style: GoYoType.subtle),
                          ],
                        ),
                      ),
                    ),
                    Container(height: 0.5, color: hairline),
                    Padding(
                      padding: const EdgeInsets.all(GoYoSpace.lg),
                      child: Wrap(
                        spacing: GoYoSpace.sm,
                        runSpacing: GoYoSpace.sm,
                        children: [
                          for (var i = 0; i < widget.photos.length; i++)
                            _Thumb(
                              key: ValueKey('photo-check-$i'),
                              index: i,
                              thumbnail: widget.photos[i].thumbnail,
                              state: _states[i],
                            ),
                        ],
                      ),
                    ),
                    if (rejected > 0)
                      _Note(
                        icon: Icons.block_rounded,
                        color: GoYo.danger,
                        text: "${_photos(rejected)} can't be uploaded: "
                            "${rejected == 1 ? 'it goes' : 'they go'} against "
                            "GoYo's content guidelines.",
                      ),
                    if (review > 0)
                      _Note(
                        icon: Icons.schedule_rounded,
                        color: GoYo.brass,
                        text: '${_photos(review)} will be checked by GoYo '
                            'before other travellers can see '
                            '${review == 1 ? 'it' : 'them'}.',
                      ),
                    if (_phase == _Phase.done && _uploadError != null &&
                        _uploadError != PhotoSafety.refusedMessage)
                      _Note(
                        icon: Icons.error_outline_rounded,
                        color: GoYo.danger,
                        text: _uploadError!,
                      ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                      child: _actions(),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _actions() {
    void close() => Navigator.of(context).maybePop();
    switch (_phase) {
      case _Phase.checking:
        return SoftButton.tertiary(label: 'Cancel', onPressed: close, compact: true);
      case _Phase.ready:
        final n = _toUpload.length;
        if (n == 0) {
          return SoftButton.secondary(
              label: 'Close', onPressed: close, compact: true, expand: true);
        }
        return Row(
          children: [
            SoftButton.tertiary(label: 'Cancel', onPressed: close, compact: true),
            const SizedBox(width: GoYoSpace.sm),
            Expanded(
              child: SoftButton.primary(
                label: n == 1 ? 'Upload 1 photo' : 'Upload $n photos',
                icon: Icons.cloud_upload_rounded,
                onPressed: _uploadAll,
                compact: true,
                expand: true,
              ),
            ),
          ],
        );
      case _Phase.uploading:
        return const SizedBox.shrink();
      case _Phase.done:
        return SoftButton.primary(
            label: 'Done', onPressed: close, compact: true, expand: true);
    }
  }
}

class _Note extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String text;

  const _Note({required this.icon, required this.color, required this.text});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: GoYoIconSize.small, color: color),
          const SizedBox(width: GoYoSpace.sm),
          Expanded(child: Text(text, style: GoYoType.caption)),
        ],
      ),
    );
  }
}

class _Thumb extends StatelessWidget {
  final int index;
  final ImageProvider? thumbnail;
  final _State state;

  const _Thumb(
      {super.key,
      required this.index,
      required this.thumbnail,
      required this.state});

  static const double _side = 64;

  String get _label => switch (state) {
        _State.checking => 'checking',
        _State.approved => 'approved',
        _State.review => 'will be reviewed',
        _State.rejected => "can't be uploaded",
        _State.uploading => 'uploading',
        _State.uploaded => 'uploaded',
        _State.failed => "didn't upload",
      };

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(GoYoRadius.chip);
    final (IconData? icon, Color color) = switch (state) {
      _State.checking || _State.uploading => (null, Colors.white),
      _State.approved => (Icons.check_circle_rounded, GoYo.success),
      _State.uploaded => (Icons.cloud_done_rounded, GoYo.success),
      _State.review => (Icons.schedule_rounded, GoYo.brass),
      _State.rejected => (Icons.block_rounded, GoYo.danger),
      _State.failed => (Icons.error_rounded, GoYo.danger),
    };
    final dim = state == _State.rejected;
    return Semantics(
      label: 'Photo ${index + 1}, $_label',
      excludeSemantics: true,
      child: SizedBox.square(
        dimension: _side,
        child: Stack(
          fit: StackFit.expand,
          children: [
            ClipRRect(
              borderRadius: radius,
              child: Opacity(
                opacity: dim ? 0.35 : 1,
                child: thumbnail == null
                    ? ColoredBox(
                        color: GoYo.line.withValues(alpha: 0.35),
                        child: Icon(Icons.image_rounded,
                            size: GoYoIconSize.regular, color: GoYo.textMuted),
                      )
                    : Image(image: thumbnail!, fit: BoxFit.cover),
              ),
            ),
            Align(
              alignment: Alignment.bottomRight,
              child: Padding(
                padding: const EdgeInsets.all(3),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: GoYo.abyss.withValues(alpha: 0.72),
                    shape: BoxShape.circle,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(3),
                    child: icon == null
                        ? const SizedBox.square(
                            dimension: 14,
                            child: CircularProgressIndicator(
                                strokeWidth: 2, color: Colors.white),
                          )
                        : Icon(icon, size: 14, color: color), // ignore: soft-depth -- sized to the status dot on a 64px thumbnail
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
