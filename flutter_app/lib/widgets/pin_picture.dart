/// Explore's map pin, drawn as pictures rather than a widget each.
///
/// From zoom 11 a busy city shows some hundred pins at once. As widgets each
/// was a blurred shadow, a ring, a clipped photo and a tail, and the phone
/// drew them all again on every frame of a pan. Here the frame round the
/// photo is one shared picture of that same widget (see [PinFrames]), and
/// the photo is one circle on it: two draws a pin. Both take a paint's
/// opacity, so a pin fades without a layer of its own.
library;

import 'dart:async';
import 'dart:ui' as ui;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../api_config.dart';
import '../app_theme.dart';
import 'cluster_bubble.dart' show kClusterDimmedOpacity;
import 'earth_pins.dart' show kPinArtPad, kPinBox;
import 'widget_raster.dart';

/// Where a pin's head is in [kPinBox]: the disc's middle, and its radius.
const Offset kPinHead = Offset(23, 19);
const double kPinHeadRadius = 19;

/// The photo inside the ring.
const double _photoRadius = 16.5;

/// Wide enough that a landscape photo still fills the disc on a dense
/// screen. Eighty of them share the image cache with the map's tiles, so no
/// wider than that.
const int _photoDecodeWidth = 200;

/// What the frame is drawn from. A saved spot awaiting review is both: brass,
/// with the bookmark.
typedef PinLook = ({bool saved, bool pending});
const List<PinLook> _looks = [
  (saved: false, pending: false),
  (saved: false, pending: true),
  (saved: true, pending: false),
  (saved: true, pending: true),
];

/// The pictures every pin is drawn from, one set for the whole map: each
/// look as [pin] draws it, and again with the disc cut out for a photo to
/// lie in, so a see-through pin never shows the disc through its photo.
class PinFrames extends ChangeNotifier {
  PinFrames(this.pin);

  /// The pin as a widget, with no photo.
  final Widget Function(PinLook look) pin;

  Map<PinLook, ({ui.Image whole, ui.Image ring})> _drawn = {};
  (bool, double)? _for;
  bool _disposed = false;

  ({ui.Image whole, ui.Image ring})? of(PinLook look) => _drawn[look];

  /// Draws them, after this frame, if they are not drawn yet or the theme or
  /// the screen's density has changed. Call it from a build. The old ones
  /// stay on the map until the new are in.
  void ensure(BuildContext context) {
    final want = (GoYo.dark, MediaQuery.devicePixelRatioOf(context));
    if (want == _for) return;
    _for = want;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_disposed || want != _for || !context.mounted) return;
      final old = _drawn;
      _drawn = {
        for (final look in _looks) look: _draw(context, look, want.$2),
      };
      notifyListeners();
      _free(old);
    });
  }

  ({ui.Image whole, ui.Image ring}) _draw(
    BuildContext context,
    PinLook look,
    double dpr,
  ) {
    final whole = rasterizeWidget(
      context,
      SizedBox.fromSize(size: kPinBox, child: pin(look)),
      Size(kPinBox.width + 2 * kPinArtPad, kPinBox.height + 2 * kPinArtPad),
    );
    final recorder = ui.PictureRecorder();
    Canvas(recorder)
      ..drawImage(whole, Offset.zero, Paint())
      ..drawCircle(
        (kPinHead + const Offset(kPinArtPad, kPinArtPad)) * dpr,
        // A hair inside the photo's edge, so no map shows between the two.
        (_photoRadius - 0.5) * dpr,
        Paint()..blendMode = BlendMode.clear,
      );
    final picture = recorder.endRecording();
    final ring = picture.toImageSync(whole.width, whole.height);
    picture.dispose();
    return (whole: whole, ring: ring);
  }

  static void _free(Map<PinLook, ({ui.Image whole, ui.Image ring})> drawn) {
    for (final f in drawn.values) {
      f.whole.dispose();
      f.ring.dispose();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _free(_drawn);
    _drawn = {};
    super.dispose();
  }
}

/// One pin in a [kPinBox] marker. A finger lands on its head or its tail, as
/// on the widget it is a picture of.
class PinPicture extends StatefulWidget {
  const PinPicture({
    super.key,
    required this.frames,
    required this.look,
    this.photo,
    this.dimmed = false,
    this.fade,
  });

  final PinFrames frames;
  final PinLook look;

  /// The stored path of the place's photo. Until it is in, and with none,
  /// the head shows its place mark.
  final String? photo;

  /// Filtered out: faded to [kClusterDimmedOpacity].
  final bool dimmed;

  /// Fades the pin in and out as the map opens and gathers its bubbles.
  final Animation<double>? fade;

  @override
  State<PinPicture> createState() => _PinPictureState();
}

