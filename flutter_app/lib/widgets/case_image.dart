import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../app_theme.dart';
import '../services/case_file_cache.dart';
import 'soft.dart';

/// The one way a support file — a traveller's evidence on a case — reaches
/// the screen. [PlaceImage] is its public twin; everything a spot photo wants
/// is wrong here, and the reason is worth spelling out.
///
/// The server answers `GET /api/app/support/files/{ref}` with raw bytes under
/// `Cache-Control: private, no-store` and `X-Content-Type-Options: nosniff`,
/// and the stored object is sealed, so the copy sitting on the CDN is
/// ciphertext. From that:
///
/// * `CachedNetworkImage` is wrong. It writes the bytes to disk, which is
///   precisely what `no-store` forbids for private evidence. Worse, it would
///   look perfect against a local dev backend — nothing is sealed there — and
///   fail only in production.
/// * `Image.network` is wrong. It carries no session token and bypasses
///   `secure_http`'s client altogether, so it would fetch the sealed object
///   straight from the CDN and paint nothing.
///
/// So the bytes are fetched through our own client and kept in memory only,
/// by [CaseFileCache] — which bounds them, and which sign-out empties, so one
/// account's evidence cannot be painted from RAM by the next person to use
/// the phone. This widget holds nothing of its own but what it is painting. A
/// [deleted] file is never requested at all: the server has already said it
/// is gone, and asking would only spend a round trip to be told so again.
///
/// A failed fetch paints a tile the traveller can tap to ask again. PR 2's
/// admin-side `AuthedImage` shipped without one, and a single dropped
/// request cost the whole evidence grid until the page was left and reopened.
///
/// `lib/services/secure_http.dart` attaches the session token to every
/// request to our own API (see `attachSession`), so a plain get through the
/// pinned client is authenticated with no header work here.
class CaseImage extends StatefulWidget {
  const CaseImage({
    super.key,
    required this.ref,
    this.deleted = false,
    this.width,
    this.height,
    this.fit = BoxFit.cover,
    this.borderRadius,
    this.decodeWidth,
  });

  /// The server's opaque handle for one support file.
  final String ref;

  /// The file the case still lists but the server no longer holds — erased
  /// with an account, or swept by retention. Paints the placeholder and makes
  /// no request.
  final bool deleted;

  final double? width;
  final double? height;
  final BoxFit fit;
  final BorderRadius? borderRadius;

  /// Caps the decode at this many pixels wide. Left null, the painted
  /// [width] stands in for it; with neither, the bytes are decoded whole.
  /// See [_CaseImageState._decodeWidth] for why a cap matters here at all.
  final int? decodeWidth;

  /// Under this painted height the box has room for the icon and nothing
  /// else: the caption lands as a clipped half-line beneath it, which reads
  /// as a rendering fault rather than as words. A tile given no height keeps
  /// its label — whatever is sizing it from outside has the room.
  static const double _labelMinHeight = 72;

  @override
  State<CaseImage> createState() => _CaseImageState();
}

