import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';

import '../api_config.dart';
import '../app_theme.dart';
import '../models/photo_report_reason.dart';
import '../services/report_categories.dart';
import 'action_popover.dart';
import 'place_image.dart';
import 'soft.dart';

/// One photo the viewer can show.
@immutable
class ViewerPhoto {
  const ViewerPhoto({
    required this.path,
    required this.tag,
    this.id,
    this.mine = false,
    this.pending = false,
    this.originKey,
  });

  /// The stored value (`/uploads/…`), as [PlaceImage] takes it.
  final dynamic path;

  /// Stays with the photo through a replace, so its page keeps its place.
  final Object tag;

  final int? id;

  /// The traveller's own: only these offer Replace and Delete.
  final bool mine;

  /// Held for review (the photo safety check was unsure, or it was
  /// reported): only its owner sees it, and the viewer says so.
  final bool pending;

  /// The thumbnail this photo was opened from. The viewer grows out of it
  /// and shrinks back into it, when it is still on screen.
  final GlobalKey? originKey;

  ViewerPhoto withPath(dynamic newPath, {bool? pending}) => ViewerPhoto(
      path: newPath,
      tag: tag,
      id: id,
      mine: mine,
      pending: pending ?? this.pending,
      originKey: originKey);
}

/// Full-screen photos, in the manner of Google Photos.
///
/// Black, the photo as large as the screen allows and never cropped. Swipe
/// sideways between the spot's photos; pinch or double-tap to zoom (a zoomed
/// photo pans instead of turning the page); a single tap hides the controls;
/// swipe down, the close button, Back or Escape to close. Your own photos
/// carry a menu with Replace and Delete.
///
/// The photo grows out of the thumbnail it was opened from and goes back into
/// it. That is drawn here rather than by a Hero: the spot card is a bottom
/// sheet, and Flutter only flies heroes between page routes. With reduced
/// motion the whole viewer cross-fades instead.
class PhotoViewer extends StatefulWidget {
  const PhotoViewer._({
    required this.photos,
    required this.initialIndex,
    this.onReplace,
    this.onDelete,
    this.onReport,
    this.isPending,
  });

  final List<ViewerPhoto> photos;
  final int initialIndex;

  /// Returns the photo's new path, or null when nothing changed.
  final Future<String?> Function(ViewerPhoto photo)? onReplace;

  /// Returns whether the photo is gone.
  final Future<bool> Function(ViewerPhoto photo)? onDelete;

  /// Report someone else's photo for [reason]; returns whether a case was
  /// opened. The whole reason travels, not its key: a category the admins
  /// added after this build shipped has no entry in [kPhotoReportReasons] to
  /// be looked up in, and the report page preselects what it is handed.
  ///
  /// Nothing here reads the answer -- see PlaceSheetDeps.reportPhoto, which
  /// says what it means for the hosts that might.
  final Future<bool> Function(ViewerPhoto photo, PhotoReportReason reason)?
      onReport;

  /// Whether a photo is held for review now: asked after a replace, because
  /// the new file is judged afresh.
  final bool Function(ViewerPhoto photo)? isPending;

  /// The spinner over a photo still on its way. Tests switch it off: with no
  /// network the photo never arrives, and an endless spinner never lets a
  /// test settle.
  @visibleForTesting
  static bool showLoadingSpinner = true;

