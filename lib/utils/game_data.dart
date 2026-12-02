import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'app_strings.dart';

/// Tự động đối chiếu và tải mapping mới từ GitHub khi gặp mã ID chưa có trong từ điển cục bộ.
class GameDataSync {
  static const String _mappingTxtUrl =
      'https://raw.githubusercontent.com/NightOwlEyes/COC_Timer/main/Dictionary/Mapping.txt';
  static const String _gameDataDartUrl =
      'https://raw.githubusercontent.com/NightOwlEyes/COC_Timer/main/lib/utils/game_data.dart';

  static const String _prefsViKey = 'remote_game_data_vi';
  static const String _prefsEnKey = 'remote_game_data_en';
  static const String _prefsMissedKey = 'remote_game_data_missed';

  static const Duration _missedCooldownDuration = Duration(hours: 6);
  static const Duration _errorRetryDelay = Duration(minutes: 5);

  static final RegExp _entryRegex = RegExp(r'(\d+)\s*:\s*"((?:[^"\\]|\\.)*)"');

  static final Map<int, String> _remoteVi = {};
  static final Map<int, String> _remoteEn = {};
  static final Map<int, int> _missedCooldown = {};
  static final Set<int> _pendingIds = {};

  static Future<void>? _inFlightFetch;
  static int _lastErrorAtMs = 0;

  @visibleForTesting
  static Future<String?> Function(String url)? debugFetcher;

  @visibleForTesting
  static void resetForTesting() {
    _remoteVi.clear();
    _remoteEn.clear();
    _missedCooldown.clear();
    _pendingIds.clear();
    _inFlightFetch = null;
    _lastErrorAtMs = 0;
    debugFetcher = null;
  }

