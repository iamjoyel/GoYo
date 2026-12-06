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

  /// Closing to 85% of the spread at the floor engages; less is a wobble.
  static const double pinchPastFloor = 0.85;

  /// Spread ratio at progress 1: far enough to feel deliberate in one hand.
  static const double pinchFull = 0.35;

  /// Half a step above the floor, so the hand-back cannot re-engage at once.
  static const double exitZoom = 4.5;

  /// Decode the texture as the map nears the floor; the pinch never waits.
  static const double warmBelowZoom = floorZoom + 1;

  /// A zoom's gap above the warm line, so panning near it cannot thrash.
  static const double releaseAboveZoom = floorZoom + 2;

  /// × rest radius: open enough to be meant, before the disc outgrows a phone.
  static const double exitRadiusFactor = 2.4;

  /// × rest radius: any smaller and the spots are too close to tap apart.
  static const double minRadiusFactor = 0.6;

  /// 2048×1024 is 8 MB on the GPU; 4096 would be 32 MB for a tablet's gain.
  static const String textureAsset = 'assets/globe/earth_2048.jpg';

  /// Must match pubspec's `shaders:` entry, which impellerc compiles.
  static const String shaderAsset = 'shaders/globe.frag';

  /// The map never waits on the globe: past this, it stays at its floor.
  static const Duration loadTimeout = Duration(milliseconds: 1500);
}
