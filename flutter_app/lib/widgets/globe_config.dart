/// The Explore globe's tuning, in one place.
///
/// The globe is reached by pinching on past the flat map's lowest zoom, so
/// [floorZoom] is Explore's `MapOptions.minZoom`: 4.0, unchanged from before
/// the globe. A first draft lowered it to 3.5 as a "pull zone", but that
/// changed where search and fit-all could land, so the floor stayed where it
/// was and the pinch carries on past it instead.
///
/// Never set the floor below 3. Explore's `CameraConstraint.contain` keeps the
/// viewport inside ±85.05°, and below zoom 3 the whole world (256·2^z px) gets
/// narrower than a 10" tablet held landscape (about 1280 px). `contain` then
/// has no centre that fits, returns null and refuses the move, so the map
/// sticks at whatever zoom it last managed.
abstract final class GlobeConfig {
  /// Build-time kill switch: false leaves Explore the flat map it was.
  static const bool enabled = true;

  /// Explore's minZoom, so every zoom from 4 to 18 behaves as it did before.
  static const double floorZoom = 4.0;

  /// A pinch closing past the floor engages the Earth surface once it asks
  /// for less than this zoom (a 3% closer spread); less is a wobble. The curl
  /// there is a twentieth of a pixel at the screen's edge.
  static const double pinchEngageZoom = 3.96;

  /// Load the floor's tiles as the map nears it; the pinch never waits.
  static const double warmBelowZoom = floorZoom + 1;

  /// A zoom's gap above the warm line, so panning near it cannot thrash.
  static const double releaseAboveZoom = floorZoom + 2;

  /// The resting globe's radius, as a share of the shorter side of the band
  /// the search chips and the list leave clear.
  static const double restRadiusShare = 0.45;

  /// × the zoom-3 globe at the equator: the resting globe is never bigger, so
  /// it is never half curled, wherever it faces.
  static const double restRadiusCap = 0.85;

  /// × rest radius: any smaller and the spots are too close to tap apart.
  static const double minRadiusFactor = 0.6;

  /// A pinch on the globe opened past the floor goes on as the flat map up
  /// to here, and resists beyond; the map takes over where the fingers lift.
  static const double gestureCeilingZoom = floorZoom + 1;

  /// Tiles slower than this are not waited for: the globe is drawn with the
  /// ones that have landed, sea for the rest, and fills in as they arrive.
  static const Duration loadTimeout = Duration(milliseconds: 1500);
}
