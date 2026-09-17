import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import '../app_theme.dart';

/// The app's one offline banner, and the room it needs above [child].
///
/// The banner used to float over the page. On Explore it sliced the search bar
/// in half and the field underneath could not be tapped (QA A-08); it sat over
/// the itinerary page's header too. So while offline the banner is measured,
/// and [child]'s top safe-area inset grows by its height: every page positions
/// its top chrome from that inset, so each one moves below the banner on its
/// own, while full-bleed backgrounds such as Explore's map stay full-bleed
/// under it. Measured rather than assumed, because the pill's height follows
/// the text size (38 dp at 1.0, 52 dp at 2.0).
class OfflineBannerLayer extends StatefulWidget {
  const OfflineBannerLayer({
    super.key,
    required this.offline,
    required this.child,
  });

  /// True while the device has no network.
  final ValueListenable<bool> offline;
  final Widget child;

  @override
  State<OfflineBannerLayer> createState() => _OfflineBannerLayerState();
}

class _OfflineBannerLayerState extends State<OfflineBannerLayer> {
  double _bannerHeight = 0;

  void _onBannerHeight(double height) {
    if (!mounted || height == _bannerHeight) return;
    setState(() => _bannerHeight = height);
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: widget.offline,
      child: widget.child,
      builder: (context, offline, child) {
        final media = MediaQuery.of(context);
        return Stack(
          children: [
            // Eased rather than snapped, so losing the connection does not
            // jolt the page by the banner's height in a single frame.
            TweenAnimationBuilder<double>(
              tween: Tween(end: offline ? _bannerHeight : 0),
              duration:
                  GoYoMotion.calm(context) ? Duration.zero : GoYoMotion.quick,
              curve: GoYoMotion.settleCurve,
              child: child,
              builder: (context, inset, child) => MediaQuery(
                data: media.copyWith(
                  padding:
                      media.padding.copyWith(top: media.padding.top + inset),
                  viewPadding: media.viewPadding
                      .copyWith(top: media.viewPadding.top + inset),
                ),
                child: child!,
              ),
            ),
            if (offline) _OfflineBanner(onHeight: _onBannerHeight),
          ],
        );
      },
    );
  }
}

/// A thin strip that appears only while the device has no network.
///
/// Deliberately not a snackbar or a dialog: this is a standing condition, not
/// an event, and it must not steal a tap or cover the nav bar. It sits above
/// the tab layer and below nothing.
class _OfflineBanner extends StatelessWidget {
  const _OfflineBanner({required this.onHeight});

  final ValueChanged<double> onHeight;

  @override
  Widget build(BuildContext context) {
    return Positioned(
      left: 0,
      right: 0,
      top: 0,
      // Outside the Material, not inside it: a transparent-coloured Material is
      // still a canvas, and a canvas absorbs every hit in its box -- which
      // spanned the status bar and the banner, so a tap there never reached
      // the page.
      child: IgnorePointer(
        child: Material(
          color: Colors.transparent,
          child: SafeArea(
            bottom: false,
            child: _ReportHeight(
              onHeight: onHeight,
              child: Container(
                margin: const EdgeInsets.fromLTRB(12, 6, 12, 0),
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                decoration: BoxDecoration(
                  color: GoYo.inverseSurface,
                  borderRadius: BorderRadius.circular(GoYoRadius.pill),
                  boxShadow: GoYo.floatShadow,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(Icons.cloud_off_rounded,
                        size: GoYoIconSize.small, color: GoYo.onInverseSurface),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        "You're offline — showing what GoYo saved",
                        style: GoYoType.caption
                            .copyWith(color: GoYo.onInverseSurface),
                        overflow: TextOverflow.ellipsis,
                      ),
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
}

/// Reports its child's laid-out height after each layout that changes it.
class _ReportHeight extends SingleChildRenderObjectWidget {
  const _ReportHeight({required this.onHeight, required super.child});

  final ValueChanged<double> onHeight;

  @override
  _RenderReportHeight createRenderObject(BuildContext context) =>
      _RenderReportHeight(onHeight);

  @override
  void updateRenderObject(
      BuildContext context, _RenderReportHeight renderObject) {
    renderObject.onHeight = onHeight;
  }
}

class _RenderReportHeight extends RenderProxyBox {
  _RenderReportHeight(this.onHeight);

  ValueChanged<double> onHeight;
  double? _reported;

  @override
  void performLayout() {
    super.performLayout();
    final height = size.height;
    if (height == _reported) return;
    _reported = height;
    // After the frame: reporting mid-layout would rebuild during layout.
    WidgetsBinding.instance.addPostFrameCallback((_) => onHeight(height));
  }
}
