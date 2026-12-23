import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart' as geolocator;
import 'package:go_router/go_router.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import 'package:h3_flutter/h3_flutter.dart';
import 'package:mapbox_maps_flutter/mapbox_maps_flutter.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../../core/config/app_config.dart';
import '../../../core/config/map_config.dart';
import '../../../core/routing/app_router.dart';
import '../../../core/services/background_tracking_service.dart';
import '../../../core/theme/hex_theme.dart';
import '../../../data/datasources/game_api_data_source.dart';
import '../../../domain/entities/army_overview.dart';
import '../../../domain/entities/hex_tile.dart';
import '../../providers/app_providers.dart';

class MapScreen extends ConsumerStatefulWidget {
  const MapScreen({super.key, this.focusH3Index});

  final String? focusH3Index;

  @override
  ConsumerState<MapScreen> createState() => _MapScreenState();
}

class _MapScreenState extends ConsumerState<MapScreen>
    with WidgetsBindingObserver {
  static const _hexSourceId = 'hex_source';
  static const _hexFillLayerId = 'hex_fill_layer';
  static const _hexLineLayerId = 'hex_line_layer';

  final H3 _h3 = const H3Factory().load();
  final GlobalKey _mapWidgetKey = GlobalKey(debugLabel: 'terrango_mapbox');

  MapboxMap? _mapboxMap;
  StreamSubscription<geolocator.Position>? _positionSubscription;
  StreamSubscription<Map<String, dynamic>>? _socketEventsSubscription;
  geolocator.Position? _currentPosition;
  String? _currentH3Index;
  bool _styleReady = false;
  bool _cameraInitialized = false;
  bool _tapInteractionInstalled = false;
  bool _socketInitialized = false;
  bool _isWaitingForInitialLocation = true;
  bool _isLocationTrackingStarting = false;
  String? _initialLocationError;
  final Set<String> _loadedH3Indexes = <String>{};
  final Map<String, DateTime> _pendingH3Indexes = <String, DateTime>{};
  Timer? _viewportSyncDebounce;
  Timer? _pendingHexRetryTimer;
  bool _viewportSyncInProgress = false;
  bool _viewportSyncPending = false;
  Timer? _locationHeartbeatTimer;
  Timer? _hexSourceRefreshDebounceTimer;
  bool _hexSourceRefreshInProgress = false;
  List<HexTile>? _pendingHexSourceHexes;
  bool? _appliedWakeLockEnabled;
  bool? _appliedBackgroundTrackingEnabled;
  bool _isZoomedOut = false;

  BannerAd? _bannerAd;
  bool _bannerLoaded = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _listenToSocketEvents();
    _startLocationTracking();
    _initBannerAd();
  }

  void _listenToSocketEvents() {
    final controller = ref.read(gameSocketEventControllerProvider);
    _socketEventsSubscription = controller.events.listen((event) {
      final name = event['event'] as String?;
      if (name == 'connection_established') {
        _onSocketConnectionRestored();
      }
    });
  }

  void _onSocketConnectionRestored() {
    if (!mounted) {
      return;
    }
    _loadedH3Indexes.clear();
    _pendingH3Indexes.clear();
    _scheduleViewportSync(delay: Duration.zero);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      ref.read(gameSocketEventControllerProvider).resumeSession();
      _onSocketConnectionRestored();
      _sendLocationUpdateFromCurrentPosition();
      _ensureLocationHeartbeat();
      return;
    }

    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached ||
        state == AppLifecycleState.inactive) {
      _locationHeartbeatTimer?.cancel();
      _locationHeartbeatTimer = null;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _positionSubscription?.cancel();
    _socketEventsSubscription?.cancel();
    _viewportSyncDebounce?.cancel();
    _pendingHexRetryTimer?.cancel();
    _locationHeartbeatTimer?.cancel();
    _hexSourceRefreshDebounceTimer?.cancel();
    ref.read(gameSocketEventControllerProvider).disconnect();
    _bannerAd?.dispose();
    super.dispose();
  }

  Future<void> _startLocationTracking() async {
    if (_isLocationTrackingStarting || _positionSubscription != null) {
      return;
    }

    _isLocationTrackingStarting = true;
    try {
      final serviceEnabled = await geolocator.Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) {
        _setInitialLocationError('Turn on location services to open the map.');
        return;
      }

      var permission = await geolocator.Geolocator.checkPermission();
      if (permission == geolocator.LocationPermission.denied) {
        permission = await geolocator.Geolocator.requestPermission();
      }
      if (permission == geolocator.LocationPermission.denied ||
          permission == geolocator.LocationPermission.deniedForever) {
        _setInitialLocationError('Allow location access to open the map.');
        return;
      }

      final current = await geolocator.Geolocator.getCurrentPosition();
      if (!mounted) {
        return;
      }
      _onNewPosition(current);
      _ensureLocationHeartbeat();

      _positionSubscription = geolocator.Geolocator.getPositionStream(
        locationSettings: const geolocator.LocationSettings(
          accuracy: geolocator.LocationAccuracy.best,
          distanceFilter: 5,
        ),
      ).listen(_onNewPosition);
    } catch (_) {
      _setInitialLocationError('Unable to determine the current location.');
    } finally {
      _isLocationTrackingStarting = false;
    }
  }

  void _onNewPosition(geolocator.Position position) {
    final h3Index = _toH3IndexString(position.latitude, position.longitude);

    if (mounted) {
      setState(() {
        _currentPosition = position;
        _currentH3Index = h3Index;
        _isWaitingForInitialLocation = false;
        _initialLocationError = null;
      });
    }

    if (!_isZoomedOut) {
      _sendLocationUpdate(position, h3Index);
      _queueHexSourceRefresh();
    }
    _updateGpsPuck();
    _setInitialCameraIfPossible();
  }

  void _setInitialLocationError(String message) {
    if (!mounted) {
      return;
    }
    setState(() {
      _isWaitingForInitialLocation = false;
      _initialLocationError = message;
    });
  }

  void _retryInitialLocation() {
    if (_isLocationTrackingStarting || _positionSubscription != null) {
      return;
    }
    setState(() {
      _isWaitingForInitialLocation = true;
      _initialLocationError = null;
    });
    unawaited(_startLocationTracking());
  }

  void _ensureLocationHeartbeat() {
    if (_locationHeartbeatTimer != null) {
      return;
    }

    _locationHeartbeatTimer = Timer.periodic(MapDisplayConfig.locationHeartbeatInterval, (_) {
      _sendLocationUpdateFromCurrentPosition();
    });
  }

  void _sendLocationUpdateFromCurrentPosition() {
    final position = _currentPosition;
    final h3Index = _currentH3Index;
    if (position == null || h3Index == null || h3Index.isEmpty) {
      return;
    }
    _sendLocationUpdate(position, h3Index);
  }

  void _sendLocationUpdate(geolocator.Position position, String h3Index) {
    if (_isZoomedOut) {
      return;
    }
    ref.read(gameSocketEventControllerProvider).sendLocationUpdate(
      latitude: position.latitude,
      longitude: position.longitude,
      h3Index: h3Index,
      isMocked: position.isMocked,
    );
  }

  void _initBannerAd() {
    final config = ref.read(appConfigProvider);
    final adUnitId = Platform.isIOS
        ? config.admobBannerIosUnitId
        : config.admobBannerAndroidUnitId;

    final ad = BannerAd(
      adUnitId: adUnitId,
      size: AdSize.banner,
      request: const AdRequest(),
      listener: BannerAdListener(
        onAdLoaded: (ad) {
          if (!mounted) {
            ad.dispose();
            return;
          }
          setState(() {
            _bannerAd = ad as BannerAd;
            _bannerLoaded = true;
          });
        },
        onAdFailedToLoad: (ad, error) {
          ad.dispose();
        },
      ),
    );

    ad.load();
  }

  @override
  Widget build(BuildContext context) {
    final config = ref.watch(appConfigProvider);
    final hexesAsync = ref.watch(visibleHexesProvider);
    final nickname = ref.watch(nicknameProvider);
    final armyOverviewAsync = ref.watch(armyOverviewProvider);
    final wakeLockEnabled = ref.watch(wakeLockEnabledProvider);
    final backgroundTrackingEnabled = ref.watch(backgroundTrackingEnabledProvider);
    ref.watch(sessionSyncProvider);

    // Updating a Flutter MapWidget does not update its native GeoJSON source.
    // Refresh it whenever the repository receives another map grid payload.
    ref.listen<AsyncValue<List<HexTile>>>(visibleHexesProvider, (_, next) {
      final hexes = next.valueOrNull;
      if (hexes != null) {
        _markHexesLoaded(hexes);
        _queueHexSourceRefresh(hexes);
      }
    });

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      unawaited(
        _applyRuntimePreferences(
          wakeLockEnabled: wakeLockEnabled,
          backgroundTrackingEnabled: backgroundTrackingEnabled,
        ),
      );
    });

    ref.listen<SessionSyncState>(sessionSyncProvider, (previous, next) {
      if (previous?.hexDetailUpdate != next.hexDetailUpdate) {
        _showInfo('Hex details were refreshed from the server.');
      }
      if (previous?.armyUpdate != next.armyUpdate) {
        _showInfo('Army state was refreshed from the server.');
      }
      if (previous?.territoryUpdate != next.territoryUpdate) {
        _showInfo('Territory state was refreshed from the server.');
      }
      if (previous?.scoutResult != next.scoutResult) {
        _showInfo(_describeScoutResult(next.scoutResult));
      }
      if (previous?.battleResult != next.battleResult) {
        _showInfo(_describeBattleResult(next.battleResult));
      }
    });

    final isFocusedMap = widget.focusH3Index?.trim().isNotEmpty ?? false;

    return Scaffold(
      body: Stack(
        children: [
          Positioned.fill(
            child: !isFocusedMap && _isWaitingForInitialLocation
                ? const _InitialLocationLoading()
                : !isFocusedMap && _initialLocationError != null
                ? _InitialLocationError(
                    message: _initialLocationError!,
                    onRetry: _retryInitialLocation,
                  )
                : hexesAsync.when(
              data: (hexes) {
                return MapWidget(
                  key: _mapWidgetKey,
                  styleUri: config.mapStyleUri,
                  cameraOptions: _initialCameraOptions(),
                  onMapCreated: (mapboxMap) async {
                    _mapboxMap = mapboxMap;
                    await _setInitialCameraIfPossible();
                    if (!_tapInteractionInstalled) {
                      _tapInteractionInstalled = true;
                      mapboxMap.addInteraction(
                        TapInteraction.onMap((gestureContext) {
                          if (gestureContext.gestureState != GestureState.ended) {
                            return;
                          }
                          final tappedH3 = _toH3IndexString(
                            gestureContext.point.coordinates.lat.toDouble(),
                            gestureContext.point.coordinates.lng.toDouble(),
                          );
                          final currentHexes = ref.read(visibleHexesProvider).value ?? const <HexTile>[];
                          final tappedHex = _findHexByH3Index(currentHexes, tappedH3);
                          if (tappedHex != null && mounted) {
                            _openHexContextSheet(context, tappedHex, currentHexes);
                          }
                        }),
                        interactionID: 'hex-map-tap',
                      );
                    }
                  },
                  onStyleLoadedListener: (_) async {
                    _styleReady = true;
                    await _ensureGameLayers();
                    _queueHexSourceRefresh();
                    _updateGpsPuck();

                    if (!_cameraInitialized) {
                      await _setInitialCameraIfPossible();
                    }
                    _scheduleViewportSync();
                  },
                  onCameraChangeListener: (_) {
                    _scheduleViewportSync();
                  },
                );
              },
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (error, _) => Center(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text('Failed to load map: $error'),
                ),
              ),
            ),
          ),
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: _StatusBar(
              nickname: nickname.isEmpty ? 'Operative' : nickname,
              hexesAsync: hexesAsync,
              armyOverviewAsync: armyOverviewAsync,
            ),
          ),
          if (_isZoomedOut)
            Positioned(
              bottom: 120,
              left: 0,
              right: 0,
              child: Center(
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  decoration: BoxDecoration(
                    color: Colors.black.withOpacity(0.7),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: const Text(
                    'Zoom in to see the battlefield',
                    style: TextStyle(color: Colors.white),
                  ),
                ),
              ),
            ),
        ],
      ),
      bottomNavigationBar: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                    child: _QuickActionButton(
                      label: 'RECRUITMENT',
                      onPressed: () => context.push(AppRoute.recruitment),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _QuickActionButton(
                      label: 'BARRACKS',
                      onPressed: () => context.push(AppRoute.barracks),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _QuickActionButton(
                      label: 'BASES',
                      onPressed: () => context.push(AppRoute.bases),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              if (_bannerLoaded && _bannerAd != null)
                SizedBox(
                  width: _bannerAd!.size.width.toDouble(),
                  height: _bannerAd!.size.height.toDouble(),
                  child: AdWidget(ad: _bannerAd!),
                )
              else
                Container(
                  width: double.infinity,
                  height: 50,
                  decoration: BoxDecoration(
                    color: const Color(0x221D2633),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: const Color(0x332196F3)),
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    'Advertisement',
                    style: Theme.of(context).textTheme.labelLarge,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _applyRuntimePreferences({
    required bool wakeLockEnabled,
    required bool backgroundTrackingEnabled,
  }) async {
    if (_appliedWakeLockEnabled != wakeLockEnabled) {
      _appliedWakeLockEnabled = wakeLockEnabled;
      try {
        await WakelockPlus.toggle(enable: wakeLockEnabled);
      } catch (_) {
        // Ignore unsupported-platform/plugin errors outside mobile runtimes.
      }
    }

    if (_appliedBackgroundTrackingEnabled != backgroundTrackingEnabled) {
      _appliedBackgroundTrackingEnabled = backgroundTrackingEnabled;
      try {
        await ref.read(backgroundTrackingServiceProvider).setEnabled(
          backgroundTrackingEnabled,
        );
      } catch (_) {
        // Ignore runtime service issues here; the dedicated settings screen surfaces them.
      }
    }
  }

  HexTile? _findHexByH3Index(List<HexTile> hexes, String h3Index) {
    for (final hex in hexes) {
      if (hex.h3Index == h3Index) {
        return hex;
      }
    }
    return null;
  }

  Future<void> _ensureGameLayers() async {
    final map = _mapboxMap;
    if (map == null || !_styleReady) {
      return;
    }

    try {
      await map.style.removeStyleLayer(_hexLineLayerId);
    } catch (_) {}
    try {
      await map.style.removeStyleLayer(_hexFillLayerId);
    } catch (_) {}
    try {
      await map.style.removeStyleSource(_hexSourceId);
    } catch (_) {}

    await map.style.addSource(
      GeoJsonSource(
        id: _hexSourceId,
        data: jsonEncode(_buildHexFeatureCollection(ref.read(visibleHexesProvider).value ?? const [])),
      ),
    );

    await map.style.addLayer(
      FillLayer(
        id: _hexFillLayerId,
        sourceId: _hexSourceId,
        fillOpacity: HexTheme.fillOpacity,
        fillColorExpression: [
          'match',
          ['get', 'state'],
          'owned',
          HexTheme.fillOwned,
          'enemy',
          HexTheme.fillEnemy,
          HexTheme.fillFree,
        ],
      ),
    );

    await map.style.addLayer(
      LineLayer(
        id: _hexLineLayerId,
        sourceId: _hexSourceId,
        lineOpacity: HexTheme.lineOpacity,
        lineColorExpression: [
          'case',
          ['==', ['get', 'isCurrent'], true],
          HexTheme.strokeCurrentLocation,
          ['==', ['get', 'state'], 'owned'],
          HexTheme.strokeOwned,
          ['==', ['get', 'state'], 'enemy'],
          HexTheme.strokeEnemy,
          HexTheme.strokeFree,
        ],
        lineWidthExpression: [
          'case',
          ['==', ['get', 'isCurrent'], true],
          HexTheme.strokeWidthCurrentLocation,
          HexTheme.strokeWidthDefault,
        ],
      ),
    );
  }

  void _queueHexSourceRefresh([List<HexTile>? hexes]) {
    _pendingHexSourceHexes = hexes ?? ref.read(visibleHexesProvider).value;
    if (_pendingHexSourceHexes == null) {
      return;
    }

    _hexSourceRefreshDebounceTimer?.cancel();
    _hexSourceRefreshDebounceTimer = Timer(MapDisplayConfig.hexSourceRefreshDebounce, () {
      if (!mounted || _hexSourceRefreshInProgress) {
        return;
      }
      _hexSourceRefreshInProgress = true;
      unawaited(_flushHexSourceRefreshes());
    });
  }

  Future<void> _flushHexSourceRefreshes() async {
    while (mounted) {
      final hexes = _pendingHexSourceHexes;
      _pendingHexSourceHexes = null;
      if (hexes == null) {
        break;
      }

      try {
        await _refreshHexSource(hexes);
      } catch (_) {
        // A style reload can briefly remove the source; the next update retries.
      }
    }
    _hexSourceRefreshInProgress = false;
  }

  Future<void> _refreshHexSource(List<HexTile> hexes) async {
    final map = _mapboxMap;
    if (map == null || !_styleReady) {
      return;
    }

    final source = await map.style.getSource(_hexSourceId);
    if (source is GeoJsonSource) {
      await source.updateGeoJSON(jsonEncode(_buildHexFeatureCollection(hexes)));
    }
  }

  Map<String, dynamic> _buildHexFeatureCollection(List<HexTile> hexes) {
    final features = <Map<String, dynamic>>[];

    for (final hex in hexes) {
      final h3Index = _parseH3(hex.h3Index);
      final boundary = _h3.h3ToGeoBoundary(h3Index);
      if (boundary.isEmpty) {
        continue;
      }

      final ring = boundary
          .map((coord) => [coord.lon, coord.lat])
          .toList(growable: true);
      ring.add([boundary.first.lon, boundary.first.lat]);

      features.add({
        'type': 'Feature',
        'properties': {
          'h3Index': hex.h3Index,
          'state': switch (hex.state) {
            HexState.free => 'free',
            HexState.owned => 'owned',
            HexState.enemy => 'enemy',
          },
          'ownerName': hex.ownerName,
          'hasGarrison': hex.hasGarrison,
          'isCenter': hex.isCenter,
          'isCurrent': hex.h3Index == _currentH3Index,
        },
        'geometry': {
          'type': 'Polygon',
          'coordinates': [ring],
        },
      });
    }

    return {
      'type': 'FeatureCollection',
      'features': features,
    };
  }

  Future<void> _updateGpsPuck() async {
    final map = _mapboxMap;
    if (map == null || !_styleReady) {
      return;
    }

    await map.location.updateSettings(
      LocationComponentSettings(
        enabled: true,
        showAccuracyRing: true,
        puckBearingEnabled: true,
      ),
    );
  }

  Future<void> _setInitialCameraIfPossible() async {
    if (_cameraInitialized) {
      return;
    }

    final map = _mapboxMap;
    if (map == null || !_styleReady) {
      return;
    }

    final focusedH3Index = widget.focusH3Index?.trim();
    if (focusedH3Index != null && focusedH3Index.isNotEmpty) {
      final center = _h3.h3ToGeo(_parseH3(focusedH3Index));
      _cameraInitialized = true;
      await map.setCamera(
        CameraOptions(
          center: Point(coordinates: Position(center.lon, center.lat)),
          zoom: ref.read(appConfigProvider).mapDefaultZoom,
        ),
      );
      _scheduleViewportSync();
      return;
    }

    final position = _currentPosition;
    if (position == null) {
      return;
    }

    _cameraInitialized = true;
    await map.setCamera(
      CameraOptions(
        center: Point(
          coordinates: Position(position.longitude, position.latitude),
        ),
        zoom: ref.read(appConfigProvider).mapDefaultZoom,
      ),
    );
    _scheduleViewportSync();
  }

  CameraOptions _initialCameraOptions() {
    final focusedH3Index = widget.focusH3Index?.trim();
    if (focusedH3Index != null && focusedH3Index.isNotEmpty) {
      final center = _h3.h3ToGeo(_parseH3(focusedH3Index));
      return CameraOptions(
        center: Point(coordinates: Position(center.lon, center.lat)),
        zoom: ref.read(appConfigProvider).mapDefaultZoom,
      );
    }

    final position = _currentPosition;
    if (position == null) {
      return CameraOptions(
        center: Point(
          coordinates: Position(
            MapDisplayConfig.defaultCenterLng,
            MapDisplayConfig.defaultCenterLat,
          ),
        ),
        zoom: ref.read(appConfigProvider).mapDefaultZoom,
      );
    }
    return CameraOptions(
      center: Point(
        coordinates: Position(position.longitude, position.latitude),
      ),
      zoom: ref.read(appConfigProvider).mapDefaultZoom,
    );
  }

  void _scheduleViewportSync({Duration delay = MapDisplayConfig.viewportSyncDebounce}) {
    _viewportSyncDebounce?.cancel();
    _viewportSyncDebounce = Timer(delay, () {
      unawaited(_syncVisibleHexesFromViewport());
    });
  }

  void _retryViewportSync() {
    if (mounted && _styleReady) {
      _scheduleViewportSync(delay: MapDisplayConfig.viewportSyncRetryDelay);
    }
  }

  void _markHexesLoaded(Iterable<HexTile> hexes) {
    _loadedH3Indexes.addAll(
      hexes.map((hex) => hex.h3Index).where((index) => index.isNotEmpty),
    );
    _pendingH3Indexes.removeWhere((index, _) => _loadedH3Indexes.contains(index));
    _schedulePendingHexRetry();
  }

  void _schedulePendingHexRetry() {
    _pendingHexRetryTimer?.cancel();
    if (_pendingH3Indexes.isEmpty || !mounted) {
      return;
    }

    final oldestRequest = _pendingH3Indexes.values.reduce(
      (oldest, requestedAt) => requestedAt.isBefore(oldest) ? requestedAt : oldest,
    );
    final remaining = MapDisplayConfig.pendingHexRetryTimeout - DateTime.now().difference(oldestRequest);
    _pendingHexRetryTimer = Timer(
      remaining.isNegative ? Duration.zero : remaining,
      () => _scheduleViewportSync(delay: Duration.zero),
    );
  }

  Future<void> _syncVisibleHexesFromViewport() async {
    final map = _mapboxMap;
    final mapRenderBox =
        _mapWidgetKey.currentContext?.findRenderObject() as RenderBox?;
    if (map == null || mapRenderBox == null || !mapRenderBox.hasSize) {
      _retryViewportSync();
      return;
    }

    if (_viewportSyncInProgress) {
      _viewportSyncPending = true;
      return;
    }
    _viewportSyncInProgress = true;

    try {
      final zoom = await map.getCameraState().then((s) => s.zoom);
      if (zoom <= MapDisplayConfig.zoomedOutThreshold) {
        if (!_isZoomedOut && mounted) {
          setState(() {
            _isZoomedOut = true;
          });
          await _setHexGridVisibility(false);
        }
        return;
      } else {
        if (_isZoomedOut && mounted) {
          setState(() {
            _isZoomedOut = false;
          });
          await _setHexGridVisibility(true);
        }
      }

      final size = mapRenderBox.size;
      if (size.isEmpty) {
        _retryViewportSync();
        return;
      }

      final corners = await Future.wait([
        ScreenCoordinate(x: 0, y: 0),
        ScreenCoordinate(x: size.width, y: 0),
        ScreenCoordinate(x: size.width, y: size.height),
        ScreenCoordinate(x: 0, y: size.height),
      ].map(map.coordinateForPixel));

      final viewportPolygon = corners
          .map(
            (corner) => GeoCoord(
              lon: corner.coordinates.lng.toDouble(),
              lat: corner.coordinates.lat.toDouble(),
            ),
          )
          .toList(growable: false);
      final polygonIndexes = _h3.polyfill(
        coordinates: viewportPolygon,
        resolution: MapDisplayConfig.h3Resolution,
      );
      final viewportIndexes = <BigInt>{
        ...polygonIndexes,
        ...viewportPolygon.map((point) => _h3.geoToH3(point, MapDisplayConfig.h3Resolution)),
      };
      final visibleIndexes = viewportIndexes
          .expand((index) => _h3.kRing(index, MapDisplayConfig.viewportExpandKRing))
          .map((index) => index.toRadixString(16))
          .toSet();

      final controller = ref.read(gameSocketEventControllerProvider);
      _markHexesLoaded(ref.read(visibleHexesProvider).value ?? const <HexTile>[]);
      final now = DateTime.now();
      if (!_socketInitialized) {
        _socketInitialized = true;
        for (final index in visibleIndexes) {
          _pendingH3Indexes[index] = now;
        }
        controller.connect();
        controller.subscribeToVisibleHexes(visibleIndexes);
        _schedulePendingHexRetry();
        return;
      }

      final newIndexes = visibleIndexes.where(
        (index) => !_loadedH3Indexes.contains(index) && !_pendingH3Indexes.containsKey(index),
      ).toSet();

      if (newIndexes.isNotEmpty) {
        for (final index in newIndexes) {
          _pendingH3Indexes[index] = now;
        }
        controller.subscribeToVisibleHexes(newIndexes);
      }
      _schedulePendingHexRetry();
    } catch (_) {
      _retryViewportSync();
    } finally {
      _viewportSyncInProgress = false;
      if (_viewportSyncPending) {
        _viewportSyncPending = false;
        _scheduleViewportSync();
      }
    }
  }

  Future<void> _setHexGridVisibility(bool visible) async {
    final map = _mapboxMap;
    if (map == null || !_styleReady) {
      return;
    }
    final visibility = visible ? 'visible' : 'none';
    try {
      await map.style
          .setStyleLayerProperty(_hexFillLayerId, 'visibility', visibility);
    } catch (_) {
      // Layer might not exist yet.
    }
    try {
      await map.style
          .setStyleLayerProperty(_hexLineLayerId, 'visibility', visibility);
    } catch (_) {
      // Layer might not exist yet.
    }
  }

  void _openHexContextSheet(
    BuildContext context,
    HexTile hex,
    List<HexTile> allHexes,
  ) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF131A24),
      builder: (context) {
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
          child: _HexContextSheet(
            hex: hex,
            currentH3Index: _currentH3Index,
            onEstablishPressed: (territoryName) => _establishTerritory(
              hex,
              territoryName,
            ),
            onOccupyPressed: (composition, territoryName) => _occupyHex(
              hex,
              composition,
              territoryName,
            ),
            onSetCenterChanged: (value) => _setCenter(hex, value),
            onDeployPressed: (composition) => _sendGarrisonModify(
              hex: hex,
              action: 'DEPLOY',
              composition: composition,
            ),
            onWithdrawPressed: (composition) => _sendGarrisonModify(
              hex: hex,
              action: 'WITHDRAW',
              composition: composition,
            ),
            onSendReinforcementPressed: (composition) => _sendReinforcements(
              hex: hex,
              composition: composition,
              burnSupportCount: null,
            ),
            onSendReinforcementBurnPressed: (composition) => _sendReinforcements(
              hex: hex,
              composition: composition,
              burnSupportCount: 1,
            ),
            onSendReinforcementLossyPressed: (composition) => _sendReinforcements(
              hex: hex,
              composition: composition,
              burnSupportCount: null,
            ),
            onScoutPressed: () => _scoutHex(hex),
            onAttackPressed: (composition) => _attackHex(hex, composition),
          ),
        );
      },
    );
  }

  Future<void> _establishTerritory(HexTile hex, String territoryName) async {
    try {
      await ref.read(gameApiDataSourceProvider).establishTerritory(
            h3Index: hex.h3Index,
            name: territoryName,
          );
      final nickname = ref.read(nicknameProvider);
      ref.read(mapRepositoryProvider).markHexOccupied(
            h3Index: hex.h3Index,
            ownerName: nickname.isNotEmpty ? nickname : 'You',
            territoryName: territoryName,
            isCenter: true,
            hasGarrison: true,
          );
      _showInfo('Home territory established.');
      if (!mounted) {
        return;
      }
      Navigator.of(context).pop();
      unawaited(ref.read(territoryListProvider.notifier).refresh());
      unawaited(ref.read(armyOverviewProvider.notifier).refreshFromBarracks());
    } catch (error) {
      _showInfo('Failed to establish home territory: $error');
    }
  }

  Future<void> _occupyHex(
    HexTile hex,
    List<Map<String, dynamic>> composition,
    String? territoryName,
  ) async {
    if (_currentPosition == null) {
      _showInfo('Please wait for GPS location first.');
      return;
    }

    if (composition.isEmpty) {
      _showInfo('Select at least one reserve bucket to occupy this hex.');
      return;
    }

    try {
      await ref.read(gameApiDataSourceProvider).occupyHex(
            h3Index: hex.h3Index,
            latitude: _currentPosition!.latitude,
            longitude: _currentPosition!.longitude,
            garrisonComposition: composition,
            territoryName: territoryName,
          );
      final nickname = ref.read(nicknameProvider);
      ref.read(mapRepositoryProvider).markHexOccupied(
            h3Index: hex.h3Index,
            ownerName: nickname.isNotEmpty ? nickname : 'You',
            territoryName: territoryName,
            isCenter: false,
            hasGarrison: composition.isNotEmpty,
          );
      _showInfo('Territory occupation request was sent.');
      if (!mounted) {
        return;
      }
      Navigator.of(context).pop();
      unawaited(ref.read(territoryListProvider.notifier).refresh());
      unawaited(ref.read(armyOverviewProvider.notifier).refreshFromBarracks());
    } catch (error) {
      _showInfo('Occupation failed: $error');
    }
  }

  Future<void> _setCenter(HexTile hex, bool value) async {
    if (!value) {
      return;
    }

    try {
      final detail = await ref.read(gameApiDataSourceProvider).getHexDetail(hex.h3Index);
      final territory = detail['territory'];
      final territoryId = territory is Map<String, dynamic>
          ? territory['id'] as String?
          : null;

      if (territoryId == null || territoryId.isEmpty) {
        _showInfo('Cannot determine territoryId for center change.');
        return;
      }

      await ref
          .read(gameApiDataSourceProvider)
          .setTerritoryCenter(territoryId: territoryId, h3Index: hex.h3Index);
      _showInfo('Center has been changed.');
      ref.invalidate(visibleHexesProvider);
    } catch (error) {
      _showInfo('Center change failed: $error');
    }
  }

  Future<void> _sendGarrisonModify(
    {
    required HexTile hex,
    required String action,
    required List<Map<String, dynamic>> composition,
  }) async {
    final controller = ref.read(gameSocketEventControllerProvider);
    controller.sendGarrisonModify(
      h3Index: hex.h3Index,
      action: action,
      composition: composition,
    );
    _showInfo('Action $action was sent. Waiting for server confirmation...');
  }

  Future<void> _sendReinforcements(
    {
    required HexTile hex,
    required List<Map<String, dynamic>> composition,
    required int? burnSupportCount,
  }) async {
    if (!_canSendReinforcements(hex)) {
      _showInfo('Reinforcements are available only while this hex is under attack.');
      return;
    }

    final controller = ref.read(gameSocketEventControllerProvider);
    controller.sendReinforcements(
      targetH3Index: hex.h3Index,
      composition: composition,
      burnSupportCount: burnSupportCount,
    );

    _showInfo(
      burnSupportCount == null
          ? 'Reinforcement request sent with transit losses (20%).'
          : 'Reinforcement request sent by burning 1 SUPPORT (0% losses).',
    );
  }

  Future<void> _scoutHex(HexTile hex) async {
    final controller = ref.read(gameSocketEventControllerProvider);
    controller.sendScoutHex(hex.h3Index);
    _showInfo('Scout action was sent (cost: 1 Support).');
  }

  Future<void> _attackHex(HexTile hex, List<Map<String, dynamic>> composition) async {
    if (_currentH3Index != hex.h3Index) {
      _showInfo('You can attack only while physically standing in this hex.');
      return;
    }

    final controller = ref.read(gameSocketEventControllerProvider);
    controller.sendAttackHex(
      targetH3Index: hex.h3Index,
      attackerComposition: composition,
    );
    _showInfo('Attack request was sent.');
  }

  void _showInfo(String message) {
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  BigInt _parseH3(String h3Index) => BigInt.parse(h3Index, radix: 16);

  String _toH3IndexString(double lat, double lon) {
    final h3Index = _h3.geoToH3(GeoCoord(lat: lat, lon: lon), MapDisplayConfig.h3Resolution);
    return h3Index.toRadixString(16);
  }

  bool _canSendReinforcements(HexTile hex) {
    if (hex.state != HexState.owned) {
      return false;
    }

    final sync = ref.read(sessionSyncProvider);
    final hexDetail = sync.hexDetailUpdate;
    if (hexDetail is Map<String, dynamic>) {
      final sameHex = hexDetail['h3Index'] == hex.h3Index;
      final attackFlags = [
        hexDetail['isUnderAttack'],
        hexDetail['underAttack'],
        hexDetail['battleActive'],
        hexDetail['pendingBattle'],
      ];
      if (sameHex && attackFlags.any((flag) => flag == true)) {
        return true;
      }
    }

    final battleResult = sync.battleResult;
    if (battleResult != null && battleResult['h3Index'] == hex.h3Index) {
      return battleResult['result'] == 'VICTORY' || battleResult['result'] == 'DEFEAT';
    }

    return false;
  }

  String _describeScoutResult(Map<String, dynamic>? payload) {
    if (payload == null) {
      return 'Scout result received.';
    }

    final status = (payload['status'] as String?)?.toUpperCase();
    final targetH3Index = payload['targetH3Index'] as String?;
    if (status == 'JAMMED') {
      return 'Scout was jammed${targetH3Index != null ? ' for $targetH3Index' : ''} (Enemy Support garrison blocked radar).';
    }
    if (status == 'SUCCESS') {
      final revealedCount = (payload['revealedCount'] as num?)?.toInt() ??
          (payload['revealedBs'] as num?)?.toInt() ??
          0;
      return 'Scout succeeded${targetH3Index != null ? ' on $targetH3Index' : ''}: $revealedCount soldiers garrisoned.';
    }
    return 'Scout result received.';
  }

  String _describeBattleResult(Map<String, dynamic>? payload) {
    if (payload == null) {
      return 'Battle result received.';
    }

    final result = (payload['result'] as String?)?.toUpperCase() ?? 'UNKNOWN';
    final targetH3Index = payload['h3Index'] as String?;
    final dead = (payload['myDeadCount'] as num?)?.toInt() ?? 0;
    final survivors = payload['mySurvivors'];
    var survivorCount = 0;
    if (survivors is List) {
      for (final s in survivors) {
        if (s is Map && s['count'] is num) {
          survivorCount += (s['count'] as num).toInt();
        } else {
          survivorCount += 1;
        }
      }
    }
    return 'Battle $result${targetH3Index != null ? ' on $targetH3Index' : ''}: $dead dead, $survivorCount survivors.';
  }
}