  /// Opens over everything, on the root navigator, so Back returns to
  /// whatever it was opened from.
  static Future<void> show(
    BuildContext context, {
    required List<ViewerPhoto> photos,
    int initialIndex = 0,
    Future<String?> Function(ViewerPhoto photo)? onReplace,
    Future<bool> Function(ViewerPhoto photo)? onDelete,
    Future<bool> Function(ViewerPhoto photo, PhotoReportReason reason)?
        onReport,
    bool Function(ViewerPhoto photo)? isPending,
  }) {
    if (photos.isEmpty) return Future<void>.value();
    final calm = GoYoMotion.calm(context);
    return Navigator.of(context, rootNavigator: true).push(PageRouteBuilder<void>(
      opaque: false,
      transitionDuration: GoYoMotion.settle,
      reverseTransitionDuration: GoYoMotion.settle,
      pageBuilder: (_, _, _) => PhotoViewer._(
        photos: photos,
        initialIndex: initialIndex.clamp(0, photos.length - 1),
        onReplace: onReplace,
        onDelete: onDelete,
        onReport: onReport,
        isPending: isPending,
      ),
      // The black and the controls fade with the route inside the viewer,
      // so a swipe down can fade them too; the photo flies on its own.
      transitionsBuilder: (_, anim, _, child) =>
          calm ? FadeTransition(opacity: anim, child: child) : child,
    ));
  }

  @override
  State<PhotoViewer> createState() => _PhotoViewerState();
}

