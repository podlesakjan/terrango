import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'map_config.dart';

class AppConfig {
  const AppConfig({
    required this.apiBaseUrl,
    required this.websocketUrl,
    required this.mapDefaultZoom,
    required this.mapboxAccessToken,
    required this.mapStyleUri,
    required this.admobBannerAndroidUnitId,
    required this.admobBannerIosUnitId,
    required this.apiBearerToken,
  });

  final String apiBaseUrl;
  final String websocketUrl;
  final double mapDefaultZoom;
  final String mapboxAccessToken;
  final String mapStyleUri;
  final String admobBannerAndroidUnitId;
  final String admobBannerIosUnitId;
  final String apiBearerToken;

  factory AppConfig.fromEnvironment() {
    final rawApiBaseUrl = dotenv.env['API_BASE_URL'] ?? 'https://terrango.onrender.com/api/v1';
    final mapStyleUri = dotenv.env['MAPBOX_STYLE_URI'] ??
        dotenv.env['MAPBOX_OUTDOOR_STYLE_URI'] ??
        dotenv.env['MAPBOX_DARK_STYLE_URI'] ??
        'mapbox://styles/mapbox/outdoors-v12';

    return AppConfig(
      apiBaseUrl: _normalizeApiBaseUrl(rawApiBaseUrl),
      websocketUrl: dotenv.env['WEBSOCKET_URL'] ?? 'wss://terrango.onrender.com',
      mapDefaultZoom: double.tryParse(dotenv.env['MAP_DEFAULT_ZOOM'] ?? '') ?? MapDisplayConfig.defaultZoom,
      mapboxAccessToken: dotenv.env['MAPBOX_ACCESS_TOKEN'] ?? '',
      mapStyleUri: mapStyleUri,
      admobBannerAndroidUnitId: dotenv.env['ADMOB_BANNER_ANDROID_UNIT_ID'] ?? 'ca-app-pub-3940256099942544/6300978111',
      admobBannerIosUnitId: dotenv.env['ADMOB_BANNER_IOS_UNIT_ID'] ?? 'ca-app-pub-3940256099942544/2934735716',
      apiBearerToken: dotenv.env['API_BEARER_TOKEN'] ?? '',
    );
  }

  static String _normalizeApiBaseUrl(String value) {
    var baseUrl = value.trim();
    while (baseUrl.endsWith('/')) {
      baseUrl = baseUrl.substring(0, baseUrl.length - 1);
    }

    if (!baseUrl.endsWith('/api/v1')) {
      if (baseUrl.endsWith('/api')) {
        baseUrl = '$baseUrl/v1';
      } else {
        baseUrl = '$baseUrl/api/v1';
      }
    }

    return '$baseUrl/';
  }
}