class _InitialLocationLoading extends StatelessWidget {
  const _InitialLocationLoading();

  @override
  Widget build(BuildContext context) {
    return const Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          CircularProgressIndicator(),
          SizedBox(height: 16),
          Text('Getting your current location...'),
        ],
      ),
    );
  }
}

class _InitialLocationError extends StatelessWidget {
  const _InitialLocationError({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.location_off_outlined, size: 48),
            const SizedBox(height: 16),
            Text(message, textAlign: TextAlign.center),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: onRetry,
              icon: const Icon(Icons.refresh),
              label: const Text('Retry'),
            ),
          ],
        ),
      ),
    );
  }
}

class _StatusBar extends StatelessWidget {
  const _StatusBar({
    required this.nickname,
    required this.hexesAsync,
    required this.armyOverviewAsync,
  });

  final String nickname;
  final AsyncValue<List<HexTile>> hexesAsync;
  final AsyncValue<ArmyOverview> armyOverviewAsync;

  @override
  Widget build(BuildContext context) {
    final hexes = hexesAsync.value ?? const <HexTile>[];
    final occupied = hexes.where((h) => h.state == HexState.owned).length;
    final army = armyOverviewAsync.valueOrNull;
    final warriorCount = army?.warriorCount ?? 0;
    final supportCount = army?.supportCount ?? 0;

    return SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: const Color(0xAA0B0F16),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    nickname,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
                Text('HEX $occupied'),
                const SizedBox(width: 12),
                Text('⚔ $warriorCount / 📡 $supportCount'),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _QuickActionButton extends StatelessWidget {
  const _QuickActionButton({required this.label, this.onPressed});

  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return OutlinedButton(onPressed: onPressed, child: Text(label));
  }
}

typedef _EstablishTerritoryCallback = Future<void> Function(String territoryName);
typedef _OccupyHexCallback = Future<void> Function(
  List<Map<String, dynamic>> composition,
  String? territoryName,
);

class _HexContextSheet extends ConsumerStatefulWidget {
  const _HexContextSheet({
    required this.hex,
    required this.currentH3Index,
    required this.onEstablishPressed,
    required this.onOccupyPressed,
    required this.onSetCenterChanged,
    required this.onDeployPressed,
    required this.onWithdrawPressed,
    required this.onSendReinforcementPressed,
    required this.onSendReinforcementBurnPressed,
    required this.onSendReinforcementLossyPressed,
    required this.onScoutPressed,
    required this.onAttackPressed,
  });

