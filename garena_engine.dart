import 'dart:async';
import 'dart:convert';
import 'dart:io';

const String appName = 'Garena Card Checker v2.4';
const String defaultApiUrl = 'https://hotro.garena.vn/graphql';
const String defaultLoginSite = 'https://lienquan.hotro.garena.vn';
const String directGarenaLoginUrl =
    'https://lienquan.hotro.garena.vn/auth/garena/login?appId=100054&platform=1';

const Map<String, String?> subdomainTeams = {
  'lienquan.hotro.garena.vn': 'AOV',
  'ff.hotro.garena.vn': 'FF',
  'fconline.hotro.garena.vn': 'FCO',
  'deltaforce.hotro.garena.vn': 'DF',
  'fcmobile-beta.hotro.garena.vn': 'FCM',
  'caithe.hotro.garena.vn': '3KD',
  'hotro.garena.vn': null,
};

const String chatMutation =
    'mutation chat(\$input: ChatInput!) { chat(input: \$input) { id code content categoryId conversationId } }';
const String meQuery =
    'query me { me { id userId name canUseChat uid region } }';
const String defaultUserAgent =
    'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36';

const String statusUsed = 'Đã dùng';
const String statusUnused = 'Chưa dùng';
const String statusUnknown = 'Không xác định';
const String statusError = 'Lỗi';
const String statusLimit = 'Hết lượt hôm nay';
const String statusAuthExpired = 'Hết phiên ĐN';
const String statusNotChecked = 'Chưa kiểm tra';
const String statusPending = 'Đang chờ...';
const String statusChecking = 'Đang kiểm tra...';

const int defaultPinLen = 16;
const String pinSciMarker = '__EXCEL_SCI__';

const List<String> limitMarkers = [
  'max_chat',
  'per_day',
  'per_ip',
  'per_user',
  'rate limit',
  'too many',
];
const List<String> authErrMarkers = ['unauthorized', 'unauthenticated'];

String vnTodayStr() {
  final nowVn = DateTime.now().toUtc().add(const Duration(hours: 7));
  final y = nowVn.year.toString().padLeft(4, '0');
  final m = nowVn.month.toString().padLeft(2, '0');
  final d = nowVn.day.toString().padLeft(2, '0');
  return '$y-$m-$d';
}

String nowTimestampStr() {
  final dt = DateTime.now();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(dt.hour)}:${two(dt.minute)}:${two(dt.second)} '
      '${two(dt.day)}/${two(dt.month)}/${dt.year}';
}

String createdAtToVnDate(dynamic val) {
  if (val == null) return '';
  final s = val.toString().trim();
  if (s.isEmpty) return '';
  try {
    if (val is num || RegExp(r'^\d+$').hasMatch(s)) {
      double ts = double.parse(s);
      if (ts > 1e12) ts /= 1000.0;
      final dt = DateTime.fromMillisecondsSinceEpoch(
        (ts * 1000).round(),
        isUtc: true,
      ).add(const Duration(hours: 7));
      return '${dt.year.toString().padLeft(4, '0')}-'
          '${dt.month.toString().padLeft(2, '0')}-'
          '${dt.day.toString().padLeft(2, '0')}';
    }
    final dt = DateTime.parse(s).toUtc().add(const Duration(hours: 7));
    return '${dt.year.toString().padLeft(4, '0')}-'
        '${dt.month.toString().padLeft(2, '0')}-'
        '${dt.day.toString().padLeft(2, '0')}';
  } catch (_) {
    return s.length >= 10 ? s.substring(0, 10) : s;
  }
}

String buildCurlCmd(
  String cookie, {
  String host = 'lienquan.hotro.garena.vn',
  String? userAgent,
}) {
  final cleanHost =
      (host.trim().isEmpty ? 'lienquan.hotro.garena.vn' : host.trim())
          .toLowerCase();
  final ua = ((userAgent == null || userAgent.trim().isEmpty)
          ? defaultUserAgent
          : userAgent)
      .replaceAll(RegExp(r'[\r\n"]+'), ' ')
      .trim();
  final ck = cookie
      .replaceAll(RegExp(r'[\r\n]+'), ' ')
      .trim()
      .replaceAll('"', r'\"');
  final qEsc = meQuery.replaceAll('"', r'\"');
  return 'curl "https://$cleanHost/graphql" '
      '-H "accept: application/json" '
      '-H "content-type: application/json" '
      '-H "origin: https://$cleanHost" '
      '-H "referer: https://$cleanHost/" '
      '-H "user-agent: $ua" '
      '-H "cookie: $ck" '
      '--data-raw "{\\"query\\":\\"$qEsc\\"}"';
}

class AuthSession {
  String cookie;
  String host;
  String? team;
  String userName;
  String uid;
  String userAgent;
  String curlCmd;
  String conversationId;
  int dailyLimit;
  int serverUsedToday;
  String exhaustedDate;
  bool expired;

  AuthSession({
    required this.cookie,
    this.host = 'lienquan.hotro.garena.vn',
    String? team,
    this.userName = '',
    this.uid = '',
    this.userAgent = '',
    this.curlCmd = '',
    this.conversationId = '',
    this.dailyLimit = 100,
    this.serverUsedToday = 0,
    this.exhaustedDate = '',
    this.expired = false,
  }) : team = team ??
            (subdomainTeams.containsKey(host) ? subdomainTeams[host] : 'AOV');