  static Future<void> init() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _loadIntStringMap(prefs.getString(_prefsViKey), _remoteVi);
      _loadIntStringMap(prefs.getString(_prefsEnKey), _remoteEn);
      _loadIntIntMap(prefs.getString(_prefsMissedKey), _missedCooldown);
    } catch (e) {
      debugPrint("Lỗi nạp remote game data: $e");
    }
  }

  static String? lookupVi(int id) => _remoteVi[id];
  static String? lookupEn(int id) => _remoteEn[id];

  /// Kiểm tra bất đồng bộ khi gặp [id] không có trong từ điển; có chống gọi lặp cho ID chưa có trên GitHub.
  static void checkMissingId(int id) {
    if (id <= 0) return;
    if (_remoteVi.containsKey(id) || _remoteEn.containsKey(id)) return;

    final int nowMs = DateTime.now().millisecondsSinceEpoch;
    final int? missedAt = _missedCooldown[id];
    if (missedAt != null && (nowMs - missedAt) < _missedCooldownDuration.inMilliseconds) {
      return;
    }
    if (_lastErrorAtMs > 0 && (nowMs - _lastErrorAtMs) < _errorRetryDelay.inMilliseconds) {
      return;
    }

    _pendingIds.add(id);
    if (_inFlightFetch != null) return;

    _inFlightFetch = _runFetch().whenComplete(() {
      _inFlightFetch = null;
    });
  }

  static Future<void> _runFetch() async {
    final Set<int> targets = Set<int>.from(_pendingIds);
    _pendingIds.clear();
    if (targets.isEmpty) return;

    ({Map<int, String> vi, Map<int, String> en})? fetched;
    bool networkSucceeded = false;

    final String? mappingBody = await _fetchUrl(_mappingTxtUrl);
    if (mappingBody != null) {
      networkSucceeded = true;
      final parsed = parseMappingTxt(mappingBody);
      if (parsed.vi.isNotEmpty || parsed.en.isNotEmpty) {
        fetched = parsed;
      }
    }

    bool hasAllTargets = fetched != null &&
        targets.every((id) => fetched!.vi.containsKey(id) || fetched.en.containsKey(id));

    if (!hasAllTargets) {
      final String? dartBody = await _fetchUrl(_gameDataDartUrl);
      if (dartBody != null) {
        networkSucceeded = true;
        final parsed = parseGameDataDart(dartBody);
        if (parsed.vi.isNotEmpty || parsed.en.isNotEmpty) {
          fetched = (
            vi: {...?fetched?.vi, ...parsed.vi},
            en: {...?fetched?.en, ...parsed.en},
          );
        }
      }
    }

    if (!networkSucceeded) {
      _lastErrorAtMs = DateTime.now().millisecondsSinceEpoch;
      return;
    }

    targets.addAll(_pendingIds);
    _pendingIds.clear();

    final int nowMs = DateTime.now().millisecondsSinceEpoch;
    bool foundAny = false;
    bool missedChanged = false;

    for (final id in targets) {
      final bool existsRemote = fetched != null &&
          (fetched.vi.containsKey(id) || fetched.en.containsKey(id));
      if (existsRemote) {
        foundAny = true;
        if (_missedCooldown.remove(id) != null) missedChanged = true;
      } else {
        _missedCooldown[id] = nowMs;
        missedChanged = true;
      }
    }

    try {
      final prefs = await SharedPreferences.getInstance();
      if (foundAny && fetched != null) {
        _remoteVi.addAll(fetched.vi);
        _remoteEn.addAll(fetched.en);
        await prefs.setString(
          _prefsViKey,
          jsonEncode(_remoteVi.map((k, v) => MapEntry(k.toString(), v))),
        );
        await prefs.setString(
          _prefsEnKey,
          jsonEncode(_remoteEn.map((k, v) => MapEntry(k.toString(), v))),
        );
      }
      if (missedChanged) {
        await prefs.setString(
          _prefsMissedKey,
          jsonEncode(_missedCooldown.map((k, v) => MapEntry(k.toString(), v))),
        );
      }
    } catch (e) {
      debugPrint("Lỗi lưu remote game data: $e");
    }
  }

  static Future<String?> _fetchUrl(String url) async {
    if (debugFetcher != null) {
      return debugFetcher!(url);
    }
    try {
      final res = await http.get(Uri.parse(url)).timeout(const Duration(seconds: 6));
      if (res.statusCode == 200 && res.body.isNotEmpty) {
        return res.body;
      }
    } catch (_) {}
    return null;
  }

  @visibleForTesting
  static ({Map<int, String> vi, Map<int, String> en}) parseMappingTxt(String text) {
    final int enIdx = text.indexOf('"en"');
    final int viIdx = text.indexOf('"vi"');
    if (enIdx < 0 || viIdx < 0) return (vi: {}, en: {});

    final String enBlock = enIdx < viIdx ? text.substring(enIdx, viIdx) : text.substring(enIdx);
    final String viBlock = viIdx < enIdx ? text.substring(viIdx, enIdx) : text.substring(viIdx);
    return (vi: _extractEntries(viBlock), en: _extractEntries(enBlock));
  }

  @visibleForTesting
  static ({Map<int, String> vi, Map<int, String> en}) parseGameDataDart(String text) {
    final Match? viMatch = RegExp(r'^class\s+GameDataVi\b', multiLine: true).firstMatch(text);
    final Match? enMatch = RegExp(r'^class\s+GameDataEn\b', multiLine: true).firstMatch(text);
    if (viMatch == null || enMatch == null) return (vi: {}, en: {});

    final int viIdx = viMatch.start;
    final int enIdx = enMatch.start;
    final String viBlock = viIdx < enIdx ? text.substring(viIdx, enIdx) : text.substring(viIdx);
    final String enBlock = enIdx < viIdx ? text.substring(enIdx, viIdx) : text.substring(enIdx);
    return (vi: _extractEntries(viBlock), en: _extractEntries(enBlock));
  }

  static Map<int, String> _extractEntries(String block) {
    final Map<int, String> result = {};
    for (final match in _entryRegex.allMatches(block)) {
      final int? id = int.tryParse(match.group(1)!);
      if (id != null) {
        result[id] = match.group(2)!.replaceAll(r'\"', '"').replaceAll(r'\\', r'\');
      }
    }
    return result;
  }

  static void _loadIntStringMap(String? raw, Map<int, String> target) {
    if (raw == null || raw.isEmpty) return;
    final Map<String, dynamic> decoded = jsonDecode(raw);
    decoded.forEach((k, v) {
      final int? id = int.tryParse(k);
      if (id != null && v != null) target[id] = v.toString();
    });
  }

  static void _loadIntIntMap(String? raw, Map<int, int> target) {
    if (raw == null || raw.isEmpty) return;
    final Map<String, dynamic> decoded = jsonDecode(raw);
    decoded.forEach((k, v) {
      final int? id = int.tryParse(k);
      final int? ts = v is int ? v : int.tryParse(v.toString());
      if (id != null && ts != null) target[id] = ts;
    });
  }
}

class GameDataVi extends GameData {
  const GameDataVi();