  final HexTile hex;
  final String? currentH3Index;
  final _EstablishTerritoryCallback onEstablishPressed;
  final _OccupyHexCallback onOccupyPressed;
  final ValueChanged<bool> onSetCenterChanged;
  final void Function(List<Map<String, dynamic>> composition) onDeployPressed;
  final void Function(List<Map<String, dynamic>> composition) onWithdrawPressed;
  final void Function(List<Map<String, dynamic>> composition)
  onSendReinforcementPressed;
  final void Function(List<Map<String, dynamic>> composition)
  onSendReinforcementBurnPressed;
  final void Function(List<Map<String, dynamic>> composition)
  onSendReinforcementLossyPressed;
  final VoidCallback onScoutPressed;
  final void Function(List<Map<String, dynamic>> composition) onAttackPressed;

  @override
  ConsumerState<_HexContextSheet> createState() => _HexContextSheetState();
}

class _HexContextSheetState extends ConsumerState<_HexContextSheet> {
  final TextEditingController _territoryNameController = TextEditingController();
  AsyncValue<Map<String, dynamic>> _detail = const AsyncValue.loading();
  StreamSubscription<Map<String, dynamic>>? _eventSubscription;

  @override
  void initState() {
    super.initState();
    _territoryNameController.text = widget.hex.state == HexState.free
        ? 'New Outpost'
        : widget.hex.territoryName ?? '';
    unawaited(_refreshDetail());
    _eventSubscription = ref
        .read(gameSocketEventControllerProvider)
        .events
        .listen(_handleSocketEvent);
  }

