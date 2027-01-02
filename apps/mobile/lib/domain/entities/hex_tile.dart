enum HexState { free, owned, enemy }

class HexJammingData {
  const HexJammingData({
    required this.hasSupportDefenders,
    required this.isJammed,
    required this.jammingLevel,
  });

  final bool hasSupportDefenders;
  final bool isJammed;
  final int jammingLevel;

  factory HexJammingData.fromMap(Map<String, dynamic> map) {
    return HexJammingData(
      hasSupportDefenders: map['hasSupportDefenders'] == true,
      isJammed: map['isJammed'] == true,
      jammingLevel: (map['jammingLevel'] as num?)?.toInt() ?? 0,
    );
  }
}

class HexScoutIntelData {
  const HexScoutIntelData({
    required this.status,
    this.minCount,
    this.maxCount,
    this.revealedCount,
    this.errorMarginPercent,
    this.composition,
  });

  final String status;
  final int? minCount;
  final int? maxCount;
  final int? revealedCount;
  final int? errorMarginPercent;
  final List<Map<String, dynamic>>? composition;

  factory HexScoutIntelData.fromMap(Map<String, dynamic> map) {
    final compRaw = map['composition'];
    List<Map<String, dynamic>>? composition;
    if (compRaw is List) {
      composition = compRaw.whereType<Map<String, dynamic>>().toList(growable: false);
    }

    return HexScoutIntelData(
      status: (map['status'] as String?)?.toUpperCase() ?? 'UNKNOWN',
      minCount: (map['minCount'] as num?)?.toInt(),
      maxCount: (map['maxCount'] as num?)?.toInt(),
      revealedCount: (map['revealedCount'] as num?)?.toInt(),
      errorMarginPercent: (map['errorMarginPercent'] as num?)?.toInt(),
      composition: composition,
    );
  }
}

class HexTile {
  const HexTile({
    required this.h3Index,
    required this.state,
    this.ownerName,
    this.hasGarrison = false,
    this.isCenter = false,
    this.territoryName,
    this.color,
    this.backgroundBonusPercent,
    this.jamming,
    this.scoutIntel,
    this.garrisonCount,
    this.fogOfWar,
  });

  final String h3Index;
  final HexState state;
  final String? ownerName;
  final bool hasGarrison;
  final bool isCenter;
  final String? territoryName;
  final String? color;
  final int? backgroundBonusPercent;
  final HexJammingData? jamming;
  final HexScoutIntelData? scoutIntel;
  final int? garrisonCount;
  final String? fogOfWar;

  HexTile copyWith({
    String? h3Index,
    HexState? state,
    String? ownerName,
    bool? hasGarrison,
    bool? isCenter,
    String? territoryName,
    String? color,
    int? backgroundBonusPercent,
    HexJammingData? jamming,
    HexScoutIntelData? scoutIntel,
    int? garrisonCount,
    String? fogOfWar,
  }) {
    return HexTile(
      h3Index: h3Index ?? this.h3Index,
      state: state ?? this.state,
      ownerName: ownerName ?? this.ownerName,
      hasGarrison: hasGarrison ?? this.hasGarrison,
      isCenter: isCenter ?? this.isCenter,
      territoryName: territoryName ?? this.territoryName,
      color: color ?? this.color,
      backgroundBonusPercent: backgroundBonusPercent ?? this.backgroundBonusPercent,
      jamming: jamming ?? this.jamming,
      scoutIntel: scoutIntel ?? this.scoutIntel,
      garrisonCount: garrisonCount ?? this.garrisonCount,
      fogOfWar: fogOfWar ?? this.fogOfWar,
    );
  }

  factory HexTile.fromGridPayload(
    Map<String, dynamic> payload, {
    String? currentNickname,
  }) {
    final h3Index = (payload['h3Index'] as String?)?.trim() ?? '';
    final ownerName = _cleanString(payload['ownerName']);
    final color = _cleanString(payload['color']);
    final hasGarrison = payload['hasGarrison'] == true;
    final isCenter = payload['isCenter'] == true;
    return HexTile(
      h3Index: h3Index,
      state: _stateFromGrid(
        ownerName: ownerName,
        color: color,
        currentNickname: currentNickname,
      ),
      ownerName: ownerName,
      hasGarrison: hasGarrison,
      isCenter: isCenter,
      color: color,
    );
  }

  factory HexTile.fromDetailPayload(Map<String, dynamic> payload) {
    final h3Index = (payload['h3Index'] as String?)?.trim() ?? '';
    final state = _stateFromString(payload['state']) ?? HexState.free;
    final territory = payload['territory'] is Map<String, dynamic>
        ? payload['territory'] as Map<String, dynamic>
        : const <String, dynamic>{};

    final jammingRaw = payload['jamming'];
    final jamming = jammingRaw is Map<String, dynamic>
        ? HexJammingData.fromMap(jammingRaw)
        : null;

    final scoutIntelRaw = payload['scoutIntel'];
    final scoutIntel = scoutIntelRaw is Map<String, dynamic>
        ? HexScoutIntelData.fromMap(scoutIntelRaw)
        : null;

    final garrisonCount = (payload['garrisonCount'] as num?)?.toInt();
    final fogOfWar = _cleanString(payload['fogOfWar']);

    return HexTile(
      h3Index: h3Index,
      state: state,
      ownerName: _cleanString(payload['ownerName']),
      hasGarrison: payload['garrison'] is Map<String, dynamic> || garrisonCount != null,
      isCenter: payload['isCenter'] == true,
      territoryName: _cleanString(territory['name']),
      backgroundBonusPercent: (payload['backgroundBonusPercent'] as num?)?.toInt(),
      jamming: jamming,
      scoutIntel: scoutIntel,
      garrisonCount: garrisonCount,
      fogOfWar: fogOfWar,
    );
  }

  static HexState _stateFromGrid({
    required String? ownerName,
    required String? color,
    String? currentNickname,
  }) {
    if (ownerName == null || ownerName.isEmpty) {
      return HexState.free;
    }

    if (currentNickname != null &&
        currentNickname.isNotEmpty &&
        ownerName.toLowerCase() == currentNickname.toLowerCase()) {
      return HexState.owned;
    }

    if (color != null) {
      final normalized = color.toLowerCase();
      if (normalized == '#2196f3' ||
          normalized == '#1976d2' ||
          normalized == 'blue') {
        return HexState.owned;
      }
      if (normalized == '#e53935' || normalized == 'red') {
        return HexState.enemy;
      }
    }

    return HexState.enemy;
  }

  static HexState? _stateFromString(dynamic value) {
    final raw = value?.toString().toUpperCase();
    return switch (raw) {
      'FREE' => HexState.free,
      'OWNED' => HexState.owned,
      'ENEMY' => HexState.enemy,
      _ => null,
    };
  }

  static String? _cleanString(dynamic value) {
    final text = value?.toString().trim();
    if (text == null || text.isEmpty) {
      return null;
    }
    return text;
  }
}