  String get accountKey =>
      'uid:${uid.isNotEmpty ? uid : (userName.isNotEmpty ? userName : host)}';

  String get displayName =>
      userName.isNotEmpty ? userName : (uid.isNotEmpty ? uid : host);

  String get origin => 'https://$host';
  String get apiUrl => 'https://$host/graphql';

  Map<String, String> headers() => {
        'Content-Type': 'application/json',
        'Accept': 'application/json',
        'Origin': origin,
        'Referer': '$origin/',
        'User-Agent': userAgent.isNotEmpty ? userAgent : defaultUserAgent,
        'Cookie': cookie,
      };

  String ensureCurlCmd() {
    if (curlCmd.trim().isEmpty) {
      curlCmd = buildCurlCmd(cookie, host: host, userAgent: userAgent);
    }
    return curlCmd;
  }

  bool isExhaustedToday() =>
      exhaustedDate.isNotEmpty && exhaustedDate == vnTodayStr();

  bool isAvailable() => !expired && !isExhaustedToday();

  int usedToday(ResultCache? cache) {
    final limit = dailyLimit < 1 ? 100 : dailyLimit;
    final localCnt = cache?.todayCount(accountKey) ?? 0;
    final used = serverUsedToday > localCnt ? serverUsedToday : localCnt;
    if (isExhaustedToday()) {
      return used > limit ? used : limit;
    }
    return used;
  }

  int remainingToday(ResultCache? cache) {
    if (isExhaustedToday() || expired) return 0;
    final limit = dailyLimit < 1 ? 100 : dailyLimit;
    final rem = limit - usedToday(cache);
    return rem < 0 ? 0 : rem;
  }

  Map<String, dynamic> toDict() => {
        'cookie': cookie,
        'host': host,
        'team': team,
        'user_name': userName,
        'uid': uid,
        'user_agent': userAgent,
        'curl_cmd': ensureCurlCmd(),
        'daily_limit': dailyLimit < 1 ? 100 : dailyLimit,
        'server_used_today': serverUsedToday < 0 ? 0 : serverUsedToday,
        'exhausted_date': exhaustedDate,
        'expired': expired,
      };

  static AuthSession? fromDict(dynamic raw) {
    if (raw is! Map) return null;
    final ck = (raw['cookie'] ?? '').toString().trim();
    if (ck.isEmpty) return null;
    final host =
        (raw['host'] ?? 'lienquan.hotro.garena.vn').toString().trim();
    final sess = AuthSession(
      cookie: ck,
      host: host.isEmpty ? 'lienquan.hotro.garena.vn' : host,
      team: raw.containsKey('team')
          ? raw['team']?.toString()
          : subdomainTeams[host],
      userName: (raw['user_name'] ?? '').toString(),
      uid: (raw['uid'] ?? '').toString(),
      userAgent: (raw['user_agent'] ?? '').toString(),
      curlCmd: (raw['curl_cmd'] ?? '').toString(),
      dailyLimit: int.tryParse('${raw['daily_limit'] ?? 100}') ?? 100,
      serverUsedToday:
          int.tryParse('${raw['server_used_today'] ?? 0}') ?? 0,
      exhaustedDate: (raw['exhausted_date'] ?? '').toString(),
      expired: raw['expired'] == true,
    );
    if (sess.exhaustedDate.isNotEmpty && sess.exhaustedDate != vnTodayStr()) {
      sess.exhaustedDate = '';
      sess.serverUsedToday = 0;
    }
    sess.ensureCurlCmd();
    return sess;
  }
}

class ParsedAuthInput {
  final String? cookie;
  final String? host;
  final String? userAgent;
  const ParsedAuthInput({this.cookie, this.host, this.userAgent});
}