  final Map<int, String> names = const {
    12000005: "Bom khinh khí",
    1000054: "Bom phòng không",
    1000012: "Tháp phòng không",
    1000028: "Tháp thổi khí",
    73000011: "Sứa dữ tợn",
    26000123: "Thần chú giận dữ",
    4000097: "Quản giáo tập sự",
    28000001: "Nữ hoàng cung thủ",
    1000009: "Tháp cung thủ",
    1000048: "Tháp cung thủ",
    4000001: "Cung thủ",
    1000000: "Doanh trại quân đội",
    1000042: "Doanh trại quân đội",
    4000023: "Tiểu long",
    4000041: "Tiểu long",
    4000005: "Khinh khí cầu",
    28000000: "Man di vương",
    4000000: "Man di",
    1000006: "Trại lính",
    26000028: "Thần chú dơi",
    4000052: "Khí cầu chiến",
    1000080: "Bệ trực thăng chiến đấu",
    28000005: "Trực thăng chiến đấu",
    4000092: "Máy khoan chiến tranh",
    1000053: "Bệ cỗ máy chiến đấu",
    28000003: "Cỗ máy chiến đấu",
    4000033: "Minion Beta",
    1000070: "Lò rèn",
    1000065: "Trạm điều khiển B.O.B",
    1000064: "Lều B.O.B",
    1000032: "Tháp bom",
    12000000: "Bom",
    4000035: "Bom thủ",
    1000047: "Lều của B.O.T.O",
    4000022: "Thạch thủ",
    4000034: "Võ sĩ khổng nhân",
    1000040: "Trại lính thợ xây",
    1000034: "Hội trường thợ xây",
    93000000: "Thợ xây học việc",
    1000015: "Lều thợ xây",
    103000013: "Máy ném bánh",
    102000039: "Máy ném bánh - HP",
    102000040: "Máy ném bánh - DPH",
    102000041: "Máy ném bánh - ED",
    4000037: "Xe đại bác",
    1000008: "Đại bác",
    1000044: "Đại bác",
    1000014: "Hội thành",
    1000039: "Tháp đồng hồ",
    26000016: "Thần chú nhân bản",
    1000097: "Phòng thủ tự chế",
    1000055: "Máy đập",
    1000026: "Trại lính hắc ám",
    1000023: "Dàn khoan hắc tiên dược",
    1000024: "Kho chứa hắc tiên dược",
    1000029: "Nhà máy hắc thần chú",
    73000008: "Tê tê độn thổ",
    1000041: "Đại bác nòng kép",
    28000007: "Công tước rồng",
    4000065: "Kỵ sĩ rồng",
    4000008: "Rồng",
    4000038: "Tàu thả xuống",
    4000123: "Thuật sĩ",
    1000031: "Pháo đại bàng",
    26000010: "Thần chú động đất",
    4000059: "Rồng điện",
    73000002: "Cú điện",
    4000095: "Chiến binh phóng điện",
    4000106: "Pháp sư lửa điện",
    1000002: "Máy hút tiên dược",
    1000035: "Máy hút tiên dược",
    1000003: "Kho chứa tiên dược",
    1000036: "Kho chứa tiên dược",
    1000050: "Pháo hoa",
    1000089: "Súng phun lửa",
    4000091: "Xe phóng lửa",
    26000005: "Thần chú đóng băng",
    73000009: "Voi biển băng giá",
    4000150: "Lò lửa",
    1000058: "Mỏ ngọc",
    12000002: "Bom khổng lồ",
    1000057: "Đại bác khổng lồ",
    4000003: "Khổng nhân",
    12000020: "Bom siêu khủng",
    4000002: "Yêu tinh",
    1000004: "Mỏ vàng",
    1000037: "Mỏ vàng",
    1000005: "Kho chứa vàng",
    1000038: "Kho chứa vàng",
    4000013: "Thạch nhân",
    28000002: "Đại quản giáo",
    73000017: "Quạ tham lam",
    1000051: "Vọng gác",
    26000011: "Thần chú tăng tốc",
    4000082: "Thợ săn tướng",
    4000007: "Thầy thuốc",
    1000082: "Lều hồi máu",
    26000001: "Thần chú hồi máu",
    1000093: "Lều người hỗ trợ",
    1000071: "Hội trường tướng",
    103000012: "Tháp săn tướng",
    102000036: "Tháp săn tướng - HP",
    102000037: "Tháp săn tướng - DPS",
    102000038: "Tháp săn tướng - PSL",
    1000019: "Tháp hồ quang điện ẩn",
    1000043: "Tháp hồ quang điện ẩn",
    4000070: "Trư bay lượn",
    4000011: "Trư kỵ sĩ",
    103000011: "Cây nến rực lửa",
    103000033: "Cây nến rực lửa - HP",
    102000034: "Cây nến rực lửa - DPS",
    102000035: "Cây nến rực lửa - TSA",
    26000109: "Thần chú khiên chắn băng",
    4000058: "Băng thạch nhân",
    1000027: "Tháp hỏa ngục",
    26000035: "Thần chú tàng hình",
    26000003: "Thần chú bật nhảy",
    93000001: "Phụ tá phòng thí nghiệm",
    1000007: "Phòng thí nghiệm",
    73000000: "L.A.S.S.I",
    4000017: "Nham khuyển",
    1000063: "Máy phóng dung nham",
    26000000: "Thần chú sấm sét",
    107000008: "Tiều phu",
    4000087: "Máy phóng khúc gỗ",
    107000000: "Xạ thủ tầm xa",
    12000014: "Mìn siêu cấp",
    1000052: "Tháp hồ quang điện siêu cấp",
    4000177: "Thạch nhân thiên thạch",
    73000001: "Bò Tây Tạng dũng mãnh",
    12000013: "Mìn",
    4000024: "Thợ mỏ",
    28000006: "Hoàng tử Minion",
    4000010: "Minion",
    1000077: "Pháo đài đá",
    1000013: "Súng cối",
    1000084: "Tháp nhiều cung thủ",
    1000079: "Tháp đa năng",
    1000045: "Súng cối đa nòng",
    4000042: "Phù thuỷ bóng đêm",
    1000078: "Điền đồn O.T.T.O",
    26000070: "Thần chú siêu tăng trưởng",
    4000009: "P.E.K.K.A",
    1000068: "Chuồng linh thú",
    73000004: "Phượng hoàng lửa",
    73000007: "Thằn lằn phun độc",
    26000009: "Thần chú độc dược",
    4000036: "P.E.K.K.A dũng mãnh",
    93000002: "Người tìm mỏ",
    12000011: "Bẫy đẩy",
    26000002: "Thần chú thịnh nộ",
    4000031: "Man di cuồng nộ",
    26000053: "Thần chú thu quân",
    1000049: "Trại quân tiếp viện",
    1000086: "Tháp phục thù",
    26000098: "Thần chú hồi sinh",
    1000085: "Đại bác bật nẩy",
    1000056: "Lò nung",
    4000110: "Kỵ sĩ rễ cây",
    28000004: "Nữ tướng hoàng gia",
    4000109: "Phù thuỷ tàn tích",
    1000067: "Máy bắn đá",
    12000006: "Mìn bay tầm diệt",
    4000075: "Trại lính bay",
    4000188: "Cỗ xe bay",
    26000017: "Thần chú bộ xương",
    12000008: "Bẫy bộ xương",
    107000001: "Kẻ huỷ diệt",
    4000032: "Cung thủ lén lút",
    73000016: "Dơi hắt xì",
    1000020: "Nhà máy thần chú",
    1000072: "Tháp thần chú",
    73000010: "Cáo linh hồn",
    12000001: "Bẫy bật",
    12000010: "Bẫy bật",
    1000046: "Phòng thí nghiệm sao",
    4000062: "Máy bay thả đá",
    1000102: "Tháp siêu pháp sư",
    4000132: "Cao thủ ném lao",
    12000016: "Bẫy lốc xoáy",
    26000120: "Thần chú vật tổ",
    1000001: "Nhà chính",
    4000135: "Máy phóng binh lính",
    73000003: "Ngựa một sừng",
    4000012: "Valkyrie",
    4000004: "Công thành binh",
    4000051: "Xe phá thành",
    1000033: "Tường thành",
    4000015: "Phù thuỷ",
    1000011: "Tháp pháp sư",
    4000006: "Pháp sư",
    1000059: "Xưởng chế tạo",
    1000081: "Tháp cung",
    1000021: "Tháp cung",
    4000053: "Người tuyết Yeti",
    1000106: "Trại lính tiểu đội",
    1000107: "Tháp gai nhọn",
    1000108: "Tháp pháo hoa",
    26000153: "Thần chú anh hùng",
    4000195: "Tiểu đội Man di Cung thủ",
    4000196: "Tiểu đội Pháp sư Khổng nhân",
    4000197: "Tiểu đội Công thành Binh",
    4000198: "Tiểu đội Minion",
    4000199: "Tiểu đội Khinh khí cầu",
    4000200: "Tiểu đội Phù thủy Thạch nhân",
    4000201: "Tiểu đội Trư Kỵ sĩ",
    4000202: "Tiểu đội Thợ mỏ",
    4000203: "Tiểu đội Thầy thuốc",
    4000204: "Tiểu đội P.E.K.K.A phóng điện",
    4000205: "Tiểu đội Rồng",
    4000206: "Tiểu đội Tiểu long"
  };