  @override
  void dispose() {
    _eventSubscription?.cancel();
    _territoryNameController.dispose();
    super.dispose();
  }

  bool get _isStandingInHex => widget.currentH3Index == widget.hex.h3Index;

  Future<void> _refreshDetail() async {
    try {
      final detail = await ref
          .read(gameApiDataSourceProvider)
          .getHexDetail(widget.hex.h3Index);
      if (!mounted) {
        return;
      }
      setState(() {
        _detail = AsyncValue.data(detail);
      });
    } catch (error, stackTrace) {
      if (!mounted) {
        return;
      }
      setState(() {
        _detail = AsyncValue.error(error, stackTrace);
      });
    }
  }

  void _handleSocketEvent(Map<String, dynamic> eventEnvelope) {
    final eventName = eventEnvelope['event'] as String?;
    final payload = eventEnvelope['data'];

    if (eventName == 'hex_detail_update' && payload is Map<String, dynamic>) {
      if (payload['h3Index'] == widget.hex.h3Index && mounted) {
        setState(() {
          _detail = AsyncValue.data(payload);
        });
      }
      return;
    }

    if (eventName == 'army_update' || eventName == 'territory_update') {
      unawaited(_refreshDetail());
    }
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: _detail.when(
        data: _buildDetailContent,
        loading: () => const Padding(
          padding: EdgeInsets.symmetric(vertical: 48),
          child: Center(child: CircularProgressIndicator()),
        ),
        error: (error, _) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Failed to load hex details: $error'),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: _refreshDetail,
                icon: const Icon(Icons.refresh),
                label: const Text('Retry'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDetailContent(Map<String, dynamic> detail) {
    final state = (detail['state'] as String? ?? '').toUpperCase();
    final army = ref.watch(armyOverviewProvider).valueOrNull;
    final reserveBuckets = army?.reserves ?? const <SoldierBucketSummary>[];
    final territoryData = ref.watch(territoryListProvider).valueOrNull;
    final hasHomeTerritory = territoryData != null && territoryData['home'] != null;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(_sheetTitle(state), style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 6),
        Text(widget.hex.h3Index, style: Theme.of(context).textTheme.bodySmall),
        const SizedBox(height: 16),
        if (state == 'FREE') _buildFreeContent(detail, reserveBuckets, hasHomeTerritory),
        if (state == 'OWNED') _buildOwnedContent(detail, reserveBuckets),
        if (state == 'ENEMY') _buildEnemyContent(detail, reserveBuckets),
      ],
    );
  }

  Widget _buildFreeContent(
    Map<String, dynamic> detail,
    List<SoldierBucketSummary> reserveBuckets,
    bool hasHomeTerritory,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          hasHomeTerritory
              ? 'This hex is free and can be occupied from your reserves.'
              : 'This is your first claimed hex. Establish your Home Territory here.',
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _territoryNameController,
          decoration: InputDecoration(
            labelText: hasHomeTerritory ? 'New territory name (optional)' : 'Home territory name',
          ),
        ),
        const SizedBox(height: 12),
        if (!hasHomeTerritory)
          FilledButton.icon(
            onPressed: () => widget.onEstablishPressed(
              _territoryNameController.text.trim().isEmpty
                  ? 'Home Territory'
                  : _territoryNameController.text.trim(),
            ),
            icon: const Icon(Icons.home_filled),
            label: const Text('Establish Home Territory'),
          )
        else
          _BucketActionList(
            title: 'Reserve composition',
            emptyMessage: 'No reserve units available. Open Recruitment first.',
            buckets: reserveBuckets,
            actions: [
              _BucketAction(
                label: 'Occupy territory',
                onPressed: (bucket) async {
                  final count = await _promptCount(bucket, 'Occupy territory');
                  if (count == null) {
                    return;
                  }
                  await widget.onOccupyPressed(
                    [_payloadFromBucket(bucket, count)],
                    _territoryNameController.text.trim().isEmpty
                        ? null
                        : _territoryNameController.text.trim(),
                  );
                },
              ),
            ],
          ),
      ],
    );
  }

  Widget _buildOwnedContent(
    Map<String, dynamic> detail,
    List<SoldierBucketSummary> reserveBuckets,
  ) {
    final territory = detail['territory'] as Map<String, dynamic>? ?? const <String, dynamic>{};
    final territoryType = (territory['type'] as String? ?? '').toUpperCase();
    final garrison = detail['garrison'] as Map<String, dynamic>? ?? const <String, dynamic>{};
    final garrisonBuckets = _bucketsFromDynamicList(garrison['composition']);
    final defenseActive = _isDefenseActive(ref.watch(sessionSyncProvider));
    final canChangeCenter = territoryType == 'HOME' || detail['isCenter'] == true;
    final bonus = (detail['backgroundBonusPercent'] as num?)?.toInt() ?? 0;
    final garrisonSoldiers = (garrison['soldierCount'] as num?)?.toInt() ?? 0;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Territory name: ${(territory['name'] as String?) ?? 'Unknown territory'}'),
        const SizedBox(height: 8),
        Row(
          children: [
            const Icon(Icons.workspace_premium_outlined, size: 18),
            const SizedBox(width: 8),
            const Expanded(child: Text('Set as Center 👑')),
            Switch(
              value: detail['isCenter'] == true,
              onChanged: canChangeCenter ? widget.onSetCenterChanged : null,
            ),
          ],
        ),
        if (!canChangeCenter)
          const Padding(
            padding: EdgeInsets.only(bottom: 8),
            child: Text('Only hexes inside the Home Territory can be assigned as the center.'),
          ),
        Text('Garrison: $garrisonSoldiers soldiers'),
        const SizedBox(height: 4),
        Text('Background Bonus: +$bonus% defense bonus (from neighboring owned hexes)'),
        const SizedBox(height: 12),
        _BucketActionList(
          title: 'Current garrison',
          emptyMessage: 'No soldiers are currently deployed on this hex.',
          buckets: garrisonBuckets,
          actions: [
            _BucketAction(
              label: 'Withdraw to reserves',
              onPressed: (bucket) async {
                final count = await _promptCount(bucket, 'Withdraw to reserves');
                if (count == null) {
                  return;
                }
                widget.onWithdrawPressed([_payloadFromBucket(bucket, count)]);
              },
            ),
          ],
        ),
        const SizedBox(height: 12),
        _BucketActionList(
          title: 'Reserve composition',
          emptyMessage: 'No reserve units available.',
          buckets: reserveBuckets,
          actions: [
            _BucketAction(
              label: 'Reinforce garrison',
              onPressed: (bucket) async {
                final count = await _promptCount(bucket, 'Reinforce garrison');
                if (count == null) {
                  return;
                }
                widget.onDeployPressed([_payloadFromBucket(bucket, count)]);
              },
            ),
            if (territoryType == 'HOME')
              _BucketAction(
                label: 'Send instantly',
                enabled: defenseActive,
                onPressed: (bucket) async {
                  final count = await _promptCount(bucket, 'Send instant reinforcements');
                  if (count == null) {
                    return;
                  }
                  widget.onSendReinforcementPressed([_payloadFromBucket(bucket, count)]);
                },
              )
            else ...[
              _BucketAction(
                label: 'Burn 1 Support (0% loss)',
                enabled: defenseActive,
                onPressed: (bucket) async {
                  final count = await _promptCount(bucket, 'Send reinforced outpost support');
                  if (count == null) {
                    return;
                  }
                  widget.onSendReinforcementBurnPressed([_payloadFromBucket(bucket, count)]);
                },
              ),
              _BucketAction(
                label: 'Send with 20% tax',
                enabled: defenseActive,
                onPressed: (bucket) async {
                  final count = await _promptCount(bucket, 'Send reinforcements (20% loss)');
                  if (count == null) {
                    return;
                  }
                  widget.onSendReinforcementLossyPressed([_payloadFromBucket(bucket, count)]);
                },
              ),
            ],
          ],
        ),
        if (!defenseActive)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text(
              'Remote reinforcements become available only while this hex is under active attack.',
            ),
          ),
      ],
    );
  }

  Widget _buildEnemyContent(
    Map<String, dynamic> detail,
    List<SoldierBucketSummary> reserveBuckets,
  ) {
    final canScout = detail['canScout'] == true;
    final canAttack = detail['canAttack'] == true;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Owner: ${(detail['ownerName'] as String?) ?? 'Unknown'}'),
        const SizedBox(height: 8),
        Text('Fog of war: ${(detail['fogOfWar'] as String?) ?? '??? soldiers'}'),
        const SizedBox(height: 12),
        Row(
          children: [
            FilledButton.tonal(
              onPressed: canScout ? widget.onScoutPressed : null,
              child: const Text('Scout (costs 1 Support)'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (!canScout)
          const Text('Scouting costs 1 Support unit in reserves and requires you to stand in this hex.'),
        if (!_isStandingInHex)
          const Padding(
            padding: EdgeInsets.only(top: 4),
            child: Text('To attack, you must physically stand in this hex.'),
          ),
        const SizedBox(height: 12),
        _BucketActionList(
          title: 'Reserve composition',
          emptyMessage: 'No reserve units available for an attack.',
          buckets: reserveBuckets,
          actions: [
            _BucketAction(
              label: 'ATTACK!',
              enabled: canAttack,
              onPressed: (bucket) async {
                final count = await _promptCount(bucket, 'Launch attack');
                if (count == null) {
                  return;
                }
                widget.onAttackPressed([_payloadFromBucket(bucket, count)]);
              },
            ),
          ],
        ),
      ],
    );
  }

  String _sheetTitle(String state) {
    return switch (state) {
      'FREE' => 'Free hex',
      'OWNED' => 'Your hex',
      'ENEMY' => 'Enemy hex',
      _ => 'Hex details',
    };
  }

  List<SoldierBucketSummary> _bucketsFromDynamicList(dynamic raw) {
    return (raw as List<dynamic>? ?? const <dynamic>[])
        .whereType<Map<String, dynamic>>()
        .map(SoldierBucketSummary.fromServer)
        .where((bucket) => bucket.count > 0)
        .toList(growable: false);
  }

  Map<String, dynamic> _payloadFromBucket(SoldierBucketSummary bucket, int count) {
    final safeCount = count.clamp(1, bucket.count);
    return {
      'type': bucket.type,
      'count': safeCount,
    };
  }

  Future<int?> _promptCount(SoldierBucketSummary bucket, String title) async {
    final controller = TextEditingController(text: '1');
    final result = await showDialog<int>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: Text(title),
          content: TextField(
            controller: controller,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(
              labelText: 'Count (max ${bucket.count})',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                final parsed = int.tryParse(controller.text.trim());
                if (parsed == null || parsed <= 0) {
                  Navigator.of(dialogContext).pop();
                  return;
                }
                Navigator.of(dialogContext).pop(parsed.clamp(1, bucket.count));
              },
              child: const Text('Confirm'),
            ),
          ],
        );
      },
    );
    controller.dispose();
    return result;
  }

  bool _isDefenseActive(SessionSyncState sync) {
    final hexDetail = sync.hexDetailUpdate;
    if (hexDetail != null) {
      final sameHex = hexDetail['h3Index'] == widget.hex.h3Index;
      final attackFlags = [
        hexDetail['isUnderAttack'],
        hexDetail['underAttack'],
        hexDetail['battleActive'],
        hexDetail['pendingBattle'],
      ];
      if (sameHex && attackFlags.any((flag) => flag == true)) {
        return true;
      }
    }

    final battleResult = sync.battleResult;
    if (battleResult != null && battleResult['h3Index'] == widget.hex.h3Index) {
      return battleResult['result'] == 'VICTORY' || battleResult['result'] == 'DEFEAT';
    }

    return false;
  }
}

class _BucketActionList extends StatelessWidget {
  const _BucketActionList({
    required this.title,
    required this.emptyMessage,
    required this.buckets,
    required this.actions,
  });

  final String title;
  final String emptyMessage;
  final List<SoldierBucketSummary> buckets;
  final List<_BucketAction> actions;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        if (buckets.isEmpty)
          Text(emptyMessage)
        else
          ...buckets.map(
            (bucket) => Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(_bucketLabel(bucket), style: Theme.of(context).textTheme.titleSmall),
                      const SizedBox(height: 4),
                      Text('${bucket.count} soldiers available'),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final action in actions)
                            FilledButton.tonal(
                              onPressed: action.enabled
                                  ? () => action.onPressed(bucket)
                                  : null,
                              child: Text(action.label),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  static String _bucketLabel(SoldierBucketSummary bucket) {
    return bucket.type == 'WARRIOR' ? 'Warrior' : 'Support';
  }
}

class _BucketAction {
  const _BucketAction({
    required this.label,
    required this.onPressed,
    this.enabled = true,
  });

  final String label;
  final bool enabled;
  final Future<void> Function(SoldierBucketSummary bucket) onPressed;
}