class _CaseImageState extends State<CaseImage> {
  Uint8List? _bytes;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  void didUpdateWidget(CaseImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.ref != widget.ref || oldWidget.deleted != widget.deleted) {
      _bytes = null;
      _failed = false;
      _start();
    }
  }

  /// The one way a fetch is ever started, so "a deleted file is never
  /// requested" holds by construction rather than by whichever branch of
  /// [build] happens to run first.
  ///
  /// Held bytes are taken in the same frame, so a ref already fetched paints
  /// at once rather than blinking through the loading tile.
  void _start() {
    if (widget.deleted) return;
    final held = CaseFileCache.instance.held(widget.ref);
    if (held != null) {
      _bytes = held;
      return;
    }
    _load();
  }

  Future<void> _load() async {
    final ref = widget.ref;
    try {
      final bytes = await CaseFileCache.instance.bytes(ref);
      if (!mounted || widget.ref != ref) return;
      setState(() {
        _bytes = bytes;
        _failed = false;
      });
    } catch (_) {
      // Any reason at all — 404, 503, no signal, a timeout — reads the same
      // to a traveller: the picture is not here yet. The tile offers the one
      // thing that helps, which is asking again.
      if (!mounted || widget.ref != ref) return;
      setState(() => _failed = true);
    }
  }

  void _retry() {
    setState(() {
      _bytes = null;
      _failed = false;
    });
    _start();
  }

  /// How wide the bytes are decoded, or null to decode them whole.
  ///
  /// A support file is stored at up to 2400 px on its long edge
  /// (`CASE_FILE_MAX_EDGE`), so painting one as a 64 px thumbnail with no cap
  /// decodes some 23 MB into the shared image cache — against Flutter's
  /// 100 MB default, which is enough to evict every place photo and avatar
  /// the app had warm, for one thumbnail. `Image.memory` has no variant to
  /// fall back on the way [PlaceImage] does, so the cap is derived from what
  /// is actually being painted.
  int? _decodeWidth(BuildContext context) {
    final given = widget.decodeWidth;
    if (given != null) return given;
    final width = widget.width;
    // Neither a cap nor a painted width: something outside is giving the box
    // its size (a full-screen viewer), and a figure guessed here would be
    // the one that paints it soft.
    if (width == null || !width.isFinite || width <= 0) return null;
    return (width * MediaQuery.devicePixelRatioOf(context)).ceil();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.deleted) {
      return _tile(Icons.hide_image_rounded, 'No longer available');
    }

    final bytes = _bytes;
    if (bytes != null) {
      Widget image = Image.memory(
        bytes,
        width: widget.width,
        height: widget.height,
        fit: widget.fit,
        cacheWidth: _decodeWidth(context),
        // The bytes never change under a ref, so a rebuild must not flash
        // back to empty while the decoder catches up.
        gaplessPlayback: true,
        errorBuilder: (context, _, _) {
          // Bytes no decoder will read are not bytes worth keeping — a
          // response cut short, a proxy's error page. Dropping them is what
          // lets the retry below really replace them; held, they would be
          // found again and paint this same tile for the life of the
          // process. Only a map entry goes, so there is no setState here
          // and nothing rebuilds mid-build.
          CaseFileCache.instance.drop(widget.ref);
          return _retryTile();
        },
      );
      if (widget.borderRadius != null) {
        image = ClipRRect(borderRadius: widget.borderRadius!, child: image);
      }
      return image;
    }

    if (_failed) return _retryTile();
    return _tile(null, null);
  }

  /// What a dropped request and unreadable bytes both paint: the one thing
  /// that helps either way is asking again.
  Widget _retryTile() => SoftPressable(
        onTap: _retry,
        semanticLabel: 'Photo did not load. Tap to try again.',
        builder: (context, _) =>
            _tile(Icons.refresh_rounded, 'Tap to try again'),
      );

  /// The grey box every non-picture state paints, with the words under the
  /// icon when the box has room for them ([CaseImage._labelMinHeight]). The
  /// label is [Flexible] so a box only just tall enough clips it instead of
  /// overflowing.
  Widget _tile(IconData? icon, String? label) {
    final height = widget.height;
    final words = height == null || height >= CaseImage._labelMinHeight
        ? label
        : null;
    return Container(
      width: widget.width,
      height: widget.height,
      padding: const EdgeInsets.all(GoYoSpace.sm),
      decoration: BoxDecoration(
        color: GoYo.line.withValues(alpha: 0.35),
        borderRadius: widget.borderRadius,
      ),
      child: icon == null
          ? null
          : Column(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: GoYoIconSize.small, color: GoYo.textMuted),
                if (words != null) ...[
                  const SizedBox(height: GoYoSpace.xs),
                  Flexible(
                    child: Text(
                      words,
                      style: GoYoType.caption,
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ],
            ),
    );
  }
}
