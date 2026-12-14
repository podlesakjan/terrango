class SoldierBucketSummary {
  const SoldierBucketSummary({
    required this.type,
    required this.count,
  });

  final String type;
  final int count;

  String get key => type;

  factory SoldierBucketSummary.fromServer(Map<String, dynamic> data) {
    return SoldierBucketSummary(
      type: (data['type'] as String? ?? '').toUpperCase(),
      count: (data['count'] as num?)?.toInt() ?? 0,
    );
  }
}

class PatrolSummary {
  const PatrolSummary({
    required this.h3Index,
    required this.territoryName,
    required this.soldierCount,
  });

  final String h3Index;
  final String territoryName;
  final int soldierCount;

  factory PatrolSummary.fromServer(Map<String, dynamic> data) {
    return PatrolSummary(
      h3Index: (data['h3Index'] as String? ?? '').trim(),
      territoryName: (data['territoryName'] as String? ?? 'Unknown Territory').trim(),
      soldierCount: (data['soldierCount'] as num?)?.toInt() ?? 0,
    );
  }
}

class ArmyOverview {
  const ArmyOverview({
    required this.reserveCount,
    required this.warriorCount,
    required this.supportCount,
    required this.patrolCount,
    required this.reserves,
    required this.patrols,
  });

  final int reserveCount;
  final int warriorCount;
  final int supportCount;
  final int patrolCount;
  final List<SoldierBucketSummary> reserves;
  final List<PatrolSummary> patrols;

  static const empty = ArmyOverview(
    reserveCount: 0,
    warriorCount: 0,
    supportCount: 0,
    patrolCount: 0,
    reserves: <SoldierBucketSummary>[],
    patrols: <PatrolSummary>[],
  );

  ArmyOverview copyWith({
    int? reserveCount,
    int? warriorCount,
    int? supportCount,
    int? patrolCount,
    List<SoldierBucketSummary>? reserves,
    List<PatrolSummary>? patrols,
  }) {
    return ArmyOverview(
      reserveCount: reserveCount ?? this.reserveCount,
      warriorCount: warriorCount ?? this.warriorCount,
      supportCount: supportCount ?? this.supportCount,
      patrolCount: patrolCount ?? this.patrolCount,
      reserves: reserves ?? this.reserves,
      patrols: patrols ?? this.patrols,
    );
  }

  factory ArmyOverview.fromServer(Map<String, dynamic> data) {
    final reserves = (data['reserves'] as List<dynamic>? ?? const <dynamic>[])
        .whereType<Map<String, dynamic>>()
        .map(SoldierBucketSummary.fromServer)
        .where((bucket) => bucket.count > 0)
        .toList(growable: false)
      ..sort((left, right) => right.count.compareTo(left.count));

    final patrols = (data['patrols'] as List<dynamic>? ?? const <dynamic>[])
        .whereType<Map<String, dynamic>>()
        .map(PatrolSummary.fromServer)
        .where((patrol) => patrol.soldierCount > 0)
        .toList(growable: false)
      ..sort((left, right) => right.soldierCount.compareTo(left.soldierCount));

    var reserveCount = 0;
    var warriorCount = 0;
    var supportCount = 0;

    for (final bucket in reserves) {
      final count = bucket.count;
      reserveCount += count;
      if (bucket.type == 'WARRIOR') {
        warriorCount += count;
      } else if (bucket.type == 'SUPPORT') {
        supportCount += count;
      }
    }

    return ArmyOverview(
      reserveCount: reserveCount,
      warriorCount: warriorCount,
      supportCount: supportCount,
      patrolCount: patrols.fold<int>(0, (sum, patrol) => sum + patrol.soldierCount),
      reserves: List<SoldierBucketSummary>.unmodifiable(reserves),
      patrols: List<PatrolSummary>.unmodifiable(patrols),
    );
  }
}