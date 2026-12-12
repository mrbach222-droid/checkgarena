import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:garena_card_checker/core/garena_engine.dart';

void main() {
  test('buildCurlCmd and parseAuthInputEx round-trip cleanly', () {
    const ck = 'connect.sid=s%3Aabc.123; gmact={"app_id":100054}';
    const ua = 'Mozilla/5.0 Mobile Safari/537.36';
    final cmd = buildCurlCmd(
      ck,
      host: 'lienquan.hotro.garena.vn',
      userAgent: ua,
    );
    final parsed = parseAuthInputEx(cmd);
    expect(parsed.cookie, ck);
    expect(parsed.host, 'lienquan.hotro.garena.vn');
    expect(parsed.userAgent, ua);
  });

  test('filterInvalidPinLines selects missing, excess, and Excel E+15 PINs', () {
    final pairs = parseText([
      '886668921 6580396120517785',
      '886766637 7497983449541',
      '886718068 6.58039E+15',
      '886799999 123456789012345678',
      '886700001',
    ].join('\n'));
    final entries = {for (final p in pairs) p.serial: p.pin};
    final serials = pairs.map((p) => p.serial).toList();
    final bad = filterInvalidPinLines(serials, entries, expectedLen: 16);
    expect(bad, [
      '886766637 7497983449541',
      '886718068 6.58039E+15',
      '886799999 123456789012345678',
    ]);
  });

  test('AccountPool rotates across accounts on 100-turn limit and imports PC JSON', () async {
    final td = await Directory.systemTemp.createTemp('garena_mob_test_');
    try {
      final cache = ResultCache('${td.path}/cache.json');
      final pool = AccountPool(filePath: '${td.path}/accounts.json', cache: cache);

      pool.addOrUpdate(AuthSession(cookie: 'c=1', uid: '101', userName: 'TK1'));
      pool.addOrUpdate(AuthSession(cookie: 'c=2', uid: '102', userName: 'TK2'));
      expect(pool.active?.userName, 'TK1');

      final rot = pool.reportLimitOrExpiry(pool.active!, statusLimit, {});
      expect(rot.didSwitch, true);
      expect(rot.nextSession?.userName, 'TK2');
      expect(pool.active?.userName, 'TK2');

      // Export & re-import PC-compatible garena_accounts.json
      final jsonStr = pool.exportToJsonString();
      final blocks = parseMultipleAuthInputs(jsonStr);
      expect(blocks.length, 2);
    } finally {
      await td.delete(recursive: true);
    }
  });
}
