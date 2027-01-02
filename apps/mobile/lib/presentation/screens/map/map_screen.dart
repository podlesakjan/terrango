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
      if (previous?.battleResult != next.battleResult && next.battleResult != null) {
        final battleData = next.battleResult!;
        _showInfo(_describeBattleResult(battleData));
        if (battleData['result'] == 'VICTORY') {
          final targetH3 = battleData['h3Index'] as String?;
          if (targetH3 != null && targetH3.isNotEmpty) {
            final currentNickname = ref.read(nicknameProvider);
            ref.read(mapRepositoryProvider).markHexOccupied(
                  h3Index: targetH3,
                  ownerName: currentNickname.isNotEmpty ? currentNickname : 'You',
                  isCenter: false,
                  hasGarrison: true,
                );
            unawaited(ref.read(territoryListProvider.notifier).refresh());
            unawaited(ref.read(armyOverviewProvider.notifier).refreshFromBarracks());
          }
        }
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
          Positioned(
            right: 16,
            bottom: 24,
            child: FloatingActionButton.small(
              heroTag: 'recenter_gps_button',
              onPressed: _recenterOnCurrentLocation,
              backgroundColor: const Color(0xE6121824),
              foregroundColor: Colors.blueAccent,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: const BorderSide(color: Color(0x332196F3)),
              ),
              tooltip: 'Center on current location',
              child: const Icon(Icons.my_location, size: 20),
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
    while (_pendingHexSourceHexes != null) {
      final hexes = _pendingHexSourceHexes!;
      _pendingHexSourceHexes = null;
      final map = _mapboxMap;
      if (map == null || !_styleReady) {
        break;
      }

      try {
        final source = await map.style.getSource(_hexSourceId);
        if (source is GeoJsonSource) {
          await source.updateGeoJSON(jsonEncode(_buildHexFeatureCollection(hexes)));
        } else {
          await _ensureGameLayers();
        }
      } catch (_) {
        await _ensureGameLayers();
      }
    }
    _hexSourceRefreshInProgress = false;
  }

  Map<String, dynamic> _buildHexFeatureCollection(List<HexTile> hexes) {
    final features = <Map<String, dynamic>>[];

    for (final hex in hexes) {
      final h3Index = _parseH3(hex.h3Index);
      final boundary = _h3.h3ToGeoBoundary(h3Index);
      final ring = boundary
          .map((coord) => [coord.lon, coord.lat])
          .toList(growable: true);
      if (ring.isNotEmpty) {
        ring.add(ring.first);
      }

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

  Future<void> _recenterOnCurrentLocation() async {
    final map = _mapboxMap;
    if (map == null) {
      return;
    }

    final position = _currentPosition;
    if (position == null) {
      _showInfo('Waiting for GPS location...');
      return;
    }

    await map.easeTo(
      CameraOptions(
        center: Point(
          coordinates: Position(position.longitude, position.latitude),
        ),
        zoom: ref.read(appConfigProvider).mapDefaultZoom,
      ),
      MapAnimationOptions(duration: 500),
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
    List<HexTile> visibleHexes,
  ) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) {
        return SafeArea(
          child: _HexBottomSheet(
            hex: hex,
            visibleHexes: visibleHexes,
            currentH3Index: _currentH3Index,
            onEstablishPressed: (territoryName) =>
                _establishTerritory(hex, territoryName),
            onOccupyPressed: (composition, territoryName) =>
                _occupyHex(hex, composition, territoryName),
            onSetCenterPressed: (value) => _setCenter(hex, value),
            onDeployGarrisonPressed: (composition) => _sendGarrisonModify(
              hex: hex,
              action: 'DEPLOY',
              composition: composition,
            ),
            onWithdrawGarrisonPressed: (composition) => _sendGarrisonModify(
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
            onScoutPressed: (supportCount) => _scoutHex(hex, supportCount: supportCount),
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
      _showInfo('Reinforcements can only be sent to owned sectors.');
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

  Future<void> _scoutHex(HexTile hex, {int supportCount = 1}) async {
    if (_currentH3Index != hex.h3Index) {
      _showInfo('You must physically stand on this hex to perform reconnaissance.');
      return;
    }

    final controller = ref.read(gameSocketEventControllerProvider);
    controller.sendScoutHex(hex.h3Index, supportCount: supportCount);
    _showInfo('Scouting mission dispatched ($supportCount Support burned).');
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
    return hex.state == HexState.owned;
  }

  String _describeScoutResult(Map<String, dynamic>? payload) {
    if (payload == null) {
      return 'Scout result received.';
    }

    final status = (payload['status'] as String?)?.toUpperCase();
    final targetH3Index = payload['targetH3Index'] as String?;
    final burned = (payload['burnedSupportCount'] as num?)?.toInt() ?? 1;

    if (status == 'EXACT') {
      final revealed = (payload['revealedCount'] as num?)?.toInt() ?? 0;
      final comp = payload['composition'];
      if (comp is List && comp.isNotEmpty) {
        return 'Reconnaissance completed on $targetH3Index: Exact garrison $revealed soldiers! Breakdown revealed.';
      }
      return 'Reconnaissance completed on $targetH3Index: Exactly $revealed soldiers garrisoned (Burned: $burned Support).';
    }

    if (status == 'ESTIMATE') {
      final min = (payload['minCount'] as num?)?.toInt();
      final max = (payload['maxCount'] as num?)?.toInt();
      final error = (payload['errorMarginPercent'] as num?)?.toInt() ?? 15;
      return 'Intelligence refined: Estimated $min–$max soldiers (±$error%, Burned: $burned Support).';
    }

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
            const Icon(Icons.location_off, size: 48, color: Colors.amber),
            const SizedBox(height: 16),
            Text(
              message,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodyLarge,
            ),
            const SizedBox(height: 16),
            ElevatedButton(
              onPressed: onRetry,
              child: const Text('Retry'),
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
    final hexCount = hexesAsync.when(
      data: (hexes) => hexes.where((hex) => hex.state == HexState.owned).length,
      loading: () => 0,
      error: (_, __) => 0,
    );

    final reserveCount = armyOverviewAsync.when(
      data: (overview) => overview.reserveCount,
      loading: () => 0,
      error: (_, __) => 0,
    );

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(
          children: [
            InkWell(
              onTap: () => context.push(AppRoute.profile),
              borderRadius: BorderRadius.circular(16),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: const Color(0xE6121824),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: const Color(0x332196F3)),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.person, size: 16, color: Colors.blueAccent),
                    const SizedBox(width: 6),
                    Text(
                      nickname,
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const Spacer(),
            InkWell(
              onTap: () => context.push(AppRoute.battleLogs),
              borderRadius: BorderRadius.circular(16),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: const Color(0xE6121824),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: const Color(0x332196F3)),
                ),
                child: const Icon(Icons.receipt_long, size: 16, color: Colors.white70),
              ),
            ),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: const Color(0xE6121824),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: const Color(0x332196F3)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.shield, size: 16, color: Colors.blueAccent),
                  const SizedBox(width: 6),
                  Text(
                    'Hexes: $hexCount',
                    style: const TextStyle(color: Colors.white),
                  ),
                  const SizedBox(width: 12),
                  const Icon(Icons.group, size: 16, color: Colors.greenAccent),
                  const SizedBox(width: 6),
                  Text(
                    'Power: $reserveCount',
                    style: const TextStyle(color: Colors.white),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _QuickActionButton extends StatelessWidget {
  const _QuickActionButton({required this.label, required this.onPressed});

  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return ElevatedButton(
      onPressed: onPressed,
      style: ElevatedButton.styleFrom(
        backgroundColor: const Color(0xE6121824),
        foregroundColor: Colors.white,
        padding: const EdgeInsets.symmetric(vertical: 12),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: const BorderSide(color: Color(0x332196F3)),
        ),
      ),
      child: Text(
        label,
        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
      ),
    );
  }
}

class _HexBottomSheet extends ConsumerStatefulWidget {
  const _HexBottomSheet({
    required this.hex,
    required this.visibleHexes,
    required this.currentH3Index,
    required this.onEstablishPressed,
    required this.onOccupyPressed,
    required this.onSetCenterPressed,
    required this.onDeployGarrisonPressed,
    required this.onWithdrawGarrisonPressed,
    required this.onSendReinforcementPressed,
    required this.onSendReinforcementBurnPressed,
    required this.onSendReinforcementLossyPressed,
    required this.onScoutPressed,
    required this.onAttackPressed,
  });

  final HexTile hex;
  final List<HexTile> visibleHexes;
  final String? currentH3Index;
  final ValueChanged<String> onEstablishPressed;
  final void Function(List<Map<String, dynamic>> composition, String? territoryName)
      onOccupyPressed;
  final ValueChanged<bool> onSetCenterPressed;
  final ValueChanged<List<Map<String, dynamic>>> onDeployGarrisonPressed;
  final ValueChanged<List<Map<String, dynamic>>> onWithdrawGarrisonPressed;
  final ValueChanged<List<Map<String, dynamic>>> onSendReinforcementPressed;
  final ValueChanged<List<Map<String, dynamic>>> onSendReinforcementBurnPressed;
  final ValueChanged<List<Map<String, dynamic>>> onSendReinforcementLossyPressed;
  final void Function(int supportCount) onScoutPressed;
  final ValueChanged<List<Map<String, dynamic>>> onAttackPressed;

  @override
  ConsumerState<_HexBottomSheet> createState() => _HexBottomSheetState();
}

class _HexBottomSheetState extends ConsumerState<_HexBottomSheet> {
  final TextEditingController _territoryNameController = TextEditingController();
  final Map<String, int> _selectedUnits = <String, int>{};
  final Map<String, TextEditingController> _unitControllers = <String, TextEditingController>{};
  Map<String, dynamic>? _hexDetail;
  bool _isLoadingDetail = true;

  @override
  void initState() {
    super.initState();
    _fetchDetail();
  }

  @override
  void dispose() {
    _territoryNameController.dispose();
    for (final controller in _unitControllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _fetchDetail() async {
    try {
      final detail = await ref
          .read(gameApiDataSourceProvider)
          .getHexDetail(widget.hex.h3Index);
      if (mounted) {
        setState(() {
          _hexDetail = detail;
          _isLoadingDetail = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _isLoadingDetail = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final armyOverview = ref.watch(armyOverviewProvider).valueOrNull;
    final reserves = armyOverview?.reserves ?? const [];
    final availableSupports = reserves
        .where((b) => b.type == 'SUPPORT')
        .fold<int>(0, (sum, b) => sum + b.count);
    final isStandingOnHex = widget.currentH3Index == widget.hex.h3Index;

    // Enemy intelligence analysis
    final detail = _hexDetail;
    final jammingMap = detail?['jamming'] as Map<String, dynamic>?;
    final intelMap = detail?['scoutIntel'] as Map<String, dynamic>?;
    final hasSupportDefenders = jammingMap?['hasSupportDefenders'] == true;
    final jammingLevel = (jammingMap?['jammingLevel'] as num?)?.toInt() ?? 0;
    final intelStatus = (intelMap?['status'] as String?)?.toUpperCase();
    final revealedGarrisonCount = (intelMap?['revealedCount'] as num?)?.toInt() ??
        (detail?['garrisonCount'] as num?)?.toInt();
    final minCount = (intelMap?['minCount'] as num?)?.toInt();
    final maxCount = (intelMap?['maxCount'] as num?)?.toInt();
    final errorMargin = (intelMap?['errorMarginPercent'] as num?)?.toInt();

    return Container(
      decoration: const BoxDecoration(
        color: Color(0xF2121824),
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        border: Border(top: BorderSide(color: Color(0x332196F3))),
      ),
      padding: EdgeInsets.only(
        left: 16,
        right: 16,
        top: 16,
        bottom: MediaQuery.of(context).viewInsets.bottom + 16,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(
                  widget.hex.state == HexState.owned
                      ? Icons.shield
                      : widget.hex.state == HexState.enemy
                          ? Icons.warning
                          : Icons.check_box_outline_blank,
                  color: widget.hex.state == HexState.owned
                      ? Colors.blueAccent
                      : widget.hex.state == HexState.enemy
                          ? Colors.redAccent
                          : Colors.white70,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.hex.h3Index,
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.bold,
                          fontSize: 14,
                        ),
                      ),
                      Text(
                        widget.hex.state == HexState.owned
                            ? 'Owned by you'
                            : widget.hex.state == HexState.enemy
                                ? 'Occupied by ${widget.hex.ownerName ?? "Enemy"}'
                                : 'Free Hexagon',
                        style: TextStyle(
                          color: widget.hex.state == HexState.enemy
                              ? Colors.redAccent
                              : Colors.white70,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
                if (isStandingOnHex)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: Colors.green.withOpacity(0.2),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: Colors.greenAccent),
                    ),
                    child: const Text(
                      'You are here',
                      style: TextStyle(color: Colors.greenAccent, fontSize: 11),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            if (_isLoadingDetail)
              const Center(child: CircularProgressIndicator())
            else ...[
              if (widget.hex.state == HexState.free) ...[
                TextField(
                  controller: _territoryNameController,
                  decoration: const InputDecoration(
                    labelText: 'Territory Name (optional)',
                    border: OutlineInputBorder(),
                  ),
                  style: const TextStyle(color: Colors.white),
                ),
                const SizedBox(height: 8),
                ElevatedButton(
                  onPressed: isStandingOnHex
                      ? () {
                          final comp = _buildSelectedComposition();
                          widget.onOccupyPressed(
                            comp,
                            _territoryNameController.text.trim().isEmpty
                                ? null
                                : _territoryNameController.text.trim(),
                          );
                        }
                      : null,
                  child: const Text('Occupy Hexagon'),
                ),
              ] else if (widget.hex.state == HexState.enemy) ...[
                // Enemy Intelligence Card
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color(0x221D2633),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: hasSupportDefenders ? Colors.amber.withOpacity(0.4) : Colors.greenAccent.withOpacity(0.4),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            hasSupportDefenders ? Icons.radar : Icons.remove_red_eye_outlined,
                            size: 16,
                            color: hasSupportDefenders ? Colors.amberAccent : Colors.greenAccent,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            hasSupportDefenders
                                ? 'Radar Jamming Active (Level $jammingLevel)'
                                : 'No Radar Jamming (0 Support Defenders)',
                            style: TextStyle(
                              color: hasSupportDefenders ? Colors.amberAccent : Colors.greenAccent,
                              fontWeight: FontWeight.bold,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      if (!hasSupportDefenders && revealedGarrisonCount != null)
                        Text(
                          'Unobscured garrison: $revealedGarrisonCount soldiers',
                          style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.bold),
                        )
                      else if (intelStatus == 'EXACT' && revealedGarrisonCount != null)
                        Text(
                          'Reconnaissance complete: Exactly $revealedGarrisonCount soldiers',
                          style: const TextStyle(color: Colors.greenAccent, fontSize: 13, fontWeight: FontWeight.bold),
                        )
                      else if (intelStatus == 'ESTIMATE' && minCount != null && maxCount != null)
                        Text(
                          'Estimated garrison: $minCount–$maxCount soldiers (±$errorMargin%)',
                          style: const TextStyle(color: Colors.cyanAccent, fontSize: 13, fontWeight: FontWeight.bold),
                        )
                      else
                        Text(
                          detail?['fogOfWar'] as String? ?? '??? soldiers (Jamming Active)',
                          style: const TextStyle(color: Colors.white70, fontSize: 13),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                ElevatedButton(
                  onPressed: isStandingOnHex
                      ? () {
                          final comp = _buildSelectedComposition();
                          widget.onAttackPressed(comp);
                          Navigator.of(context).pop();
                        }
                      : null,
                  style: ElevatedButton.styleFrom(backgroundColor: Colors.redAccent),
                  child: const Text('Attack!'),
                ),
                const SizedBox(height: 8),
                if (hasSupportDefenders && intelStatus != 'EXACT')
                  OutlinedButton.icon(
                    icon: const Icon(Icons.satellite_alt, size: 16),
                    onPressed: isStandingOnHex && availableSupports > 0
                        ? () {
                            widget.onScoutPressed(1);
                            Navigator.of(context).pop();
                          }
                        : null,
                    label: Text(
                      intelStatus == 'ESTIMATE'
                          ? 'Refine Reconnaissance (–1 Support 📡)'
                          : 'Scout Hex (–1 Support 📡)',
                    ),
                  ),
              ] else if (widget.hex.state == HexState.owned) ...[
                ElevatedButton(
                  onPressed: () {
                    final comp = _buildSelectedComposition();
                    widget.onDeployGarrisonPressed(comp);
                  },
                  child: const Text('Deploy Garrison'),
                ),
                const SizedBox(height: 8),
                OutlinedButton(
                  onPressed: () {
                    final comp = _buildSelectedComposition();
                    widget.onWithdrawGarrisonPressed(comp);
                  },
                  child: const Text('Withdraw Garrison'),
                ),
              ],
              if (reserves.isNotEmpty) ...[
                const SizedBox(height: 16),
                const Text(
                  'Assign Units from Reserves:',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 8),
                ...reserves.map((b) {
                  final key = b.type;
                  final controller = _unitControllers.putIfAbsent(
                    key,
                    () => TextEditingController(
                      text: _selectedUnits[key] != null && _selectedUnits[key]! > 0
                          ? '${_selectedUnits[key]}'
                          : '',
                    ),
                  );

                  return Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      decoration: BoxDecoration(
                        color: const Color(0x221D2633),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: const Color(0x332196F3)),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  b.type,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.bold,
                                    fontSize: 13,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  'Available in reserves: ${b.count}',
                                  style: const TextStyle(
                                    color: Colors.white70,
                                    fontSize: 12,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 12),
                          SizedBox(
                            width: 100,
                            child: TextField(
                              controller: controller,
                              keyboardType: TextInputType.number,
                              style: const TextStyle(color: Colors.white, fontSize: 13),
                              decoration: InputDecoration(
                                hintText: '0',
                                hintStyle: const TextStyle(color: Colors.white38),
                                isDense: true,
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 8,
                                ),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(8),
                                  borderSide: const BorderSide(color: Color(0x442196F3)),
                                ),
                                enabledBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(8),
                                  borderSide: const BorderSide(color: Color(0x442196F3)),
                                ),
                                focusedBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(8),
                                  borderSide: const BorderSide(color: Colors.blueAccent),
                                ),
                              ),
                              onChanged: (value) {
                                final entered = int.tryParse(value.trim()) ?? 0;
                                if (entered > b.count) {
                                  controller.text = '${b.count}';
                                  controller.selection = TextSelection.fromPosition(
                                    TextPosition(offset: controller.text.length),
                                  );
                                  _selectedUnits[key] = b.count;
                                } else if (entered <= 0) {
                                  _selectedUnits.remove(key);
                                } else {
                                  _selectedUnits[key] = entered;
                                }
                                setState(() {});
                              },
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                }),
              ],
            ],
          ],
        ),
      ),
    );
  }

  List<Map<String, dynamic>> _buildSelectedComposition() {
    final comp = <Map<String, dynamic>>[];
    for (final entry in _selectedUnits.entries) {
      if (entry.value > 0) {
        comp.add({
          'type': entry.key,
          'count': entry.value,
        });
      }
    }
    return comp;
  }
}
