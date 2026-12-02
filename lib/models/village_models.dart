enum AlarmType {
  none,
  system,
  fullscreen
}

class BoostData {
  final int builderBoost;
  final int labBoost;
  final int petBoost;
  final int builderConsumable;
  final int labConsumable;
  final int clocktowerBoost; // MỚI: Tháp đồng hồ Làng Đêm
  final int builderHelperTimer;
  final int labHelperTimer;

  BoostData({
    this.builderBoost = 0,
    this.labBoost = 0,
    this.petBoost = 0,
    this.builderConsumable = 0,
    this.labConsumable = 0,
    this.clocktowerBoost = 0,
    this.builderHelperTimer = 0,
    this.labHelperTimer = 0,
  });

  factory BoostData.fromJson(
    Map<String, dynamic>? json, {
    int builderHelperTimer = 0,
    int labHelperTimer = 0,
  }) {
    if (json == null) {
      return BoostData(
        builderHelperTimer: builderHelperTimer,
        labHelperTimer: labHelperTimer,
      );
    }
    return BoostData(
      builderBoost: json['builder_boost'] ?? 0,
      labBoost: json['lab_boost'] ?? 0,
      petBoost: json['pet_boost'] ?? 0,
      builderConsumable: json['builder_consumable'] ?? 0,
      labConsumable: json['lab_consumable'] ?? 0,
      clocktowerBoost: json['clocktower_boost'] ?? 0,
      builderHelperTimer: builderHelperTimer,
      labHelperTimer: labHelperTimer,
    );
  }
}

class UpgradeItem {
  final String instanceId;
  final int dataId;
  final int level;
  final int originalTimer;
  final DateTime realEta;
  final bool isExtra;
  AlarmType alarmType;

  UpgradeItem({
    required this.instanceId,
    required this.dataId,
    required this.level,
    required this.originalTimer,
    required this.realEta,
    this.isExtra = false,
    this.alarmType = AlarmType.fullscreen,
  });
}

class VillageData {
  final String tag;
  final int timestamp;
  final int baseBuilders;
  final int totalBuilders2; // MỚI: Tổng số thợ xây đêm
  final BoostData boosts;
  final List<UpgradeItem> buildersItems;
  final List<UpgradeItem> petItems;
  final List<UpgradeItem> labItems;
  final List<UpgradeItem> builders2Items; // MỚI: Danh sách nâng cấp Làng Đêm
  final List<UpgradeItem> lab2Items;      // MỚI: Lính Làng Đêm

  VillageData({
    required this.tag,
    required this.timestamp,
    required this.baseBuilders,
    required this.totalBuilders2,
    required this.boosts,
    required this.buildersItems,
    required this.petItems,
    required this.labItems,
    required this.builders2Items,
    required this.lab2Items,
  });

  static int _dynamicTotal(List<UpgradeItem> items, int baseSlots) {
    final DateTime now = DateTime.now();
    int activeCount = 0;
    int extraCount = 0;
    for (final item in items) {
      if (item.realEta.isAfter(now)) {
        activeCount++;
        if (item.isExtra) extraCount++;
      }
    }
    final int expectedTotal = baseSlots + extraCount;
    return activeCount > expectedTotal ? activeCount : expectedTotal;
  }

  static List<UpgradeItem> _activeSorted(List<UpgradeItem> items) {
    final DateTime now = DateTime.now();
    final list = items.where((i) => i.realEta.isAfter(now)).toList();
    list.sort((a, b) => a.realEta.compareTo(b.realEta));
    return list;
  }

  // Tính động tổng số thợ xây (bao gồm thợ xây yêu tinh nếu đang hoạt động)
  int get totalBuilders => _dynamicTotal(buildersItems, baseBuilders);

  // Tính động tổng số slot phòng thí nghiệm Làng Chính (bao gồm nhà nghiên cứu yêu tinh)
  int get totalLab => _dynamicTotal(labItems, 1);

  // Tổng số slot phòng thí nghiệm Làng Đêm (Star Lab)
  int get totalLab2 => _dynamicTotal(lab2Items, 1);

  List<UpgradeItem> get activeBuilders => _activeSorted(buildersItems);
  List<UpgradeItem> get activePets => _activeSorted(petItems);
  List<UpgradeItem> get activeLab => _activeSorted(labItems);
  List<UpgradeItem> get activeBuilders2 => _activeSorted(builders2Items);
  List<UpgradeItem> get activeLab2 => _activeSorted(lab2Items);
}