  @override
  String getName(int id) {
    final String? found = names[id] ?? GameDataSync.lookupVi(id);
    if (found != null) return found;
    GameDataSync.checkMissingId(id);
    return "t.me/nightowleyes ($id)";
  }
}

class GameDataEn extends GameData {
  const GameDataEn();

  final Map<int, String> names = const {
    12000005: "Air Bomb",
    1000054: "Air Bombs",
    1000012: "Air Defense",
    1000028: "Air Sweeper",
    73000011: "Angry Jelly",
    26000123: "Angry Spell",
    4000097: "Apprentice Warden",
    28000001: "Archer Queen",
    1000009: "Archer Tower",
    1000048: "Archer Tower",
    4000001: "Archer",
    1000000: "Army Camp",
    1000042: "Army Camp",
    4000023: "Baby Dragon",
    4000041: "Baby Dragon",
    4000005: "Balloon",
    28000000: "Barbarian King",
    4000000: "Barbarian",
    1000006: "Barracks",
    26000028: "Bat Spell",
    4000052: "Battle Blimp",
    1000080: "Battle Copter Altar",
    28000005: "Battle Copter",
    4000092: "Battle Drill",
    1000053: "Battle Machine Altar",
    28000003: "Battle Machine",
    4000033: "Beta Minion",
    1000070: "Blacksmith",
    1000065: "B.O.B Control",
    1000064: "B.O.B's Hut",
    1000032: "Bomb Tower",
    12000000: "Bomb",
    4000035: "Bomber",
    1000047: "B.O.T.O's Shack",
    4000022: "Bowler",
    4000034: "Boxer Giant",
    1000040: "Builder Barracks",
    1000034: "Builder Hall",
    93000000: "Builder's Apprentice",
    1000015: "Builder's Hut",
    103000013: "Cake-A-Pult",
    102000039: "Cake-A-Pult HP",
    102000040: "Cake-A-Pult DPH",
    102000041: "Cake-A-Pult ED",
    4000037: "Cannon Cart",
    1000008: "Cannon",
    1000044: "Cannon",
    1000014: "Clan Castle",
    1000039: "Clock Tower",
    26000016: "Clone Spell",
    1000097: "Crafting Station",
    1000055: "Crusher",
    1000026: "Dark Barracks",
    1000023: "Dark Elixir Drill",
    1000024: "Dark Elixir Storage",
    1000029: "Dark Spell Factory",
    73000008: "Diggy",
    1000041: "Double Cannon",
    28000007: "Dragon Duke",
    4000065: "Dragon Rider",
    4000008: "Dragon",
    4000038: "Drop Ship",
    4000123: "Druid",
    1000031: "Eagle Artillery",
    26000010: "Earthquake Spell",
    4000059: "Electro Dragon",
    73000002: "Electro Owl",
    4000095: "Electro Titan",
    4000106: "Electrofire Wizard",
    1000002: "Elixir Collector",
    1000035: "Elixir Collector",
    1000003: "Elixir Storage",
    1000036: "Elixir Storage",
    1000050: "Firecrackers",
    1000089: "Firespitter",
    4000091: "Flame Flinger",
    26000005: "Freeze Spell",
    73000009: "Frosty",
    4000150: "Furnace",
    1000058: "Gem Mine",
    12000002: "Giant Bomb",
    1000057: "Giant Cannon",
    4000003: "Giant",
    12000020: "Giga Bomb",
    4000002: "Goblin",
    1000004: "Gold Mine",
    1000037: "Gold Mine",
    1000005: "Gold Storage",
    1000038: "Gold Storage",
    4000013: "Golem",
    28000002: "Grand Warden",
    73000017: "Greedy Raven",
    1000051: "Guard Post",
    26000011: "Haste Spell",
    4000082: "Headhunter",
    4000007: "Healer",
    1000082: "Healing Hut",
    26000001: "Healing Spell",
    1000093: "Helper Hut",
    1000071: "Hero Hall",
    103000012: "Hero Hunter",
    102000036: "Hero Hunter HP",
    102000037: "Hero Hunter DPS",
    102000038: "Hero Hunter PSL",
    1000019: "Hidden Tesla",
    1000043: "Hidden Tesla",
    4000070: "Hog Glider",
    4000011: "Hog Rider",
    103000011: "Hot Candle",
    103000033: "Hot Candle - HP",
    102000034: "Hot Candle - DPS",
    102000035: "Hot Candle - TSA",
    26000109: "Ice Block Spell",
    4000058: "Ice Golem",
    1000027: "Inferno Tower",
    26000035: "Invisibility Spell",
    26000003: "Jump Spell",
    93000001: "Lab Assistant",
    1000007: "Laboratory",
    73000000: "L.A.S.S.I",
    4000017: "Lava Hound",
    1000063: "Lava Launcher",
    26000000: "Lightning Spell",
    107000008: "Logger",
    4000087: "Log Launcher",
    107000000: "Longshot",
    12000014: "Mega Mine",
    1000052: "Mega Tesla",
    4000177: "Meteor Golem",
    73000001: "Mighty Yak",
    12000013: "Mine",
    4000024: "Miner",
    28000006: "Minion Prince",
    4000010: "Minion",
    1000077: "Monolith",
    1000013: "Mortar",
    1000084: "Multi-Archer Tower",
    1000079: "Multi-Gear Tower",
    1000045: "Multi Mortar",
    4000042: "Night Witch",
    1000078: "O.T.T.O's Outpost",
    26000070: "Overgrowth Spell",
    4000009: "P.E.K.K.A",
    1000068: "Pet House",
    73000004: "Phoenix",
    73000007: "Poison Lizard",
    26000009: "Poison Spell",
    4000036: "Power P.E.K.K.A",
    93000002: "Prospector",
    12000011: "Push Trap",
    26000002: "Rage Spell",
    4000031: "Raged Barbarian",
    26000053: "Recall Spell",
    1000049: "Reinforcement Camp",
    1000086: "Revenge Tower",
    26000098: "Revive Spell",
    1000085: "Ricochet Cannon",
    1000056: "Roaster",
    4000110: "Root Rider",
    28000004: "Royal Champion",
    4000109: "Ruin Witch",
    1000067: "Scattershot",
    12000006: "Seeking Air Mine",
    4000075: "Siege Barracks",
    4000188: "Sky Wagon",
    26000017: "Skeleton Spell",
    12000008: "Skeleton Trap",
    107000001: "Smasher",
    4000032: "Sneaky Archer",
    73000016: "Sneezy",
    1000020: "Spell Factory",
    1000072: "Spell Tower",
    73000010: "Spirit Fox",
    12000001: "Spring Trap",
    12000010: "Spring Trap",
    1000046: "Star Laboratory",
    4000062: "Stone Slammer",
    1000102: "Super Wizard Tower",
    4000132: "Thrower",
    12000016: "Tornado Trap",
    26000120: "Totem Spell",
    1000001: "Town Hall",
    4000135: "Troop Launcher",
    73000003: "Unicorn",
    4000012: "Valkyrie",
    4000004: "Wall Breaker",
    4000051: "Wall Wrecker",
    1000033: "Wall",
    4000015: "Witch",
    1000011: "Wizard Tower",
    4000006: "Wizard",
    1000059: "Workshop",
    1000081: "X-Bow",
    1000021: "X-Bow",
    4000053: "Yeti",
    1000106: "Squad Barracks",
    1000107: "Spiky Tower",
    1000108: "Firecracker Tower",
    26000153: "Heroic Spell",
    4000195: "Barch Squad",
    4000196: "Giant Wizard Squad",
    4000197: "Wall Breaker Squad",
    4000198: "Minion Squad",
    4000199: "Balloon Squad",
    4000200: "Golem Witch Squad",
    4000201: "Hog Rider Squad",
    4000202: "Miner Squad",
    4000203: "Healer Squad",
    4000204: "P.E.K.K.A Titan Squad",
    4000205: "Dragons Squad",
    4000206: "Baby Dragon Squad"
  };

  @override
  String getName(int id) {
    final String? found = names[id] ?? GameDataSync.lookupEn(id);
    if (found != null) return found;
    GameDataSync.checkMissingId(id);
    return "t.me/nightowleyes ($id)";
  }
}