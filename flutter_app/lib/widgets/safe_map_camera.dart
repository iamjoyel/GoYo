import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../services/telemetry_service.dart';

/// Camera moves that refuse to poison the map.
///
/// `flutter_map`'s camera accepts a non-finite centre or zoom without
/// complaint, and from that moment `MarkerLayer` throws
/// `LatLng is not finite: LatLng(latitude:NaN, longitude:NaN)` on *every
/// frame* — the map is dead until the page is rebuilt, and the exception
/// handler ships a report each time. In production that was 3,474 identical
/// reports in four days, 85% of all telemetry, from a single bad move.
///
/// Every input path is already validated at its own call site, and the flood
/// happened anyway, which is the argument for checking here as well: this is
/// the one place all of them converge. A rejected move is reported with the
/// values that caused it, so the field tells us which input is at fault
/// instead of us guessing from the source.
extension SafeMapCamera on MapController {
  /// Move only if the destination can actually be represented.
  ///
  /// Returns false when it can't, leaving the camera untouched — a map showing
  /// the wrong place is recoverable, a map throwing every frame is not.
  bool moveSafe(LatLng target, double zoom, {String context = 'move'}) {
    if (_isFinite(target) && zoom.isFinite) {
      return move(target, zoom);
    }
    TelemetryService.instance.recordAnomaly(
      'MapCameraRejected($context)',
      'target=${target.latitude},${target.longitude} zoom=$zoom',
    );
    return false;
  }

  /// Fit, then check the camera survived it.
  ///
  /// The check has to come afterwards: `CameraFit` does its own arithmetic and
  /// can turn finite bounds into a NaN zoom — degenerate bounds divide a zero
  /// span by a zero span. If that happens the camera is put somewhere sane
  /// rather than left broken.
  bool fitSafe(
    CameraFit fit, {
    required LatLng fallbackCenter,
    double fallbackZoom = 6,
    String context = 'fit',
  }) {
    fitCamera(fit);
    final c = camera;
    if (_isFinite(c.center) && c.zoom.isFinite) return true;

    TelemetryService.instance.recordAnomaly(
      'MapCameraRejected($context)',
      'fit produced center=${c.center.latitude},${c.center.longitude} '
          'zoom=${c.zoom}',
    );
    move(fallbackCenter, fallbackZoom);
    return false;
  }

  static bool _isFinite(LatLng p) =>
      p.latitude.isFinite && p.longitude.isFinite;
}
