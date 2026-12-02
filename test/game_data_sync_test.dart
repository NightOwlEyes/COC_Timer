import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:coctimer/utils/game_data.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    GameDataSync.resetForTesting();
  });

  test('parseMappingTxt and parseGameDataDart parse local files including new Squad IDs', () {
    final mappingText = File('Dictionary/Mapping.txt').readAsStringSync();
    final parsedMap = GameDataSync.parseMappingTxt(mappingText);
    expect(parsedMap.vi[4000196], 'Tiểu đội Pháp sư Khổng nhân');
    expect(parsedMap.en[4000196], 'Giant Wizard Squad');
    expect(parsedMap.vi[4000206], 'Tiểu đội Tiểu long');
    expect(parsedMap.en[4000206], 'Baby Dragon Squad');

    final dartText = File('lib/utils/game_data.dart').readAsStringSync();
    final parsedDart = GameDataSync.parseGameDataDart(dartText);
    expect(parsedDart.vi[4000204], 'Tiểu đội P.E.K.K.A phóng điện');
    expect(parsedDart.en[4000204], 'P.E.K.K.A Titan Squad');
  });

  test('checkMissingId saves remote mapping when found and suppresses repeated calls when not found', () async {
    int fetchCalls = 0;
    GameDataSync.debugFetcher = (url) async {
      fetchCalls++;
      return '''
{
  "en": { 4009999: "Future Squad" },
  "vi": { 4009999: "Tiểu đội Tương lai" }
}
''';
    };

    // 1. Unknown ID NOT present in remote -> fetched once (Mapping.txt + game_data.dart = 2 calls), then cooled down.
    const vi = GameDataVi();
    expect(vi.getName(9999999), 't.me/nightowleyes (9999999)');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final callsAfterFirstMiss = fetchCalls;
    expect(callsAfterFirstMiss, 2);

    // Calling again repeatedly must NOT trigger new HTTP calls.
    for (int i = 0; i < 5; i++) {
      expect(vi.getName(9999999), 't.me/nightowleyes (9999999)');
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(fetchCalls, callsAfterFirstMiss);

    // 2. Unknown ID PRESENT in remote -> fetches Mapping.txt once, caches & resolves immediately on next lookup.
    expect(vi.getName(4009999), 't.me/nightowleyes (4009999)');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(vi.getName(4009999), 'Tiểu đội Tương lai');
    expect(const GameDataEn().getName(4009999), 'Future Squad');
  });
}
