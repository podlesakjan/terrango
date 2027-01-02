import 'dart:async';

import '../../domain/entities/hex_tile.dart';
import '../../domain/repositories/map_repository.dart';
import '../../presentation/providers/app_providers.dart';

class MapRepositoryImpl implements MapRepository {
  MapRepositoryImpl({
    GameSocketEventController? controller,
    String Function()? getCurrentNickname,
  }) : _getCurrentNickname = getCurrentNickname {
    if (controller != null) {
      _bindSocketEvents(controller);
    }
    _emitCurrent();
  }

  final StreamController<List<HexTile>> _controller =
      StreamController<List<HexTile>>.broadcast();
  final Map<String, HexTile> _visibleHexesByIndex = <String, HexTile>{};
  final String Function()? _getCurrentNickname;
  StreamSubscription<dynamic>? _socketSubscription;

  void _bindSocketEvents(GameSocketEventController controller) {
    _socketSubscription = controller.events.listen((event) {
      final eventName = event['event'] as String?;
      final data = event['data'];
      if (data is! Map<String, dynamic>) {
        return;
      }

      switch (eventName) {
        case 'map_snapshot':
          applyMapSnapshot(data);
          break;
        case 'map_grid_update':
          applyMapGridUpdate(data);
          break;
        case 'hex_detail_update':
          applyHexDetailUpdate(data);
          break;
        case 'battle_result':
          if (data['result'] == 'VICTORY') {
            final h3Index = data['h3Index'] as String?;
            if (h3Index != null && h3Index.isNotEmpty) {
              final nickname = _getCurrentNickname?.call();
              markHexOccupied(
                h3Index: h3Index,
                ownerName: nickname != null && nickname.isNotEmpty ? nickname : 'You',
                isCenter: false,
                hasGarrison: true,
              );
            }
          }
          break;
        case 'territory_update':
          final home = data['home'];
          if (home is Map<String, dynamic>) {
            final centerH3 = home['centerH3Index'] as String?;
            if (centerH3 != null && centerH3.isNotEmpty) {
              applyMapGridUpdate({
                'hexagons': [
                  {
                    'h3Index': centerH3,
                    'ownerName': home['name'] ?? _getCurrentNickname?.call(),
                    'color': '#2196F3',
                    'hasGarrison': true,
                    'isCenter': true,
                  },
                ],
              });
            }
          }
          break;
      }
    });
  }

  @override
  Future<List<HexTile>> getVisibleHexes() async {
    return _sortedVisibleHexes();
  }

  @override
  Stream<List<HexTile>> watchVisibleHexes() {
    return _watchVisibleHexes();
  }

  @override
  void applyMapSnapshot(Map<String, dynamic> payload) {
    final hexagons = payload['hexagons'];
    if (hexagons is! List) {
      return;
    }

    final nickname = _getCurrentNickname?.call();
    for (final hex in hexagons.whereType<Map<String, dynamic>>()) {
      final tile = HexTile.fromGridPayload(hex, currentNickname: nickname);
      if (tile.h3Index.isEmpty) {
        continue;
      }
      _mergeHexTile(tile);
    }
    _emitCurrent();
  }

  @override
  void applyMapGridUpdate(Map<String, dynamic> payload) {
    final hexagons = payload['hexagons'];
    if (hexagons is! List) {
      return;
    }

    final nickname = _getCurrentNickname?.call();
    for (final hex in hexagons.whereType<Map<String, dynamic>>()) {
      final tile = HexTile.fromGridPayload(hex, currentNickname: nickname);
      if (tile.h3Index.isEmpty) {
        continue;
      }
      _mergeHexTile(tile);
    }
    _emitCurrent();
  }

  @override
  void applyHexDetailUpdate(Map<String, dynamic> payload) {
    final tile = HexTile.fromDetailPayload(payload);
    if (tile.h3Index.isEmpty) {
      return;
    }

    final existing = _visibleHexesByIndex[tile.h3Index];
    _visibleHexesByIndex[tile.h3Index] = existing == null
        ? tile
        : existing.copyWith(
            state: tile.state,
            ownerName: tile.ownerName ?? existing.ownerName,
            hasGarrison: tile.hasGarrison,
            isCenter: tile.isCenter,
            territoryName: tile.territoryName ?? existing.territoryName,
            backgroundBonusPercent:
                tile.backgroundBonusPercent ?? existing.backgroundBonusPercent,
            jamming: tile.jamming ?? existing.jamming,
            scoutIntel: tile.scoutIntel ?? existing.scoutIntel,
            garrisonCount: tile.garrisonCount ?? existing.garrisonCount,
            fogOfWar: tile.fogOfWar ?? existing.fogOfWar,
          );
    _emitCurrent();
  }

  @override
  void markHexOccupied({
    required String h3Index,
    required String ownerName,
    String? territoryName,
    bool isCenter = false,
    bool hasGarrison = true,
  }) {
    if (h3Index.isEmpty) {
      return;
    }

    final existing = _visibleHexesByIndex[h3Index];
    final updated = (existing ??
            HexTile(
              h3Index: h3Index,
              state: HexState.owned,
            ))
        .copyWith(
      state: HexState.owned,
      ownerName: ownerName,
      color: '#2196F3',
      hasGarrison: hasGarrison,
      isCenter: isCenter,
      territoryName: territoryName ?? existing?.territoryName,
    );

    _visibleHexesByIndex[h3Index] = updated;
    _emitCurrent();
  }

  void _mergeHexTile(HexTile tile) {
    final existing = _visibleHexesByIndex[tile.h3Index];
    if (existing == null) {
      _visibleHexesByIndex[tile.h3Index] = tile;
      return;
    }

    _visibleHexesByIndex[tile.h3Index] = existing.copyWith(
      state: tile.state,
      ownerName: tile.ownerName,
      color: tile.color,
      hasGarrison: tile.hasGarrison,
      isCenter: tile.isCenter,
    );
  }

  List<HexTile> _sortedVisibleHexes() {
    final tiles = _visibleHexesByIndex.values.toList(growable: false);
    tiles.sort((a, b) => a.h3Index.compareTo(b.h3Index));
    return List<HexTile>.unmodifiable(tiles);
  }

  void _emitCurrent() {
    if (_controller.isClosed) {
      return;
    }
    _controller.add(_sortedVisibleHexes());
  }

  void dispose() {
    _socketSubscription?.cancel();
    _controller.close();
  }

  Stream<List<HexTile>> _watchVisibleHexes() async* {
    yield _sortedVisibleHexes();
    await for (final tiles in _controller.stream) {
      yield tiles;
    }
  }
}