class _PhotoViewerState extends State<PhotoViewer>
    with SingleTickerProviderStateMixin {
  late List<ViewerPhoto> _photos = [...widget.photos];
  late int _index = widget.initialIndex;
  late final PageController _pages =
      PageController(initialPage: widget.initialIndex);
  final _menuKey = GlobalKey();

  /// What the report popover offers. The shipped six until the admins' list
  /// lands, and still the shipped six if it never does ([fetchReportReasons]
  /// falls back for every failure): a chooser with nothing in it is a dead
  /// end the traveller cannot act on.
  List<PhotoReportReason> _reasons = kPhotoReportReasons;
  bool _reasonsAsked = false;

  bool _zoomed = false;
  bool _chrome = true;
  bool _busy = false;

  /// Where the photo opened from, and where it goes back to. Read again as
  /// the route starts closing, however it closes (the button, a swipe down,
  /// Escape or the system Back): the strip behind may have scrolled, and a
  /// photo swiped to is not the one that was tapped.
  Rect? _origin;
  bool _returnRead = false;

  /// The last photo was deleted: its tile is gone, so there is nothing to
  /// shrink back into.
  bool _noReturn = false;

  /// The swipe down: the photo's offset, following the finger one to one and
  /// sprung back from wherever it is when let go.
  late final AnimationController _drag =
      AnimationController.unbounded(vsync: this);
  bool _dragging = false;

  @override
  void initState() {
    super.initState();
    _origin = _rectOf(_photos[_index].originKey);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _warm(_index);
    });
  }

  @override
  void dispose() {
    _drag.dispose();
    _pages.dispose();
    super.dispose();
  }

  static Rect? _rectOf(GlobalKey? key) {
    final box = key?.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize || !box.attached) return null;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  /// The screen's own width in pixels, and never more than the stored file.
  int _decodeWidth(BuildContext context) {
    final px = MediaQuery.sizeOf(context).width *
        MediaQuery.devicePixelRatioOf(context);
    return math.min(px.round(), 1600);
  }

  /// The photos either side, fetched while this one is looked at, so a swipe
  /// lands on a sharp picture. Best effort: a failure here is the page's own
  /// to show when it is reached.
  void _warm(int i) {
    final width = _decodeWidth(context);
    for (final j in [i - 1, i + 1]) {
      if (j < 0 || j >= _photos.length) continue;
      final url = ApiConfig.mediaUrl(_photos[j].path, variant: ImageVariant.full);
      if (url == null) continue;
      precacheImage(
        ResizeImage(CachedNetworkImageProvider(url), width: width),
        context,
        onError: (_, _) {},
      );
    }
  }

  void _close() {
    final route = ModalRoute.of(context);
    if (route == null || !route.isCurrent) return;
    Navigator.of(context).pop();
  }

  /// The rect to fly from, or back into once the route is closing.
  Rect? _flyRect(Animation<double> route) {
    if (route.status == AnimationStatus.reverse && !_returnRead) {
      _returnRead = true;
      _origin = _noReturn ? null : _rectOf(_photos[_index].originKey);
    }
    return _origin;
  }

  // ── Swipe down to close ────────────────────────────────────────────────

  void _dragStart() {
    if (_zoomed) return;
    _drag.stop();
    _dragging = true;
  }

  void _dragBy(double dy) {
    if (_dragging) _drag.value += dy;
  }

  void _dragEnd(double velocity) {
    if (!_dragging) return;
    _dragging = false;
    final offset = _drag.value;
    // Decided on where the flick was going, not where it was let go: a short
    // fast flick closes, a long slow drag put back does not.
    const rate = 0.99;
    final projected = offset + (velocity / 1000) * rate / (1 - rate);
    if (projected.abs() > 140 && projected.sign == offset.sign) {
      _close();
      return;
    }
    if (GoYoMotion.calm(context)) {
      _drag.value = 0;
      return;
    }
    // Critically damped, carrying the finger's speed: back without a bounce.
    _drag.animateWith(SpringSimulation(
      SpringDescription.withDampingRatio(mass: 1, stiffness: 440, ratio: 1),
      offset,
      0,
      velocity,
    ));
  }

  void _dragCancel() {
    if (!_dragging) return;
    _dragEnd(0);
  }

  // ── Your own photo ─────────────────────────────────────────────────────

  /// Read once a viewer, as the menu over someone else's photo opens: one
  /// tap before the reasons are shown, so the admins' wording is usually
  /// there by the time the popover is, and never spent at all by a
  /// traveller who only looks at photos.
  ///
  /// No `setState`: nothing the viewer paints reads [_reasons]. The popover
  /// reads it when it opens, which is after this lands or not at all, and a
  /// rebuild claiming the screen had changed would be a rebuild for nothing.
  void _loadReasons() {
    if (_reasonsAsked) return;
    _reasonsAsked = true;
    fetchReportReasons().then((reasons) {
      if (mounted) _reasons = reasons;
    });
  }

  Future<void> _openMenu() async {
    final photo = _photos[_index];
    if (!photo.mine) {
      _loadReasons();
      await ActionPopover.show(
        context: context,
        anchorKey: _menuKey,
        actions: [
          PopoverAction(
            icon: Icons.flag_outlined,
            label: 'Report photo',
            onSelected: () => _askToReport(photo),
          ),
        ],
      );
      return;
    }
    await ActionPopover.show(
      context: context,
      anchorKey: _menuKey,
      actions: [
        if (widget.onReplace != null)
          PopoverAction(
            icon: Icons.photo_library_rounded,
            label: 'Replace photo',
            onSelected: () => _replace(photo),
          ),
        if (widget.onDelete != null)
          PopoverAction(
            icon: Icons.delete_outline_rounded,
            label: 'Delete photo',
            destructive: true,
            onSelected: () => _askToDelete(photo),
          ),
      ],
    );
  }

  Future<void> _replace(ViewerPhoto photo) async {
    setState(() => _busy = true);
    final path = await widget.onReplace!(photo);
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (path != null && path.isNotEmpty) {
        _photos = [
          for (final p in _photos)
            p.tag == photo.tag
                ? p.withPath(path, pending: widget.isPending?.call(photo))
                : p,
        ];
      }
    });
  }

  // Choosing a reason opens the page the report is written and sent on
  // (task B7); the backdrop is the cancel, and nothing has reached the
  // server by the time one is chosen.
  void _askToReport(ViewerPhoto photo) => ActionPopover.show(
        context: context,
        anchorKey: _menuKey,
        header: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text("What's wrong with this photo?", style: GoYoType.heading),
            const SizedBox(height: GoYoSpace.xs),
            Text('GoYo will look at it.', style: GoYoType.subtle),
          ],
        ),
        actions: [
          for (final reason in _reasons)
            PopoverAction(
              icon: reason.icon,
              label: reason.label,
              onSelected: () => _report(photo, reason),
            ),
        ],
      );

  /// The await here spans a pushed route, not a request: since task B7 the
  /// traveller writes the report on a page of their own, and [_busy] stays
  /// set for as long as they spend on it. Nothing of that shows while the
  /// page covers the viewer -- it is the spinner in place of the menu button
  /// (photo_viewer.dart:528) -- and it is shared with the replace and delete
  /// paths, so it is left exactly as it was.
  Future<void> _report(ViewerPhoto photo, PhotoReportReason reason) async {
    setState(() => _busy = true);
    await widget.onReport!(photo, reason);
    if (mounted) setState(() => _busy = false);
  }

  // There is no undo, so it asks; the backdrop is the cancel.
  void _askToDelete(ViewerPhoto photo) => ActionPopover.show(
        context: context,
        anchorKey: _menuKey,
        header: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('Delete this photo?', style: GoYoType.heading),
            const SizedBox(height: GoYoSpace.xs),
            Text(
              "It comes off this spot for everyone. This can't be undone.",
              style: GoYoType.subtle,
            ),
          ],
        ),
        actions: [
          PopoverAction(
            icon: Icons.delete_outline_rounded,
            label: 'Delete photo',
            destructive: true,
            onSelected: () => _delete(photo),
          ),
        ],
      );

  Future<void> _delete(ViewerPhoto photo) async {
    setState(() => _busy = true);
    final gone = await widget.onDelete!(photo);
    if (!mounted) return;
    if (!gone) {
      setState(() => _busy = false);
      return;
    }
    final left = [..._photos.where((p) => p.tag != photo.tag)];
    if (left.isEmpty) {
      // Nothing to go back into: the tile is gone too.
      _noReturn = true;
      Navigator.of(context).pop();
      return;
    }
    setState(() {
      _busy = false;
      _photos = left;
      _index = math.min(_index, left.length - 1);
      _zoomed = false;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _pages.hasClients && _pages.page?.round() != _index) {
        _pages.jumpToPage(_index);
      }
    });
  }

  // ── Build ──────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final route = ModalRoute.of(context)!.animation!;
    final calm = GoYoMotion.calm(context);
    final height = MediaQuery.sizeOf(context).height;
    final decodeWidth = _decodeWidth(context);
    final many = _photos.length > 1;

    final pages = PageView.builder(
      controller: _pages,
      physics: _zoomed ? const NeverScrollableScrollPhysics() : null,
      itemCount: _photos.length,
      onPageChanged: (i) {
        setState(() {
          _index = i;
          _zoomed = false;
        });
        _warm(i);
      },
      itemBuilder: (context, i) {
        final photo = _photos[i];
        return Semantics(
          image: true,
          label: many ? 'Photo ${i + 1} of ${_photos.length}' : 'Photo',
          child: _ZoomPage(
            key: ValueKey(photo.tag),
            photo: photo,
            decodeWidth: decodeWidth,
            onZoomed: (z) {
              if (i == _index && z != _zoomed) setState(() => _zoomed = z);
            },
            onTap: () => setState(() => _chrome = !_chrome),
            onDragStart: _dragStart,
            onDragBy: _dragBy,
            onDragEnd: _dragEnd,
            onDragCancel: _dragCancel,
          ),
        );
      },
    );

    final current = _photos[_index];
    final chrome = SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.symmetric(
            horizontal: GoYoSpace.sm, vertical: GoYoSpace.xs),
        child: Row(
          children: [
            _RoundButton(
              icon: Icons.close_rounded,
              label: 'Close',
              onTap: _close,
            ),
            Expanded(
              child: many
                  ? Text(
                      '${_index + 1} of ${_photos.length}',
                      textAlign: TextAlign.center,
                      style: GoYoType.strong.copyWith(color: Colors.white),
                    )
                  : const SizedBox.shrink(),
            ),
            if (_busy)
              const SizedBox.square(
                dimension: 44,
                child: Center(
                  child: SizedBox.square(
                    dimension: GoYoIconSize.regular,
                    child: CircularProgressIndicator(
                        strokeWidth: 2, color: Colors.white),
                  ),
                ),
              )
            else if ((current.mine &&
                    (widget.onReplace != null || widget.onDelete != null)) ||
                (!current.mine &&
                    current.id != null &&
                    widget.onReport != null))
              _RoundButton(
                key: _menuKey,
                icon: Icons.more_horiz_rounded,
                label: 'Photo options',
                onTap: _openMenu,
              )
            else
              const SizedBox.square(dimension: 44),
          ],
        ),
      ),
    );

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.escape): _close,
        },
        child: Focus(
          autofocus: true,
          // Messages from Replace / Delete show here, over the photo, and
          // not on the card underneath where nobody could read them.
          child: Scaffold(
            backgroundColor: Colors.transparent,
            body: AnimatedBuilder(
              animation: Listenable.merge([route, _drag]),
              child: pages,
              builder: (context, pages) {
                final dy = _drag.value;
                final pulled = (dy.abs() / (height * 0.4)).clamp(0.0, 1.0);
                final shown = route.value * (1 - pulled);
                // The photo shrinks a little as it is pulled away, as it
                // would be if it were being lifted off the screen.
                final shrink = 1 - 0.2 * (dy.abs() / height).clamp(0.0, 1.0);
                return Stack(
                  fit: StackFit.expand,
                  children: [
                    ColoredBox(color: Colors.black.withValues(alpha: shown)),
                    _Fly(
                      animation: route,
                      origin: calm ? null : _flyRect(route),
                      child: Transform.translate(
                        offset: Offset(0, dy * route.value),
                        child: Transform.scale(scale: shrink, child: pages),
                      ),
                    ),
                    Align(
                      alignment: Alignment.topCenter,
                      child: IgnorePointer(
                        key: const ValueKey('viewer-chrome'),
                        ignoring: !_chrome || dy != 0,
                        // Follows the route and the finger frame by frame;
                        // only showing and hiding them is animated.
                        child: Opacity(
                          opacity: shown,
                          child: AnimatedOpacity(
                          opacity: _chrome ? 1 : 0,
                          duration: GoYoMotion.quick,
                          child: DecoratedBox(
                            // Keeps white controls readable over a bright sky.
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [
                                  Colors.black.withValues(alpha: 0.55),
                                  Colors.transparent,
                                ],
                              ),
                            ),
                            child: chrome,
                          ),
                        ),
                        ),
                      ),
                    ),
                    // Only its owner ever sees a photo held for review, and
                    // is told why nobody else does yet.
                    if (_photos[_index].pending)
                      Align(
                        alignment: Alignment.bottomCenter,
                        child: SafeArea(
                          top: false,
                          child: Opacity(
                            opacity: shown,
                            child: Padding(
                              padding: const EdgeInsets.only(
                                  bottom: GoYoSpace.lg),
                              child: DecoratedBox(
                                key: const ValueKey('viewer-pending'),
                                decoration: BoxDecoration(
                                  color: GoYo.abyss.withValues(alpha: 0.72),
                                  borderRadius:
                                      BorderRadius.circular(GoYoRadius.chip),
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: GoYoSpace.md,
                                      vertical: GoYoSpace.sm),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      const Icon(Icons.schedule_rounded,
                                          size: GoYoIconSize.small,
                                          color: GoYo.brass),
                                      const SizedBox(width: GoYoSpace.sm),
                                      Text(
                                        'Waiting for review: only you can '
                                        'see it',
                                        style: GoYoType.caption
                                            .copyWith(color: Colors.white),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

/// Grows the photo out of [origin] as the route opens, and back into it as
/// it closes. The whole screen is scaled to the thumbnail's width and clipped
/// to the thumbnail, so the photo starts where the thumbnail was and the same
/// size.
class _Fly extends StatelessWidget {
  const _Fly({required this.animation, required this.origin, required this.child});

  final Animation<double> animation;
  final Rect? origin;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final from = origin;
    final t = animation.status == AnimationStatus.reverse
        // The way back mirrors the way in.
        ? GoYoMotion.settleCurve.flipped.transform(animation.value)
        : GoYoMotion.settleCurve.transform(animation.value);
    final screen = Offset.zero & MediaQuery.sizeOf(context);
    // Settled, or with nowhere to fly from, it is simply the screen. The
    // same widgets either way: changing the tree's shape as the flight ends
    // or begins would rebuild the pages, and a closing viewer jumped back to
    // the photo it opened on.
    final at = from == null ? 1.0 : math.min(t, 1.0);
    final clip = from == null ? screen : Rect.lerp(from, screen, at)!;
    final start = from == null
        ? 1.0
        : math.max(from.width / screen.width, from.height / screen.height);
    return Stack(children: [
      Positioned.fromRect(
        key: const ValueKey('viewer-fly'),
        rect: clip,
        child: ClipRRect(
          borderRadius:
              BorderRadius.circular(lerpDouble(GoYoRadius.chip, 0, at)!),
          child: OverflowBox(
            minWidth: screen.width,
            maxWidth: screen.width,
            minHeight: screen.height,
            maxHeight: screen.height,
            child: Transform.scale(
              scale: lerpDouble(start, 1, at)!,
              child: child,
            ),
          ),
        ),
      ),
    ]);
  }
}

/// One photo: zooms on a pinch or a double-tap, and hands a one-finger drag
/// at rest to the viewer as a swipe down.
class _ZoomPage extends StatefulWidget {
  const _ZoomPage({
    super.key,
    required this.photo,
    required this.decodeWidth,
    required this.onZoomed,
    required this.onTap,
    required this.onDragStart,
    required this.onDragBy,
    required this.onDragEnd,
    required this.onDragCancel,
  });

  final ViewerPhoto photo;
  final int decodeWidth;
  final ValueChanged<bool> onZoomed;
  final VoidCallback onTap;
  final VoidCallback onDragStart;
  final ValueChanged<double> onDragBy;
  final ValueChanged<double> onDragEnd;
  final VoidCallback onDragCancel;

  @override
  State<_ZoomPage> createState() => _ZoomPageState();
}

class _ZoomPageState extends State<_ZoomPage>
    with SingleTickerProviderStateMixin {
  final _view = TransformationController();
  late final AnimationController _zoom =
      AnimationController(vsync: this, duration: GoYoMotion.settle);
  Animation<Matrix4>? _zoomTo;
  Offset _tapAt = Offset.zero;
  bool _zoomed = false;
  bool _dragging = false;
  int _attempt = 0;

  static const double _doubleTapScale = 2.5;

  @override
  void initState() {
    super.initState();
    _view.addListener(_onTransform);
    _zoom.addListener(() {
      final to = _zoomTo;
      if (to != null) _view.value = to.value;
    });
  }

  @override
  void dispose() {
    _zoom.dispose();
    _view.dispose();
    super.dispose();
  }

  void _onTransform() {
    final z = _view.value.getMaxScaleOnAxis() > 1.01;
    if (z != _zoomed) {
      setState(() => _zoomed = z);
      widget.onZoomed(z);
    }
  }

  /// Zooms in on the point tapped, or back out to the whole photo.
  void _doubleTap() {
    final Matrix4 target;
    if (_zoomed) {
      target = Matrix4.identity();
    } else {
      const s = _doubleTapScale;
      target = Matrix4.identity()
        ..setEntry(0, 0, s)
        ..setEntry(1, 1, s)
        ..setEntry(0, 3, -_tapAt.dx * (s - 1))
        ..setEntry(1, 3, -_tapAt.dy * (s - 1));
    }
    if (GoYoMotion.calm(context)) {
      _view.value = target;
      return;
    }
    _zoomTo = Matrix4Tween(begin: _view.value, end: target).animate(
        CurvedAnimation(parent: _zoom, curve: GoYoMotion.settleCurve));
    _zoom.forward(from: 0);
  }

  Future<void> _retry() async {
    final url = ApiConfig.mediaUrl(widget.photo.path, variant: ImageVariant.full);
    if (url != null) await CachedNetworkImage.evictFromCache(url);
    if (mounted) setState(() => _attempt++);
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onTap,
      onDoubleTapDown: (d) => _tapAt = d.localPosition,
      onDoubleTap: _doubleTap,
      child: InteractiveViewer(
        transformationController: _view,
        minScale: 1,
        maxScale: 4,
        // At rest a one-finger drag is the swipe down, not a pan of a photo
        // that already fits; once zoomed it pans.
        panEnabled: _zoomed,
        onInteractionStart: (d) {
          // The fingers win over a double-tap zoom still under way.
          _zoom.stop();
          if (!_zoomed && d.pointerCount == 1) {
            _dragging = true;
            widget.onDragStart();
          }
        },
        onInteractionUpdate: (d) {
          if (!_dragging) return;
          if (d.pointerCount > 1) {
            // A second finger: this is a pinch after all.
            _dragging = false;
            widget.onDragCancel();
            return;
          }
          widget.onDragBy(d.focalPointDelta.dy);
        },
        onInteractionEnd: (d) {
          if (!_dragging) return;
          _dragging = false;
          widget.onDragEnd(d.velocity.pixelsPerSecond.dy);
        },
        child: SizedBox.expand(
          child: PlaceImage(
            key: ValueKey(_attempt),
            path: widget.photo.path,
            size: ImageVariant.full,
            fit: BoxFit.contain,
            decodeWidth: widget.decodeWidth,
            placeholderOverlay: PhotoViewer.showLoadingSpinner
                ? const Center(
                    key: ValueKey('viewer-loading'),
                    child: SizedBox.square(
                      dimension: GoYoIconSize.regular,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.white70),
                    ),
                  )
                : null,
            errorBuilder: (_) => _LoadFailed(onRetry: _retry),
          ),
        ),
      ),
    );
  }
}

class _LoadFailed extends StatelessWidget {
  const _LoadFailed({required this.onRetry});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.broken_image_outlined,
              size: GoYoIconSize.large, color: Colors.white70),
          const SizedBox(height: GoYoSpace.sm),
          Text(
            "Couldn't load this photo",
            style: GoYoType.strong.copyWith(color: Colors.white),
          ),
          const SizedBox(height: GoYoSpace.md),
          SoftPressable(
            onTap: onRetry,
            semanticLabel: 'Try again',
            builder: (context, _) => Container(
              padding: const EdgeInsets.symmetric(
                  horizontal: GoYoSpace.lg, vertical: GoYoSpace.sm),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(GoYoRadius.chip),
              ),
              child: Text('Try again',
                  style: GoYoType.strong.copyWith(color: Colors.white)),
            ),
          ),
        ],
      ),
    );
  }
}

/// A 44 pt round control over a photo.
class _RoundButton extends StatelessWidget {
  const _RoundButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return SoftPressable(
      onTap: onTap,
      semanticLabel: label,
      builder: (context, _) => SizedBox.square(
        dimension: 44,
        child: DecoratedBox(
          decoration: BoxDecoration(
            // A photo's scrim: dark on any picture.
            color: GoYo.abyss.withValues(alpha: 0.45),
            shape: BoxShape.circle,
          ),
          child: Icon(icon, size: GoYoIconSize.regular, color: Colors.white),
        ),
      ),
    );
  }
}