String? _unescapeQuotedMatch(RegExpMatch m) {
  final g1 = m.group(1);
  if (g1 != null) {
    return g1.replaceAll(r"\'", "'").replaceAll(r'\\', r'\');
  }
  final g2 = m.group(2);
  if (g2 != null) return g2;
  final g3 = m.group(3);
  if (g3 != null) {
    return g3.replaceAll(r'\"', '"').replaceAll(r'\\', r'\');
  }
  return null;
}

ParsedAuthInput parseAuthInputEx(String rawText) {
  String t = rawText.trim();
  if (t.isEmpty) return const ParsedAuthInput();

  if (t.contains('^"') ||
      t.contains("^'") ||
      t.contains('^\n') ||
      t.contains('^\r\n') ||
      t.contains('^&') ||
      t.contains('^{')) {
    t = t.replaceAll(RegExp(r'\^\r?\n\s*'), ' ');
    t = t.replaceAll('^^', '\x00');
    t = t.replaceAllMapped(RegExp(r'\^(.)'), (m) => m.group(1) ?? '');
    t = t.replaceAll('\x00', '^');
  }
  t = t.replaceAll(RegExp(r'\\\r?\n\s*'), ' ');

  final hm = RegExp(
    r'https?://((?:[a-z0-9-]+\.)?hotro\.garena\.vn)\b',
    caseSensitive: false,
  ).firstMatch(t);
  final host = hm?.group(1)?.toLowerCase();

  String? userAgent;
  final uam = RegExp(
    r'''(?:-H|--header)\s+(?:\$'user-agent:\s*((?:\\.|[^'])*)'|'user-agent:\s*([^']*)'|"user-agent:\s*((?:\\.|[^"])*)")''',
    caseSensitive: false,
  ).firstMatch(t);
  if (uam != null) {
    final ua = (_unescapeQuotedMatch(uam) ?? '').trim();
    if (ua.isNotEmpty) userAgent = ua;
  }
  if (userAgent == null) {
    final uam2 = RegExp(
      r'''(?:^|\s)(?:-A|--user-agent)\s+(?:\$'((?:\\.|[^'])*)'|'([^']*)'|"((?:\\.|[^"])*)")''',
    ).firstMatch(t);
    if (uam2 != null) {
      final ua = (_unescapeQuotedMatch(uam2) ?? '').trim();
      if (ua.isNotEmpty) userAgent = ua;
    }
  }

  String? cookie;
  final psMatches = RegExp(
    r'System\.Net\.Cookie\(\s*"([^"]+)"\s*,\s*"([^"]*)"',
  ).allMatches(t);
  if (psMatches.isNotEmpty) {
    cookie = psMatches.map((m) => '${m.group(1)}=${m.group(2)}').join('; ');
  }

  if (cookie == null) {
    final m = RegExp(
      r'''(?:^|\s)(?:-b|--cookie)\s+(?:\$'((?:\\.|[^'])*)'|'([^']*)'|"((?:\\.|[^"])*)")''',
    ).firstMatch(t);
    if (m != null) cookie = _unescapeQuotedMatch(m);
  }

  if (cookie == null) {
    final m = RegExp(
      r'''(?:-H|--header)\s+(?:\$'cookie:\s*((?:\\.|[^'])*)'|'cookie:\s*([^']*)'|"cookie:\s*((?:\\.|[^"])*)")''',
      caseSensitive: false,
    ).firstMatch(t);
    if (m != null) cookie = _unescapeQuotedMatch(m);
  }

  if (cookie == null) {
    final m = RegExp(
      r'"cookie"\s*:\s*"((?:\\.|[^"])+)"',
      caseSensitive: false,
    ).firstMatch(t);
    if (m != null) cookie = m.group(1)?.replaceAll(r'\"', '"');
  }

  if (cookie == null &&
      !RegExp(
        r'^\s*(?:curl|fetch|Invoke-WebRequest|\{)',
        caseSensitive: false,
      ).hasMatch(t)) {
    final firstLine = t
        .split(RegExp(r'\r?\n'))
        .map((e) => e.trim())
        .firstWhere((e) => e.isNotEmpty, orElse: () => '');
    final cleaned = firstLine
        .replaceFirst(RegExp(r'^cookie\s*:\s*', caseSensitive: false), '')
        .trim();
    if (cleaned.contains('=') && !cleaned.split('=').first.contains(' ')) {
      cookie = cleaned;
    }
  }

  if (cookie == null || cookie.trim().isEmpty) {
    return ParsedAuthInput(cookie: null, host: host, userAgent: userAgent);
  }
  final normCookie = cookie.replaceAll(RegExp(r'[\r\n]+'), ' ').trim();
  return ParsedAuthInput(
    cookie: normCookie.isEmpty ? null : normCookie,
    host: host,
    userAgent: userAgent,
  );
}

List<String> parseMultipleAuthInputs(String rawText) {
  final t = rawText.trim();
  if (t.isEmpty) return [];

  // Hỗ trợ dán nguyên nội dung file garena_accounts.json từ PC sang điện thoại!
  if (t.startsWith('{') || t.startsWith('[')) {
    try {
      final decoded = jsonDecode(t);
      final List<dynamic>? accList = decoded is List
          ? decoded
          : (decoded is Map && decoded['accounts'] is List
              ? decoded['accounts'] as List<dynamic>
              : null);
      if (accList != null && accList.isNotEmpty) {
        final out = <String>[];
        for (final item in accList) {
          final sess = AuthSession.fromDict(item);
          if (sess != null) out.add(sess.ensureCurlCmd());
        }
        if (out.isNotEmpty) return out;
      }
    } catch (_) {}
  }

  final cmdStarts = RegExp(
    r'(?:^|\n)\s*(?=curl(?:\.exe)?\s|fetch\s*\(|\$session\s*=|Invoke-WebRequest\b)',
    caseSensitive: false,
  ).allMatches(t).toList();

  if (cmdStarts.length >= 2) {
    final blocks = <String>[];
    for (int i = 0; i < cmdStarts.length; i++) {
      final start = cmdStarts[i].start;
      final end =
          (i + 1 < cmdStarts.length) ? cmdStarts[i + 1].start : t.length;
      final b = t.substring(start, end).trim();
      if (b.isNotEmpty) blocks.add(b);
    }
    return blocks;
  }
  if (cmdStarts.length == 1) return [t];

  final lines = t
      .split(RegExp(r'\r?\n'))
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty)
      .toList();
  if (lines.length >= 2 &&
      lines.every((ln) => parseAuthInputEx(ln).cookie != null)) {
    return lines;
  }
  return [t];
}

// ---------------------------------------------------------------------------
// Phân tích Seri & Mã thẻ (PIN không bao giờ gửi lên mạng)
// ---------------------------------------------------------------------------
final RegExp _sciRe = RegExp(r'^\d[.,]\d+\s*E\+?\d+$', caseSensitive: false);
final RegExp _sciAnyRe = RegExp(r'\d[.,]\d+\s*E\+?\d+', caseSensitive: false);

bool isSciPin(String pin) {
  if (pin.isEmpty) return false;
  return pin == pinSciMarker || _sciRe.hasMatch(pin.trim());
}

class CardPair {
  final String serial;
  final String pin;
  const CardPair(this.serial, this.pin);
}

CardPair? parseLine(String? rawLine) {
  final line = (rawLine ?? '').trim();
  if (line.isEmpty) return null;
  final hasSci = _sciAnyRe.hasMatch(line);
  final tokens = line.split(hasSci ? RegExp(r'[\s|;]+') : RegExp(r'[\s|;,]+'));
  String? serial;
  String? pin;
  for (final tok in tokens) {
    if (tok.isEmpty) continue;
    if (_sciRe.hasMatch(tok)) {
      if (serial != null && pin == null) {
        pin = tok.replaceAll(RegExp(r'\s+'), '');
        break;
      }
      continue;
    }
    final digits = tok.replaceAll(RegExp(r'\D'), '');
    if (digits.isEmpty) continue;
    if (serial == null) {
      if (digits.length >= 6) serial = digits;
    } else {
      pin = digits;
      break;
    }
  }
  if (serial == null) return null;
  String finalSerial = serial;
  String finalPin = pin ?? '';
  if (finalPin.isNotEmpty &&
      !isSciPin(finalPin) &&
      finalSerial.length >= 13 &&
      finalPin.length < 13) {
    final tmp = finalSerial;
    finalSerial = finalPin;
    finalPin = tmp;
  }
  return CardPair(finalSerial, finalPin);
}

List<CardPair> parseText(String text) {
  final out = <CardPair>[];
  final idxMap = <String, int>{};
  for (final line in text.split(RegExp(r'\r?\n'))) {
    final p = parseLine(line);
    if (p == null) continue;
    if (!idxMap.containsKey(p.serial)) {
      idxMap[p.serial] = out.length;
      out.add(p);
    } else if (p.pin.isNotEmpty && out[idxMap[p.serial]!].pin.isEmpty) {
      out[idxMap[p.serial]!] = p;
    }
  }
  return out;
}

class PinCheck {
  final bool? ok; // true / false / null (chưa nhập mã thẻ)
  final String detail;
  final String suggestion;
  const PinCheck(this.ok, this.detail, [this.suggestion = '']);
}

PinCheck analyzePin(String pin, [int expectedLen = defaultPinLen]) {
  if (isSciPin(pin)) {
    final disp = pin == pinSciMarker ? '6.58E+15' : pin;
    return PinCheck(
      false,
      'Excel đã đổi mã thẻ sang dạng $disp, các số cuối đã mất – phải lấy lại mã gốc',
    );
  }
  if (pin.isEmpty) return const PinCheck(null, 'Chưa nhập mã thẻ');
  final n = pin.length;
  if (n == expectedLen) {
    return PinCheck(true, 'Mã thẻ đủ $expectedLen số');
  }
  if (n < expectedLen) {
    final miss = expectedLen - n;
    return PinCheck(
      false,
      'Mã thẻ thiếu $miss số',
      pin.padLeft(expectedLen, '0'),
    );
  }
  return PinCheck(false, 'Mã thẻ thừa ${n - expectedLen} số');
}

String formatRawPin(String pin) {
  if (pin == pinSciMarker) return '#Excel_E+';
  return pin;
}

String formatDisplayPin(String pin) {
  if (pin == pinSciMarker) return '#Excel E+ (hỏng)';
  if (isSciPin(pin)) return '#Excel $pin (hỏng)';
  return pin;
}

List<String> filterInvalidPinLines(
  Iterable<String> serials,
  Map<String, String> entries, {
  int expectedLen = defaultPinLen,
}) {
  final lines = <String>[];
  for (final s in serials) {
    final pin = entries[s] ?? '';
    if (analyzePin(pin, expectedLen).ok == false) {
      lines.add('$s ${formatRawPin(pin)}'.trim());
    }
  }
  return lines;
}

String buildNote(String status, PinCheck pc) {
  if (status == statusUsed) return '';
  if (pc.ok == true) return '✔ ${pc.detail}';
  if (pc.ok == null) return pc.detail;
  var note = '⚠ Mã thẻ sai hoặc thiếu, kiểm tra lại (${pc.detail}';
  if (pc.suggestion.isNotEmpty) {
    note += '; nếu mất số 0 đầu thì mã đúng là: ${pc.suggestion}';
  }
  return '$note)';
}

// ---------------------------------------------------------------------------
// Gọi GraphQL Garena AI qua dart:io HttpClient (gửi Cookie gốc không vướng CORS)
// ---------------------------------------------------------------------------
class CheckResult {
  final String serial;
  String status;
  String usedTime;
  String raw;
  String checkedAt;

  CheckResult({
    required this.serial,
    this.status = statusUnknown,
    this.usedTime = '',
    this.raw = '',
    String? checkedAt,
  }) : checkedAt = checkedAt ?? nowTimestampStr();
}

CheckResult parseReply(String serial, String content) {
  final res = CheckResult(serial: serial, raw: content.trim());
  final m = RegExp(
    r'Tình trạng sử dụng\s*:\s*([^\n<]+)',
    caseSensitive: false,
  ).firstMatch(res.raw);
  if (m != null) {
    final state = (m.group(1) ?? '').trim().replaceAll(RegExp(r'\.+$'), '');
    final low = state.toLowerCase();
    if (low.contains('chưa')) {
      res.status = statusUnused;
    } else if (low.contains('đã')) {
      res.status = statusUsed;
    } else {
      res.status = state;
    }
  }
  final t = RegExp(
    r'Thời gian sử dụng\s*:\s*([^\n<]+)',
    caseSensitive: false,
  ).firstMatch(res.raw);
  if (t != null) {
    res.usedTime = (t.group(1) ?? '').trim();
  }
  return res;
}

bool _isLimitMsg(String msg) {
  final low = msg.toLowerCase();
  return limitMarkers.any((k) => low.contains(k));
}

bool _isAuthErrMsg(String msg) {
  final low = msg.toLowerCase();
  return authErrMarkers.any((k) => low.contains(k));
}

class _HttpJsonResp {
  final int statusCode;
  final String bodyText;
  final Map<String, dynamic>? json;
  const _HttpJsonResp(this.statusCode, this.bodyText, this.json);
}

Future<_HttpJsonResp> _postJson(
  String url,
  Map<String, dynamic> payload,
  Map<String, String> headers, {
  Duration timeout = const Duration(seconds: 20),
}) async {
  final client = HttpClient()..connectionTimeout = timeout;
  try {
    final req = await client.postUrl(Uri.parse(url)).timeout(timeout);
    headers.forEach((k, v) {
      req.headers.set(k, v, preserveHeaderCase: true);
    });
    final bytes = utf8.encode(jsonEncode(payload));
    req.contentLength = bytes.length;
    req.add(bytes);
    final resp = await req.close().timeout(timeout);
    final text = await resp.transform(utf8.decoder).join().timeout(timeout);
    Map<String, dynamic>? parsed;
    try {
      final d = jsonDecode(text);
      if (d is Map<String, dynamic>) parsed = d;
    } catch (_) {}
    return _HttpJsonResp(resp.statusCode, text, parsed);
  } finally {
    client.close(force: true);
  }
}

Future<AuthSession> fetchSessionQuota(
  AuthSession sess, {
  Duration timeout = const Duration(seconds: 10),
}) async {
  const q =
      'query quotaInfo(\$team: ArgGetDataByTeamInput!, \$hist: GetChatHistoryArgs!) {'
      ' findParamAllPublic(input: \$team) { name value }'
      ' getChatHistory(input: \$hist) { totalCount records { conversation { id createdAt } } }'
      ' }';
  final today = vnTodayStr();
  final usedIds = <String>{};
  try {
    for (final offset in [0, 50]) {
      final resp = await _postJson(
        sess.apiUrl,
        {
          'query': q,
          'variables': {
            'team': {'team': sess.team},
            'hist': {'offset': offset, 'limit': 50},
          },
        },
        sess.headers(),
        timeout: timeout,
      );
      final data = resp.json?['data'];
      if (data is! Map) break;
      if (offset == 0 && data['findParamAllPublic'] is List) {
        for (final p in (data['findParamAllPublic'] as List)) {
          if (p is Map && p['name'] == 'CAN_USE_CHAT') {
            final v = int.tryParse('${p['value'] ?? ''}');
            if (v != null && v > 0) sess.dailyLimit = v;
          }
        }
      }
      final hist = data['getChatHistory'];
      if (hist is! Map) break;
      final records = (hist['records'] is List)
          ? (hist['records'] as List)
          : const <dynamic>[];
      bool sawToday = false;
      for (final rec in records) {
        if (rec is! Map) continue;
        final conv = (rec['conversation'] is List)
            ? (rec['conversation'] as List)
            : const <dynamic>[];
        for (final msg in conv) {
          if (msg is Map && createdAtToVnDate(msg['createdAt']) == today) {
            sawToday = true;
            usedIds.add((msg['id'] ?? '${offset}_${usedIds.length}').toString());
          }
        }
      }
      final total = int.tryParse('${hist['totalCount'] ?? 0}') ?? 0;
      if (records.isEmpty || !sawToday || offset + 50 >= total) break;
    }
    sess.serverUsedToday = usedIds.length;
  } catch (_) {}
  return sess;
}

class VerifyOutcome {
  final bool ok;
  final AuthSession? session;
  final String error;
  const VerifyOutcome.success(this.session)
      : ok = true,
        error = '';
  const VerifyOutcome.failure(this.error)
      : ok = false,
        session = null;
}

Future<VerifyOutcome> verifyCookieOnHost(
  String cookie, {
  String host = 'lienquan.hotro.garena.vn',
  String userAgent = '',
  Duration timeout = const Duration(seconds: 12),
}) async {
  final sess = AuthSession(
    cookie: cookie,
    host: host,
    team: subdomainTeams[host],
    userAgent: userAgent,
  );
  try {
    final resp = await _postJson(
      sess.apiUrl,
      {'query': meQuery},
      sess.headers(),
      timeout: timeout,
    );
    if (resp.statusCode >= 400 && resp.json == null) {
      return VerifyOutcome.failure('HTTP ${resp.statusCode}');
    }
    final body = resp.json ?? const <String, dynamic>{};
    final me = (body['data'] is Map) ? body['data']['me'] : null;
    if (me is Map && me['id'] != null) {
      sess.userName =
          (me['name'] ?? me['uid'] ?? me['id']).toString();
      sess.uid = (me['uid'] ?? me['userId'] ?? '').toString();
      sess.expired = false;
      sess.ensureCurlCmd();
      await fetchSessionQuota(sess, timeout: const Duration(seconds: 8));
      return VerifyOutcome.success(sess);
    }
    if (body['errors'] is List) {
      final errs = (body['errors'] as List)
          .map((e) => e is Map ? (e['message'] ?? '').toString() : '$e')
          .join('; ');
      return VerifyOutcome.failure(errs.isEmpty ? 'Unauthorized' : errs);
    }
  } catch (e) {
    return VerifyOutcome.failure(e.toString());
  }
  return const VerifyOutcome.failure('Unauthorized');
}

Future<VerifyOutcome> verifySession(
  String rawText, {
  Duration timeout = const Duration(seconds: 14),
}) async {
  final parsed = parseAuthInputEx(rawText);
  final cookie = parsed.cookie;
  if (cookie == null || cookie.isEmpty) {
    return const VerifyOutcome.failure(
      'Không tìm thấy Cookie trong nội dung cURL / JSON.\n'
      'Hãy dùng nút "🔑 Đăng nhập Garena" hoặc dán lệnh Copy as cURL (cmd) / file garena_accounts.json.',
    );
  }
  final gameHosts =
      subdomainTeams.keys.where((h) => h != 'hotro.garena.vn').toList();
  final candidates = <String>[];
  if (parsed.host != null && gameHosts.contains(parsed.host)) {
    candidates.add(parsed.host!);
    candidates.addAll(gameHosts.where((h) => h != parsed.host));
  } else {
    candidates.addAll(gameHosts);
    if (parsed.host == 'hotro.garena.vn') candidates.add('hotro.garena.vn');
  }

  String lastErr = 'Unauthorized';
  for (final h in candidates) {
    final res = await verifyCookieOnHost(
      cookie,
      host: h,
      userAgent: parsed.userAgent ?? '',
      timeout: timeout,
    );
    if (res.ok && res.session != null) {
      res.session!.curlCmd = buildCurlCmd(
        cookie,
        host: h,
        userAgent: parsed.userAgent,
      );
      return res;
    }
    lastErr = res.error;
  }
  return VerifyOutcome.failure(
    'Phiên đăng nhập chưa hợp lệ hoặc đã hết hạn ($lastErr).',
  );
}

Future<CheckResult> checkSerial(
  String serial, {
  AuthSession? auth,
  int retries = 1,
  Duration retryWait = const Duration(seconds: 3),
  bool Function()? isStopped,
  void Function()? onRequest,
}) async {
  final apiUrl = auth?.apiUrl ?? defaultApiUrl;
  final headers = auth?.headers() ??
      const {
        'Content-Type': 'application/json',
        'Accept': 'application/json',
        'Origin': 'https://hotro.garena.vn',
        'Referer': 'https://hotro.garena.vn/',
        'User-Agent': defaultUserAgent,
      };
  final payload = {
    'query': chatMutation,
    'variables': {
      'input': {
        'content':
            'Tôi cần hỗ trợ về việc kiểm tra mã thẻ Garena đã sử dụng hay chưa, '
            'cụ thể là tôi muốn biết mã thẻ $serial đã được sử dụng hay chưa.',
        'conversationId': auth?.conversationId ?? '',
        'team': auth?.team,
      },
    },
  };

  String lastErr = '';
  for (int attempt = 0; attempt <= retries; attempt++) {
    if (isStopped != null && isStopped()) {
      return CheckResult(
        serial: serial,
        status: statusNotChecked,
        raw: 'Đã dừng',
      );
    }
    try {
      onRequest?.call();
      final resp = await _postJson(
        apiUrl,
        payload,
        headers,
        timeout: const Duration(seconds: 45),
      );
      if (resp.statusCode == 429 || _isLimitMsg(resp.bodyText)) {
        return CheckResult(
          serial: serial,
          status: statusLimit,
          raw: 'HTTP ${resp.statusCode} ${resp.bodyText}'.trim(),
        );
      }
      if (auth != null &&
          (resp.statusCode == 401 || _isAuthErrMsg(resp.bodyText))) {
        return CheckResult(
          serial: serial,
          status: statusAuthExpired,
          raw: 'HTTP ${resp.statusCode} Unauthorized',
        );
      }
      final body = resp.json;
      if (body != null) {
        if (body['errors'] is List && (body['errors'] as List).isNotEmpty) {
          lastErr = (body['errors'] as List)
              .map((e) => e is Map ? (e['message'] ?? '').toString() : '$e')
              .join('; ');
          if (_isLimitMsg(lastErr)) {
            return CheckResult(
              serial: serial,
              status: statusLimit,
              raw: lastErr,
            );
          }
          if (auth != null && _isAuthErrMsg(lastErr)) {
            return CheckResult(
              serial: serial,
              status: statusAuthExpired,
              raw: lastErr,
            );
          }
        } else {
          final chat = (body['data'] is Map) ? body['data']['chat'] : null;
          if (chat is Map) {
            final cid = (chat['conversationId'] ?? '').toString();
            if (auth != null && cid.isNotEmpty && auth.conversationId.isEmpty) {
              auth.conversationId = cid;
            }
            final content = (chat['content'] ?? '').toString();
            if (content.isNotEmpty) {
              return parseReply(serial, content);
            }
          }
          lastErr = 'Garena AI không trả lời';
        }
      } else {
        lastErr = 'HTTP ${resp.statusCode}';
      }
    } catch (e) {
      lastErr = e.toString();
    }
    if (attempt < retries) {
      await Future<void>.delayed(retryWait * (attempt + 1));
    }
  }
  return CheckResult(serial: serial, status: statusError, raw: lastErr);
}

// ---------------------------------------------------------------------------
// Lưu trữ Cache & Danh sách nhiều Tài khoản (tương thích 100% file JSON trên PC)
// ---------------------------------------------------------------------------
class ResultCache {
  final String filePath;
  Map<String, Map<String, dynamic>> results = {};
  Map<String, Map<String, int>> usage = {};

  ResultCache(this.filePath);

  Future<void> load() async {
    try {
      final f = File(filePath);
      if (!await f.exists()) return;
      final d = jsonDecode(await f.readAsString());
      if (d is! Map) return;
      if (d['results'] is Map) {
        (d['results'] as Map).forEach((k, v) {
          if (v is Map) {
            results[k.toString()] = Map<String, dynamic>.from(v);
          }
        });
      }
      if (d['usage'] is Map) {
        (d['usage'] as Map).forEach((day, val) {
          if (val is int) {
            usage[day.toString()] = {'guest': val};
          } else if (val is Map) {
            final m = <String, int>{};
            val.forEach((uk, uv) {
              m[uk.toString()] = int.tryParse('$uv') ?? 0;
            });
            usage[day.toString()] = m;
          }
        });
      }
    } catch (_) {}
  }

  Future<void> _save() async {
    try {
      final tmp = File('$filePath.tmp');
      await tmp.writeAsString(
        const JsonEncoder.withIndent(' ').convert({
          'results': results,
          'usage': usage,
        }),
      );
      await tmp.rename(filePath);
    } catch (_) {}
  }

  Map<String, dynamic>? getUsed(String serial) {
    final r = results[serial];
    if (r != null && r['status'] == statusUsed) return r;
    return null;
  }

  void put(CheckResult res) {
    if (res.status != statusUsed && res.status != statusUnused) return;
    results[res.serial] = {
      'status': res.status,
      'used_time': res.usedTime,
      'raw': res.raw,
      'checked_at': res.checkedAt,
    };
    unawaited(_save());
  }

  Map<String, int> _todayMap() {
    final today = vnTodayStr();
    final cur = usage[today] ?? <String, int>{};
    usage = {today: cur};
    return cur;
  }

  void countRequest([String key = 'guest']) {
    final m = _todayMap();
    m[key] = (m[key] ?? 0) + 1;
    unawaited(_save());
  }

  void syncUsage(String key, int serverUsed) {
    final m = _todayMap();
    final cur = m[key] ?? 0;
    if (serverUsed > cur) {
      m[key] = serverUsed;
      unawaited(_save());
    }
  }

  void setUsage(String key, int val) {
    final m = _todayMap();
    final cur = m[key] ?? 0;
    m[key] = val > cur ? val : cur;
    unawaited(_save());
  }

  int todayCount([String? key]) {
    final m = usage[vnTodayStr()];
    if (m == null) return 0;
    if (key == null) {
      return m.values.fold<int>(0, (a, b) => a + b);
    }
    return m[key] ?? 0;
  }
}

class AccountPool {
  final String filePath;
  final ResultCache cache;
  bool saveEnabled = true;
  bool autoSwitch = true;
  String activeKey = '';
  final List<AuthSession> accounts = [];

  AccountPool({required this.filePath, required this.cache});

  Future<void> load() async {
    try {
      final f = File(filePath);
      if (!await f.exists()) return;
      importFromJsonString(await f.readAsString(), replaceAll: true);
    } catch (_) {}
  }

  int importFromJsonString(String jsonStr, {bool replaceAll = false}) {
    final d = jsonDecode(jsonStr);
    List<dynamic> rawAccs = const [];
    if (d is Map) {
      if (replaceAll) {
        saveEnabled = d['save_enabled'] != false;
        autoSwitch = d['auto_switch'] != false;
        activeKey = (d['active_key'] ?? '').toString();
      }
      if (d['accounts'] is List) rawAccs = d['accounts'] as List;
    } else if (d is List) {
      rawAccs = d;
    }
    if (replaceAll) accounts.clear();
    int imported = 0;
    for (final item in rawAccs) {
      final sess = AuthSession.fromDict(item);
      if (sess != null) {
        addOrUpdate(sess, persist: false);
        imported++;
      }
    }
    if (accounts.isNotEmpty &&
        !accounts.any((a) => a.accountKey == activeKey)) {
      final avail = accounts.firstWhere(
        (a) => a.isAvailable(),
        orElse: () => accounts.first,
      );
      activeKey = avail.accountKey;
    }
    unawaited(persist());
    return imported;
  }

  String exportToJsonString() {
    return const JsonEncoder.withIndent(' ').convert({
      'save_enabled': true,
      'auto_switch': autoSwitch,
      'active_key': activeKey,
      'accounts': accounts.map((a) => a.toDict()).toList(),
    });
  }

  Future<void> persist() async {
    try {
      final payload = {
        'save_enabled': saveEnabled,
        'auto_switch': autoSwitch,
        'active_key': saveEnabled ? activeKey : '',
        'accounts': saveEnabled
            ? accounts.map((a) => a.toDict()).toList()
            : <dynamic>[],
      };
      final tmp = File('$filePath.tmp');
      await tmp.writeAsString(
        const JsonEncoder.withIndent(' ').convert(payload),
      );
      await tmp.rename(filePath);
    } catch (_) {}
  }

  AuthSession? get active {
    if (accounts.isEmpty) return null;
    for (final a in accounts) {
      if (a.accountKey == activeKey) return a;
    }
    return accounts.first;
  }

  void setActive(String key) {
    if (accounts.any((a) => a.accountKey == key)) {
      activeKey = key;
      unawaited(persist());
    }
  }

  bool addOrUpdate(
    AuthSession sess, {
    bool? makeActive,
    bool persist = true,
  }) {
    sess.ensureCurlCmd();
    cache.syncUsage(sess.accountKey, sess.serverUsedToday);
    final idx = accounts.indexWhere((a) => a.accountKey == sess.accountKey);
    final isNew = idx < 0;
    AuthSession target;
    if (isNew) {
      accounts.add(sess);
      target = sess;
    } else {
      final old = accounts[idx];
      old.cookie = sess.cookie;
      old.host = sess.host;
      old.team = sess.team;
      if (sess.userName.isNotEmpty) old.userName = sess.userName;
      if (sess.uid.isNotEmpty) old.uid = sess.uid;
      if (sess.userAgent.isNotEmpty) old.userAgent = sess.userAgent;
      old.curlCmd = sess.curlCmd;
      old.dailyLimit = sess.dailyLimit;
      old.serverUsedToday = sess.serverUsedToday;
      old.expired = false;
      if (sess.remainingToday(cache) > 0) old.exhaustedDate = '';
      target = old;
    }
    final cur = active;
    if (makeActive == true || cur == null || !cur.isAvailable()) {
      activeKey = target.accountKey;
    }
    if (persist) unawaited(this.persist());
    return isNew;
  }

  void remove(String key) {
    accounts.removeWhere((a) => a.accountKey == key);
    if (activeKey == key) {
      if (accounts.isEmpty) {
        activeKey = '';
      } else {
        final avail = accounts.firstWhere(
          (a) => a.isAvailable(),
          orElse: () => accounts.first,
        );
        activeKey = avail.accountKey;
      }
    }
    unawaited(persist());
  }

  void clear() {
    accounts.clear();
    activeKey = '';
    unawaited(persist());
  }

  AuthSession? _findNext(Set<String> exclude) {
    final n = accounts.length;
    if (n == 0) return null;
    final curIdx = accounts.indexWhere((a) => a.accountKey == activeKey);
    final ordered = List<AuthSession>.generate(
      n,
      (step) => accounts[(curIdx + 1 + step) % n],
    );
    for (final acc in ordered) {
      if (!exclude.contains(acc.accountKey) &&
          acc.isAvailable() &&
          acc.remainingToday(cache) > 0) {
        return acc;
      }
    }
    for (final acc in ordered) {
      if (!exclude.contains(acc.accountKey) && acc.isAvailable()) {
        return acc;
      }
    }
    return null;
  }

  ({AuthSession? session, AuthSession? switchedFrom}) acquireForRequest(
    Set<String> exclude,
  ) {
    if (accounts.isEmpty) return (session: null, switchedFrom: null);
    final cur = active!;
    if (!exclude.contains(cur.accountKey) && cur.isAvailable()) {
      return (session: cur, switchedFrom: null);
    }
    if (!autoSwitch) return (session: null, switchedFrom: null);
    final nxt = _findNext(exclude);
    if (nxt != null) {
      final old = cur.accountKey != nxt.accountKey ? cur : null;
      activeKey = nxt.accountKey;
      unawaited(persist());
      return (session: nxt, switchedFrom: old);
    }
    return (session: null, switchedFrom: null);
  }

  ({AuthSession? nextSession, bool didSwitch}) reportLimitOrExpiry(
    AuthSession failed,
    String status,
    Set<String> exclude,
  ) {
    final ex = {...exclude, failed.accountKey};
    for (final a in accounts) {
      if (a.accountKey == failed.accountKey) {
        if (status == statusLimit) {
          a.exhaustedDate = vnTodayStr();
          cache.setUsage(a.accountKey, a.dailyLimit);
        } else if (status == statusAuthExpired) {
          a.expired = true;
        }
        break;
      }
    }
    if (!autoSwitch) {
      unawaited(persist());
      return (nextSession: null, didSwitch: false);
    }
    final cur = active;
    if (cur != null && !ex.contains(cur.accountKey) && cur.isAvailable()) {
      unawaited(persist());
      return (nextSession: cur, didSwitch: false);
    }
    final nxt = _findNext(ex);
    if (nxt != null) {
      activeKey = nxt.accountKey;
      unawaited(persist());
      return (nextSession: nxt, didSwitch: true);
    }
    unawaited(persist());
    return (nextSession: null, didSwitch: false);
  }

  ({int availCount, int totalCount, int totalRem, int totalLimit})
      summaryStats() {
    final totalCnt = accounts.length;
    final availCnt = accounts.where((a) => a.isAvailable()).length;
    int totRem = 0;
    int totLim = 0;
    for (final a in accounts) {
      if (!a.expired) {
        totRem += a.remainingToday(cache);
        totLim += a.dailyLimit < 1 ? 100 : a.dailyLimit;
      }
    }
    return (
      availCount: availCnt,
      totalCount: totalCnt,
      totalRem: totRem,
      totalLimit: totLim,
    );
  }
}
