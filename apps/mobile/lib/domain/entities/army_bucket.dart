enum UnitType { warrior, support }

class ArmyBucket {
  const ArmyBucket({
    required this.type,
    required this.count,
  });

  final UnitType type;
  final int count;
}