class _PinPictureState extends State<PinPicture>
    with SingleTickerProviderStateMixin {
  ImageStream? _stream;
  late final ImageStreamListener _listener =
      ImageStreamListener(_onPhoto, onError: _onError);
  ImageInfo? _photo;

  /// The original is being tried, after the small size failed.
  bool _original = false;

  /// Only a photo that arrives late fades in; one already in memory is there
  /// from the first frame.
  AnimationController? _arrival;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _resolve();
  }

  @override
  void didUpdateWidget(PinPicture old) {
    super.didUpdateWidget(old);
    if (old.photo == widget.photo) return;
    _original = false;
    _arrival?.value = 0;
    _photo?.dispose();
    _photo = null;
    _resolve();
  }

  /// The photo's small size, from the disk entry a list's thumb fills. A GIF
  /// is stored as its original only, so that is asked for when it fails, as
  /// PlaceImage does.
  void _resolve() {
    final url = ApiConfig.mediaUrl(
      widget.photo,
      variant: _original ? ImageVariant.full : ImageVariant.thumb,
    );
    final stream = url == null
        ? null
        : ResizeImage(
            CachedNetworkImageProvider(url, maxWidth: 320),
            width: _photoDecodeWidth,
          ).resolve(createLocalImageConfiguration(context));
    if (stream?.key == _stream?.key && stream != null) return;
    _stream?.removeListener(_listener);
    _stream = stream?..addListener(_listener);
  }

  void _onPhoto(ImageInfo info, bool synchronous) {
    if (!mounted) {
      info.dispose();
      return;
    }
    _photo?.dispose();
    _photo = info;
    // Already in memory: called back inside _resolve, and the build that
    // follows shows it.
    if (synchronous) return;
    setState(() {
      (_arrival ??= AnimationController(
        vsync: this,
        duration: GoYoMotion.quick,
      )).forward(from: 0);
    });
  }

  void _onError(Object _, StackTrace? _) {
    if (!mounted || _original) return;
    _original = true;
    // Not in the middle of the build that asked, if it failed at once.
    scheduleMicrotask(() {
      if (mounted && _original) setState(_resolve);
    });
  }

  @override
  void dispose() {
    _stream?.removeListener(_listener);
    _photo?.dispose();
    _arrival?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: kPinBox,
    painter: _PinPainter(
      frames: widget.frames,
      look: widget.look,
      photo: _photo?.image,
      opacity: widget.dimmed ? kClusterDimmedOpacity : 1,
      fade: widget.fade,
      arrival: _arrival,
    ),
  );
}

class _PinPainter extends CustomPainter {
  _PinPainter({
    required this.frames,
    required this.look,
    required this.photo,
    required this.opacity,
    required this.fade,
    required this.arrival,
  }) : super(repaint: Listenable.merge([frames, fade, arrival]));

  final PinFrames frames;
  final PinLook look;
  final ui.Image? photo;
  final double opacity;
  final Animation<double>? fade, arrival;

  @override
  void paint(Canvas canvas, Size size) {
    final frame = frames.of(look);
    final shown = opacity * (fade?.value ?? 1);
    if (frame == null || !(shown > 0)) return;
    final photo = this.photo;
    final arrived = photo == null ? 0.0 : (arrival?.value ?? 1.0);

    final picture = arrived == 1 ? frame.ring : frame.whole;
    canvas.drawImageRect(
      picture,
      Offset.zero & Size(picture.width.toDouble(), picture.height.toDouble()),
      (Offset.zero & kPinBox).inflate(kPinArtPad),
      Paint()
        ..color = Colors.white.withValues(alpha: shown)
        ..filterQuality = FilterQuality.low,
    );
    if (photo == null || arrived == 0) return;

    // Filling the disc and centred, as BoxFit.cover lays a photo out.
    final short = photo.width < photo.height ? photo.width : photo.height;
    final scale = 2 * _photoRadius / short;
    canvas.drawCircle(
      kPinHead,
      _photoRadius,
      Paint()
        ..color = Colors.white.withValues(alpha: shown * arrived)
        ..shader = ImageShader(
          photo,
          TileMode.clamp,
          TileMode.clamp,
          (Matrix4.identity()
                ..translateByDouble(
                  kPinHead.dx - photo.width * scale / 2,
                  kPinHead.dy - photo.height * scale / 2,
                  0,
                  1,
                )
                ..scaleByDouble(scale, scale, 1, 1))
              .storage,
          filterQuality: FilterQuality.medium,
        ),
    );
  }

  @override
  bool hitTest(Offset at) =>
      (at - kPinHead).distance <= kPinHeadRadius ||
      Rect.fromCenter(
        center: kPinHead + const Offset(0, kPinHeadRadius + 4),
        width: 12,
        height: 8,
      ).contains(at);

  @override
  bool shouldRepaint(_PinPainter old) =>
      old.look != look ||
      old.photo != photo ||
      old.opacity != opacity ||
      old.frames != frames ||
      old.fade != fade ||
      old.arrival != arrival;
}
