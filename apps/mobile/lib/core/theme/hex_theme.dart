/// Mobile Map (Mapbox) Hexagon Color Palette and Styling Configuration.
/// Specification source: docs/hex-colors.md
abstract class HexTheme {
  // Fill colors
  static const String fillOwned = '#2196F3';
  static const String fillEnemy = '#E53935';
  static const String fillFree = 'rgba(0, 0, 0, 0)';
  static const double fillOpacity = 0.4;

  // Stroke / Line colors
  static const String strokeCurrentLocation = '#FFD54F';
  static const String strokeOwned = '#1976D2';
  static const String strokeEnemy = '#D32F2F';
  static const String strokeFree = '#757575';
  static const double lineOpacity = 0.95;

  // Stroke / Line widths
  static const double strokeWidthCurrentLocation = 3.4;
  static const double strokeWidthDefault = 2.2;
}
