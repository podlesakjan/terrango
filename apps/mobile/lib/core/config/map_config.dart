/// Mobile Map Configuration Constants.
/// Specification source: docs/map-config.md
abstract class MapDisplayConfig {
  // Default coordinates (Prague)
  static const double defaultCenterLat = 50.0755;
  static const double defaultCenterLng = 14.4378;

  // Zoom levels
  static const double defaultZoom = 15.2;
  static const double zoomedOutThreshold = 11.0;

  // H3 Configuration
  static const int h3Resolution = 9;
  static const int viewportExpandKRing = 2;

  // Timing
  static const Duration viewportSyncDebounce = Duration(milliseconds: 350);
  static const Duration viewportSyncRetryDelay = Duration(milliseconds: 200);
  static const Duration pendingHexRetryTimeout = Duration(seconds: 3);
  static const Duration locationHeartbeatInterval = Duration(seconds: 12);
  static const Duration hexSourceRefreshDebounce = Duration(milliseconds: 60);
}