import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import 'core/garena_engine.dart';
import 'ui/login_webview_page.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const GarenaCheckerApp());
}

class GarenaCheckerApp extends StatelessWidget {
  const GarenaCheckerApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: appName,
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFFD32F2F),
          brightness: Brightness.light,
        ),
        useMaterial3: true,
      ),
      home: const HomePage(),
    );
  }
}

enum ResultFilter { all, unused, used, invalidPin, unchecked }

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  static const MethodChannel _nativeChannel =
      MethodChannel('garena_checker/cookies');

  int _tabIndex = 0;
  bool _storageReady = false;
  late ResultCache _cache;
  late AccountPool _pool;

  // Controllers
  final TextEditingController _singleSerialCtrl = TextEditingController();
  final TextEditingController _singlePinCtrl = TextEditingController();
  final TextEditingController _bulkCtrl = TextEditingController();
  final TextEditingController _curlCtrl = TextEditingController();

  // Settings
  double _delaySec = 1.5;
  final int _retries = 1;
  int _pinLen = defaultPinLen;
  bool _useCache = true;

  // Checking state
  bool _isChecking = false;
  bool _stopRequested = false;
  bool _refreshingQuota = false;
  bool _importingCurl = false;
  int _totalJobs = 0;
  int _doneJobs = 0;
  int _switchedCount = 0;
  String _statusBanner =
      'Sẵn sàng. Mã thẻ (PIN) chỉ kiểm tra định dạng trên máy, không gửi đi.';

  // Table state
  final List<String> _serialOrder = [];
  final Map<String, String> _entries = {}; // serial -> raw pin
  final Map<String, CheckResult> _results = {};
  ResultFilter _filter = ResultFilter.all;

  @override
  void initState() {
    super.initState();
    _initStorage();
  }

  Future<void> _initStorage() async {
    final dir = await getApplicationDocumentsDirectory();
    _cache = ResultCache('${dir.path}/garena_checker_cache.json');
    await _cache.load();
    _pool = AccountPool(
      filePath: '${dir.path}/garena_accounts.json',
      cache: _cache,
    );
    await _pool.load();
    if (!mounted) return;
    setState(() {
      _storageReady = true;
    });
    if (_pool.accounts.isNotEmpty) {
      unawaited(_refreshAllQuotas());
    }
  }

  @override
  void dispose() {
    _singleSerialCtrl.dispose();
    _singlePinCtrl.dispose();
    _bulkCtrl.dispose();
    _curlCtrl.dispose();
    super.dispose();
  }

  void _snack(String msg, {Color? bg}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(msg),
          backgroundColor: bg,
          duration: const Duration(seconds: 3),
        ),
      );
  }

  String _fixedPin(String serial) {
    final pin = _entries[serial] ?? '';
    final pc = analyzePin(pin, _pinLen);
    if (pc.suggestion.isNotEmpty) return pc.suggestion;
    return isSciPin(pin) ? '' : pin;
  }

  void _upsertRow(
    String serial,
    String pin, {
    String initialStatus = statusPending,
  }) {
    var actualPin = pin;
    if (actualPin.isEmpty && (_entries[serial]?.isNotEmpty ?? false)) {
      actualPin = _entries[serial]!;
    }
    _entries[serial] = actualPin;
    if (!_serialOrder.contains(serial)) {
      _serialOrder.add(serial);
    }
    _results[serial] = CheckResult(
      serial: serial,
      status: initialStatus,
      checkedAt: '',
    );
  }

  List<String> _prepareSerials(List<CardPair> pairs) {
    final toQuery = <String>[];
    for (final p in pairs) {
      _upsertRow(p.serial, p.pin, initialStatus: statusPending);
      final cached = _useCache ? _cache.getUsed(p.serial) : null;
      if (cached != null) {
        _results[p.serial] = CheckResult(
          serial: p.serial,
          status: statusUsed,
          usedTime: (cached['used_time'] ?? '').toString(),
          raw: '(Từ bộ nhớ tạm) ${cached['raw'] ?? ''}',
          checkedAt: (cached['checked_at'] ?? '').toString(),
        );
      } else {
        toQuery.add(p.serial);
      }
    }
    return toQuery;
  }

  Future<CheckResult> _checkWithAccountRotation(String serial) async {
    if (_pool.accounts.isEmpty) {
      return checkSerial(
        serial,
        retries: _retries,
        isStopped: () => _stopRequested,
        onRequest: () => _cache.countRequest('guest'),
      );
    }

    final tried = <String>{};
    CheckResult? lastFail;
    while (!_stopRequested) {
      final acq = _pool.acquireForRequest(tried);
      if (acq.switchedFrom != null && acq.session != null && mounted) {
        setState(() {
          _switchedCount++;
          _statusBanner =
              '🔄 Tự chọn TK "${acq.session!.displayName}" (~${acq.session!.remainingToday(_cache)} lượt)...';
        });
      }
      final sess = acq.session;
      if (sess == null) {
        if (lastFail != null) return lastFail;
        final anyLim = _pool.accounts.any((a) => a.isExhaustedToday());
        return CheckResult(
          serial: serial,
          status: anyLim ? statusLimit : statusAuthExpired,
          raw: anyLim
              ? 'Tất cả ${_pool.accounts.length} TK đã hết 100 lượt/ngày.'
              : 'Tất cả ${_pool.accounts.length} TK đã hết hạn phiên.',
        );
      }

      final r = await checkSerial(
        serial,
        auth: sess,
        retries: _retries,
        isStopped: () => _stopRequested,
        onRequest: () => _cache.countRequest(sess.accountKey),
      );
      if (r.status == statusLimit || r.status == statusAuthExpired) {
        tried.add(sess.accountKey);
        lastFail = r;
        final rot = _pool.reportLimitOrExpiry(sess, r.status, tried);
        if (rot.nextSession != null) {
          if (rot.didSwitch && mounted) {
            final reason =
                r.status == statusLimit ? 'hết 100 lượt' : 'hết phiên ĐN';
            setState(() {
              _switchedCount++;
              _statusBanner =
                  '🔄 TK "${sess.displayName}" $reason -> đã tự chuyển sang "${rot.nextSession!.displayName}"!';
            });
          }
          continue; // Kiểm tra lại ngay chính seri này trên tài khoản mới!
        }
        return r;
      }
      return r;
    }
    return CheckResult(
      serial: serial,
      status: statusNotChecked,
      raw: 'Đã dừng',
    );
  }

  Future<void> _runQueue(List<String> serials) async {
    if (_isChecking) return;
    setState(() {
      _isChecking = true;
      _stopRequested = false;
      _totalJobs = serials.length;
      _doneJobs = 0;
      _switchedCount = 0;
      _tabIndex = 1; // Chuyển sang tab Kết quả để xem trực tiếp
    });

    bool hitLimit = false;
    bool hitExpired = false;

    for (int i = 0; i < serials.length; i++) {
      if (_stopRequested) break;
      final s = serials[i];
      setState(() {
        _results[s] = CheckResult(serial: s, status: statusChecking, checkedAt: '');
        _statusBanner = 'Đang kiểm tra ${_doneJobs + 1}/$_totalJobs (Seri: $s)...';
      });

      final r = await _checkWithAccountRotation(s);
      if (!mounted) return;

      if (r.status == statusUsed || r.status == statusUnused) {
        _cache.put(r);
      }
      setState(() {
        _results[s] = r;
        _doneJobs++;
      });

      if (r.status == statusLimit) {
        hitLimit = true;
        _stopRequested = true;
        break;
      }
      if (r.status == statusAuthExpired) {
        hitExpired = true;
        _stopRequested = true;
        break;
      }

      if (_delaySec > 0 && i + 1 < serials.length && !_stopRequested) {
        final ms = (_delaySec * 1000).round();
        for (int waited = 0; waited < ms && !_stopRequested; waited += 100) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
      }
    }

    if (!mounted) return;
    setState(() {
      for (final s in _serialOrder) {
        final cur = _results[s];
        if (cur != null &&
            (cur.status == statusPending || cur.status == statusChecking)) {
          cur.status = statusNotChecked;
        }
      }
      _isChecking = false;
      if (hitLimit) {
        _statusBanner =
            '⏸ Đã dừng do hết lượt hôm nay! Các thẻ còn lại giữ ở trạng thái Chưa kiểm tra.';
      } else if (hitExpired) {
        _statusBanner = '⏸ Đã dừng do hết phiên đăng nhập!';
      } else if (_stopRequested) {
        _statusBanner = '⏹ Đã dừng theo yêu cầu.';
      } else {
        final sw =
            _switchedCount > 0 ? ' (đã tự chuyển TK $_switchedCount lần)' : '';
        _statusBanner = '✔ Hoàn tất kiểm tra$sw!';
      }
    });

    if (hitLimit) {
      _showLimitReachedDialog();
    }
  }

  void _showLimitReachedDialog() {
    if (!mounted) return;
    final noAcc = _pool.accounts.isEmpty;
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Đã chạm giới hạn lượt hôm nay'),
        content: Text(
          noAcc
              ? 'Chế độ khách theo IP đã hết lượt hôm nay.\n\nBạn có muốn đăng nhập tài khoản Garena (mỗi TK ~100 lượt/ngày, tự chuyển TK khi hết lượt) để tra tiếp không?'
              : 'Tất cả ${_pool.accounts.length} tài khoản trong danh sách đã dùng hết 100 lượt/ngày.\n\nCác thẻ chưa tra vẫn được giữ nguyên. Bạn có muốn đăng nhập THÊM tài khoản mới không?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Để sau'),
          ),
          FilledButton.icon(
            onPressed: () {
              Navigator.pop(ctx);
              setState(() => _tabIndex = 2);
              _openInAppGarenaLogin();
            },
            icon: const Icon(Icons.vpn_key),
            label: const Text('ĐN thêm TK'),
          ),
        ],
      ),
    );
  }

  // ================= Hành động Kiểm tra =================
  void _checkSingle() {
    final text =
        '${_singleSerialCtrl.text.trim()} ${_singlePinCtrl.text.trim()}';
    final p = parseLine(text);
    if (p == null) {
      _snack('Seri không hợp lệ (cần tối thiểu 6 chữ số).', bg: Colors.red);
      return;
    }
    _singleSerialCtrl.clear();
    _singlePinCtrl.clear();
    FocusScope.of(context).unfocus();
    final toQuery = _prepareSerials([p]);
    setState(() {});
    if (toQuery.isNotEmpty) {
      unawaited(_runQueue(toQuery));
    } else {
      setState(() {
        _tabIndex = 1;
        _statusBanner = 'Thẻ ${p.serial} đã có sẵn kết quả Đã dùng từ bộ nhớ tạm.';
      });
    }
  }

  void _startBulk() {
    final pairs = parseText(_bulkCtrl.text);
    if (pairs.isEmpty) {
      _snack(
        'Chưa có dòng hợp lệ. Cú pháp mỗi dòng: Seri Mã-thẻ',
        bg: Colors.orange.shade800,
      );
      return;
    }
    FocusScope.of(context).unfocus();
    final toQuery = _prepareSerials(pairs);
    setState(() {});
    if (toQuery.isNotEmpty) {
      unawaited(_runQueue(toQuery));
    } else {
      setState(() {
        _tabIndex = 1;
        _statusBanner = 'Tất cả thẻ đều đã có trong bộ nhớ tạm (không tốn lượt)!';
      });
    }
  }

  bool _checkPinsOnly({bool switchTab = true}) {
    final pairs = parseText(_bulkCtrl.text);
    final singleTxt =
        '${_singleSerialCtrl.text.trim()} ${_singlePinCtrl.text.trim()}'.trim();
    if (singleTxt.isNotEmpty) {
      final sp = parseLine(singleTxt);
      if (sp != null) pairs.add(sp);
    }
    if (pairs.isEmpty) {
      _snack('Chưa có dữ liệu thẻ để kiểm tra định dạng.', bg: Colors.orange);
      return false;
    }
    setState(() {
      for (final p in pairs) {
        _upsertRow(p.serial, p.pin, initialStatus: statusNotChecked);
        final cached = _useCache ? _cache.getUsed(p.serial) : null;
        if (cached != null) {
          _results[p.serial] = CheckResult(
            serial: p.serial,
            status: statusUsed,
            usedTime: (cached['used_time'] ?? '').toString(),
            raw: '(Từ bộ nhớ tạm) ${cached['raw'] ?? ''}',
            checkedAt: (cached['checked_at'] ?? '').toString(),
          );
        }
      }
      final bad = filterInvalidPinLines(
        _serialOrder,
        _entries,
        expectedLen: _pinLen,
      ).length;
      _statusBanner =
          '🔍 Đã kiểm tra định dạng mã thẻ (${pairs.length} thẻ, $bad mã bị sai/thiếu) — 0 lượt!';
      if (switchTab) _tabIndex = 1;
    });
    return true;
  }

  void _retryUnfinished() {
    final bad = _serialOrder.where((s) {
      final st = _results[s]?.status ?? statusNotChecked;
      return st != statusUsed &&
          st != statusUnused &&
          st != statusPending &&
          st != statusChecking;
    }).toList();
    if (bad.isEmpty) {
      _snack('Không có thẻ nào bị lỗi hoặc chưa kiểm tra.');
      return;
    }
    final pairs = bad.map((s) => CardPair(s, _entries[s] ?? '')).toList();
    final toQuery = _prepareSerials(pairs);
    setState(() {});
    if (toQuery.isNotEmpty) {
      unawaited(_runQueue(toQuery));
    }
  }

  // ================= Copy & Xuất File =================
  Future<void> _copyByStatus(String st) async {
    final lines = _serialOrder
        .where((s) => _results[s]?.status == st)
        .map((s) => '$s ${_fixedPin(s)}'.trim())
        .toList();
    if (lines.isEmpty) {
      _snack('Không có thẻ nào ở trạng thái "$st".');
      return;
    }
    await Clipboard.setData(ClipboardData(text: lines.join('\n')));
    _snack('📋 Đã copy ${lines.length} thẻ "$st" (đã thêm số 0 nếu thiếu).');
  }

  Future<void> _copyInvalidPins() async {
    if (_serialOrder.isEmpty) {
      if (!_checkPinsOnly(switchTab: true)) return;
    }
    final lines = filterInvalidPinLines(
      _serialOrder,
      _entries,
      expectedLen: _pinLen,
    );
    if (lines.isEmpty) {
      _snack('✔ Không có thẻ nào bị sai định dạng mã thẻ!', bg: Colors.green);
      return;
    }
    await Clipboard.setData(ClipboardData(text: lines.join('\n')));
    _snack(
      '⚠ Đã copy ${lines.length} thẻ có mã bị sai (thiếu/thừa/lỗi Excel E+) vào Clipboard!',
      bg: Colors.deepOrange,
    );
  }

  Future<void> _copyUnchecked() async {
    final lines = _serialOrder
        .where((s) {
          final st = _results[s]?.status ?? statusNotChecked;
          return st != statusUsed && st != statusUnused;
        })
        .map((s) => '$s ${formatRawPin(_entries[s] ?? '')}'.trim())
        .toList();
    if (lines.isEmpty) {
      _snack('Không có thẻ nào chưa kiểm tra xong.');
      return;
    }
    await Clipboard.setData(ClipboardData(text: lines.join('\n')));
    _snack('📋 Đã copy ${lines.length} thẻ chưa kiểm tra xong.');
  }

  String _csvCell(String val) {
    final escaped = val.replaceAll('"', '""');
    return '"$escaped"';
  }

  Future<void> _shareCsv() async {
    if (_serialOrder.isEmpty) {
      _snack('Bảng kết quả đang trống.');
      return;
    }
    final sb = StringBuffer('\uFEFF');
    sb.writeln(
      [
        'STT',
        'Số seri',
        'Mã thẻ (gốc)',
        'Mã thẻ gợi ý',
        'Tình trạng',
        'Thời gian sử dụng',
        'Ghi chú mã thẻ',
        'Kiểm tra lúc',
        'Phản hồi Garena AI',
      ].map(_csvCell).join(','),
    );
    for (int i = 0; i < _serialOrder.length; i++) {
      final s = _serialOrder[i];
      final pin = _entries[s] ?? '';
      final pc = analyzePin(pin, _pinLen);
      final r = _results[s] ?? CheckResult(serial: s, status: statusNotChecked);
      String asExcelText(String x) {
        if (x.isEmpty) return '';
        if (isSciPin(x)) return formatRawPin(x);
        return '="$x"';
      }

      sb.writeln(
        [
          '${i + 1}',
          '="$s"',
          asExcelText(pin),
          asExcelText(pc.suggestion),
          r.status,
          r.usedTime,
          buildNote(r.status, pc),
          r.checkedAt,
          r.raw.replaceAll('\n', ' | '),
        ].map(_csvCell).join(','),
      );
    }
    final dir = await getTemporaryDirectory();
    final path =
        '${dir.path}/ket_qua_the_${DateTime.now().millisecondsSinceEpoch}.csv';
    await File(path).writeAsString(sb.toString(), encoding: utf8);
    await SharePlus.instance.share(
      ShareParams(
        files: [XFile(path)],
        title: 'Xuất kết quả kiểm tra thẻ Garena (.csv)',
      ),
    );
  }

  Future<void> _shareFixedTxt() async {
    if (_serialOrder.isEmpty) {
      _snack('Bảng kết quả đang trống.');
      return;
    }
    final content = _serialOrder
        .map((s) => '$s ${_fixedPin(s)}'.trim())
        .join('\n');
    final dir = await getTemporaryDirectory();
    final path =
        '${dir.path}/the_da_sua_${DateTime.now().millisecondsSinceEpoch}.txt';
    await File(path).writeAsString('$content\n', encoding: utf8);
    await SharePlus.instance.share(
      ShareParams(
        files: [XFile(path)],
        title: 'Danh sách thẻ đã sửa số 0 đầu (.txt)',
      ),
    );
  }

  // ================= Tài khoản & cURL / JSON =================
  Future<void> _openInAppGarenaLogin() async {
    final res = await Navigator.of(context).push<LoginWebViewResult>(
      MaterialPageRoute(builder: (_) => const LoginWebViewPage()),
    );
    if (res == null || !mounted) return;
    setState(() {
      _curlCtrl.text = res.autoCurlCmd;
      final isNew = _pool.addOrUpdate(res.session);
      final action = isNew ? 'thêm mới' : 'cập nhật';
      _statusBanner =
          '✔ Đã tự tạo & nạp cURL $action TK "${res.session.displayName}" (~${res.session.remainingToday(_cache)}/${res.session.dailyLimit} lượt)!';
    });
    _snack(
      '✔ Đã tự nạp cURL đăng nhập "${res.session.displayName}"!',
      bg: Colors.green.shade700,
    );
  }

  Future<void> _importCurlOrJsonText(String rawText) async {
    final t = rawText.trim();
    if (t.isEmpty) {
      _snack('Ô cURL / JSON đang trống.', bg: Colors.orange.shade800);
      return;
    }
    setState(() => _importingCurl = true);
    try {
      final blocks = parseMultipleAuthInputs(t);
      int added = 0;
      String firstErr = '';
      for (final b in blocks) {
        final out = await verifySession(b);
        if (out.ok && out.session != null) {
          _pool.addOrUpdate(out.session!);
          added++;
        } else if (firstErr.isEmpty) {
          firstErr = out.error;
        }
      }
      if (!mounted) return;
      setState(() {});
      if (added > 0) {
        _curlCtrl.clear();
        _snack(
          '✔ Đã nạp thành công $added tài khoản Garena!',
          bg: Colors.green.shade700,
        );
      } else {
        _snack(
          '❌ Không thể nạp: ${firstErr.isEmpty ? "Phiên không hợp lệ" : firstErr}',
          bg: Colors.red.shade700,
        );
      }
    } finally {
      if (mounted) setState(() => _importingCurl = false);
    }
  }

  Future<void> _refreshAllQuotas() async {
    if (_refreshingQuota || _pool.accounts.isEmpty) return;
    setState(() => _refreshingQuota = true);
    try {
      for (final s in List<AuthSession>.from(_pool.accounts)) {
        final out = await verifyCookieOnHost(
          s.cookie,
          host: s.host,
          userAgent: s.userAgent,
          timeout: const Duration(seconds: 10),
        );
        if (out.ok && out.session != null) {
          s.userName = out.session!.userName.isNotEmpty
              ? out.session!.userName
              : s.userName;
          s.uid = out.session!.uid.isNotEmpty ? out.session!.uid : s.uid;
          s.dailyLimit = out.session!.dailyLimit;
          s.serverUsedToday = out.session!.serverUsedToday;
          s.expired = false;
          _cache.syncUsage(s.accountKey, s.serverUsedToday);
        } else if (out.error.toLowerCase().contains('401') ||
            out.error.toLowerCase().contains('unauthorized')) {
          s.expired = true;
        }
      }
      await _pool.persist();
    } finally {
      if (mounted) setState(() => _refreshingQuota = false);
    }
  }

  Future<void> _pickCardListFile() async {
    try {
      final text = await _nativeChannel.invokeMethod<String>('pickTextFile');
      if (text == null || text.trim().isEmpty || !mounted) return;
      setState(() {
        _bulkCtrl.text = text;
      });
      _snack('📂 Đã nạp nội dung file danh sách thẻ.');
    } catch (e) {
      _snack('Lỗi đọc file: $e', bg: Colors.red);
    }
  }

  Future<void> _pickAccountsJsonFile() async {
    try {
      final text = await _nativeChannel.invokeMethod<String>('pickTextFile');
      if (text == null || text.trim().isEmpty || !mounted) return;
      final cnt = _pool.importFromJsonString(text, replaceAll: false);
      setState(() {});
      if (cnt > 0) {
        _snack(
          '✔ Đã nhập $cnt tài khoản từ file garena_accounts.json! Đang đồng bộ lượt...',
          bg: Colors.green.shade700,
        );
        unawaited(_refreshAllQuotas());
      } else {
        // Thử xử lý như file chứa các lệnh cURL
        await _importCurlOrJsonText(text);
      }
    } catch (_) {
      _snack('File không đúng định dạng garena_accounts.json hoặc cURL.',
          bg: Colors.red);
    }
  }

  Future<void> _shareAccountsJsonFile() async {
    if (_pool.accounts.isEmpty) {
      _snack('Chưa có tài khoản nào trong danh sách để xuất.');
      return;
    }
    final dir = await getTemporaryDirectory();
    final path = '${dir.path}/garena_accounts.json';
    await File(path).writeAsString(_pool.exportToJsonString(), encoding: utf8);
    await SharePlus.instance.share(
      ShareParams(
        files: [XFile(path)],
        title: 'Chia sẻ file garena_accounts.json (dùng chung PC & Điện thoại)',
      ),
    );
  }

  // ================= Giao diện =================
  Widget _buildTopQuotaHeader() {
    final stats = _pool.summaryStats();
    final active = _pool.active;
    String line1;
    String line2;
    double progress = 0;
    Color accent = Colors.blueGrey;

    if (stats.totalCount > 0 && active != null) {
      final rem = active.remainingToday(_cache);
      final lim = active.dailyLimit < 1 ? 100 : active.dailyLimit;
      if (stats.availCount > 0) {
        line1 =
            '🟢 Đang dùng: ${active.displayName} (${stats.availCount}/${stats.totalCount} TK sẵn sàng)';
        accent = Colors.green.shade700;
      } else {
        line1 = '🟠 Cả ${stats.totalCount} TK đã hết lượt / hết phiên hôm nay';
        accent = Colors.deepOrange;
      }
      line2 = stats.totalCount == 1
          ? '📊 Còn ~$rem/$lim lượt hôm nay (đã dùng ${active.usedToday(_cache)})'
          : '📊 TK này: ~$rem/$lim | Tổng ${stats.totalCount} TK: ~${stats.totalRem}/${stats.totalLimit == 0 ? 100 : stats.totalLimit} lượt';
      progress = stats.totalLimit > 0
          ? (stats.totalRem / stats.totalLimit).clamp(0.0, 1.0)
          : 0.0;
    } else {
      line1 = '⚪ Chưa đăng nhập (dùng lượt khách theo IP)';
      line2 =
          '📊 Khách (IP): đã hỏi ${_cache.todayCount("guest")} lượt hôm nay (ĐN nhiều TK = N×100 lượt)';
      progress = 0;
    }

    return Container(
      color: Theme.of(context).colorScheme.surfaceContainerHighest.withAlpha(110),
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      line1,
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 13,
                        color: accent,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      line2,
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Đồng bộ lượt tất cả TK',
                onPressed: (_pool.accounts.isEmpty || _refreshingQuota)
                    ? null
                    : _refreshAllQuotas,
                icon: _refreshingQuota
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.sync),
              ),
            ],
          ),
          const SizedBox(height: 4),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: progress,
              minHeight: 6,
              backgroundColor: Colors.grey.shade300,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCheckTab() {
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        // Nhập lẻ 1 thẻ
        Card(
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: Colors.grey.shade300),
          ),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'Nhập lẻ 1 thẻ',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      flex: 4,
                      child: TextField(
                        controller: _singleSerialCtrl,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(
                          labelText: 'Số Seri',
                          isDense: true,
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      flex: 5,
                      child: TextField(
                        controller: _singlePinCtrl,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(
                          labelText: 'Mã thẻ (PIN - tuỳ chọn)',
                          isDense: true,
                          border: OutlineInputBorder(),
                        ),
                        onSubmitted: (_) => _checkSingle(),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                FilledButton.tonalIcon(
                  onPressed: _isChecking ? null : _checkSingle,
                  icon: const Icon(Icons.bolt),
                  label: const Text('Kiểm tra thẻ này'),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 10),

        // Nhập nhiều
        Card(
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: Colors.grey.shade300),
          ),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Nhập danh sách (Seri Mã-thẻ)',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 14,
                        ),
                      ),
                    ),
                    TextButton.icon(
                      onPressed: () async {
                        final d = await Clipboard.getData('text/plain');
                        if (d?.text != null && d!.text!.trim().isNotEmpty) {
                          setState(() => _bulkCtrl.text = d.text!);
                        }
                      },
                      icon: const Icon(Icons.content_paste, size: 16),
                      label: const Text('Dán'),
                    ),
                    TextButton.icon(
                      onPressed: _pickCardListFile,
                      icon: const Icon(Icons.folder_open, size: 16),
                      label: const Text('File'),
                    ),
                    IconButton(
                      tooltip: 'Xoá ô nhập',
                      onPressed: () => _bulkCtrl.clear(),
                      icon: const Icon(Icons.clear, size: 18),
                    ),
                  ],
                ),
                TextField(
                  controller: _bulkCtrl,
                  maxLines: 7,
                  minLines: 5,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
                  decoration: const InputDecoration(
                    hintText:
                        '886668921 6580396120517785\n886718068 7896247808901505\n886766637 0007497983449541',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: _isChecking ? null : _startBulk,
                        icon: const Icon(Icons.play_arrow),
                        label: const Text('Kiểm tra danh sách'),
                      ),
                    ),
                    if (_isChecking) ...[
                      const SizedBox(width: 8),
                      FilledButton.tonalIcon(
                        onPressed: () => setState(() => _stopRequested = true),
                        icon: const Icon(Icons.stop, color: Colors.red),
                        label: const Text('Dừng'),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 6),
                OutlinedButton.icon(
                  onPressed: _isChecking ? null : () => _checkPinsOnly(),
                  icon: const Icon(Icons.rule),
                  label: const Text('Chỉ kiểm tra định dạng mã thẻ (0 lượt)'),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 10),

        // Cài đặt
        Card(
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: Colors.grey.shade300),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Cài đặt',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                ),
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    'Tự động chuyển TK khi hết 100 lượt / hết phiên',
                    style: TextStyle(fontSize: 13),
                  ),
                  value: _pool.autoSwitch,
                  onChanged: (v) {
                    setState(() => _pool.autoSwitch = v);
                    unawaited(_pool.persist());
                  },
                ),
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    'Dùng bộ nhớ tạm cho thẻ "Đã dùng" (tiết kiệm lượt)',
                    style: TextStyle(fontSize: 13),
                  ),
                  value: _useCache,
                  onChanged: (v) => setState(() => _useCache = v),
                ),
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Nghỉ giữa lượt (giây):',
                        style: TextStyle(fontSize: 13),
                      ),
                    ),
                    DropdownButton<double>(
                      value: _delaySec,
                      items: const [0.5, 1.0, 1.5, 2.0, 3.0, 5.0]
                          .map(
                            (v) => DropdownMenuItem(
                              value: v,
                              child: Text('${v}s'),
                            ),
                          )
                          .toList(),
                      onChanged: (v) {
                        if (v != null) setState(() => _delaySec = v);
                      },
                    ),
                    const SizedBox(width: 16),
                    const Text(
                      'Độ dài PIN:',
                      style: TextStyle(fontSize: 13),
                    ),
                    const SizedBox(width: 8),
                    DropdownButton<int>(
                      value: _pinLen,
                      items: const [12, 14, 15, 16, 18, 20]
                          .map(
                            (v) => DropdownMenuItem(
                              value: v,
                              child: Text('$v số'),
                            ),
                          )
                          .toList(),
                      onChanged: (v) {
                        if (v != null) setState(() => _pinLen = v);
                      },
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  List<String> _filteredSerials() {
    return _serialOrder.where((s) {
      final st = _results[s]?.status ?? statusNotChecked;
      final pinBad = analyzePin(_entries[s] ?? '', _pinLen).ok == false;
      switch (_filter) {
        case ResultFilter.all:
          return true;
        case ResultFilter.unused:
          return st == statusUnused;
        case ResultFilter.used:
          return st == statusUsed;
        case ResultFilter.invalidPin:
          return pinBad;
        case ResultFilter.unchecked:
          return st != statusUsed && st != statusUnused;
      }
    }).toList();
  }

  Widget _buildResultsTab() {
    int usedCnt = 0;
    int unusedCnt = 0;
    int badPinCnt = 0;
    int uncheckedCnt = 0;
    for (final s in _serialOrder) {
      final st = _results[s]?.status ?? statusNotChecked;
      if (st == statusUsed) {
        usedCnt++;
      } else if (st == statusUnused) {
        unusedCnt++;
      } else {
        uncheckedCnt++;
      }
      if (analyzePin(_entries[s] ?? '', _pinLen).ok == false) {
        badPinCnt++;
      }
    }
    final filtered = _filteredSerials();

    return Column(
      children: [
        // Thanh tiến độ & thông báo trạng thái
        if (_isChecking || _totalJobs > 0)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        _statusBanner,
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                    if (_isChecking)
                      TextButton.icon(
                        onPressed: () => setState(() => _stopRequested = true),
                        icon: const Icon(Icons.stop, color: Colors.red, size: 18),
                        label: const Text('Dừng'),
                      ),
                  ],
                ),
                if (_isChecking)
                  LinearProgressIndicator(
                    value: _totalJobs > 0 ? _doneJobs / _totalJobs : null,
                  ),
              ],
            ),
          ),

        // Bộ lọc nhanh theo chip
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Row(
            children: [
              FilterChip(
                label: Text('Tất cả (${_serialOrder.length})'),
                selected: _filter == ResultFilter.all,
                onSelected: (_) => setState(() => _filter = ResultFilter.all),
              ),
              const SizedBox(width: 6),
              FilterChip(
                label: Text('Chưa dùng ($unusedCnt)'),
                selected: _filter == ResultFilter.unused,
                onSelected: (_) =>
                    setState(() => _filter = ResultFilter.unused),
              ),
              const SizedBox(width: 6),
              FilterChip(
                label: Text('Đã dùng ($usedCnt)'),
                selected: _filter == ResultFilter.used,
                onSelected: (_) => setState(() => _filter = ResultFilter.used),
              ),
              const SizedBox(width: 6),
              FilterChip(
                label: Text('⚠ Mã bị sai ($badPinCnt)'),
                selected: _filter == ResultFilter.invalidPin,
                onSelected: (_) =>
                    setState(() => _filter = ResultFilter.invalidPin),
              ),
              const SizedBox(width: 6),
              FilterChip(
                label: Text('Chưa KT/Lỗi ($uncheckedCnt)'),
                selected: _filter == ResultFilter.unchecked,
                onSelected: (_) =>
                    setState(() => _filter = ResultFilter.unchecked),
              ),
            ],
          ),
        ),

        // Thanh nút Copy (có nút ⚠ Copy mã bị sai nổi bật) & Xuất CSV/TXT
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.fromLTRB(10, 0, 10, 6),
          child: Row(
            children: [
              FilledButton.tonalIcon(
                onPressed: () => _copyByStatus(statusUnused),
                icon: const Icon(Icons.copy, size: 16),
                label: const Text('Copy CHƯA dùng'),
              ),
              const SizedBox(width: 6),
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: Colors.deepOrange,
                ),
                onPressed: _copyInvalidPins,
                icon: const Icon(Icons.warning_amber_rounded, size: 17),
                label: const Text('Copy mã bị sai'),
              ),
              const SizedBox(width: 6),
              OutlinedButton.icon(
                onPressed: () => _copyByStatus(statusUsed),
                icon: const Icon(Icons.copy, size: 16),
                label: const Text('Copy ĐÃ dùng'),
              ),
              const SizedBox(width: 6),
              OutlinedButton.icon(
                onPressed: _copyUnchecked,
                icon: const Icon(Icons.pending_actions, size: 16),
                label: const Text('Copy chưa KT'),
              ),
              const SizedBox(width: 6),
              OutlinedButton.icon(
                onPressed: _isChecking ? null : _retryUnfinished,
                icon: const Icon(Icons.replay, size: 16),
                label: const Text('KT lại lỗi'),
              ),
              const SizedBox(width: 6),
              OutlinedButton.icon(
                onPressed: _shareCsv,
                icon: const Icon(Icons.table_view, size: 16),
                label: const Text('Xuất CSV'),
              ),
              const SizedBox(width: 6),
              OutlinedButton.icon(
                onPressed: _shareFixedTxt,
                icon: const Icon(Icons.text_snippet_outlined, size: 16),
                label: const Text('Xuất TXT sửa mã'),
              ),
              const SizedBox(width: 6),
              IconButton(
                tooltip: 'Xoá bảng kết quả',
                onPressed: _isChecking
                    ? null
                    : () {
                        setState(() {
                          _serialOrder.clear();
                          _entries.clear();
                          _results.clear();
                          _totalJobs = 0;
                          _doneJobs = 0;
                        });
                      },
                icon: const Icon(Icons.delete_outline, color: Colors.red),
              ),
            ],
          ),
        ),
        const Divider(height: 1),

        // Danh sách thẻ
        Expanded(
          child: filtered.isEmpty
              ? const Center(
                  child: Text(
                    'Chưa có dữ liệu thẻ trong mục này.',
                    style: TextStyle(color: Colors.grey),
                  ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.all(10),
                  itemCount: filtered.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 6),
                  itemBuilder: (ctx, idx) {
                    final s = filtered[idx];
                    final pin = _entries[s] ?? '';
                    final pc = analyzePin(pin, _pinLen);
                    final r = _results[s] ??
                        CheckResult(serial: s, status: statusNotChecked);
                    final note = buildNote(r.status, pc);

                    Color badgeBg;
                    Color badgeFg;
                    if (r.status == statusUsed) {
                      badgeBg = Colors.red.shade50;
                      badgeFg = Colors.red.shade800;
                    } else if (r.status == statusUnused) {
                      badgeBg = pc.ok == false
                          ? Colors.orange.shade50
                          : Colors.green.shade50;
                      badgeFg = pc.ok == false
                          ? Colors.deepOrange.shade800
                          : Colors.green.shade800;
                    } else if (r.status == statusChecking ||
                        r.status == statusPending) {
                      badgeBg = Colors.blue.shade50;
                      badgeFg = Colors.blue.shade800;
                    } else {
                      badgeBg = Colors.grey.shade200;
                      badgeFg = Colors.grey.shade800;
                    }

                    return Card(
                      elevation: 0,
                      color: pc.ok == false ? const Color(0xFFFFF8EE) : null,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                        side: BorderSide(
                          color: pc.ok == false
                              ? Colors.orange.shade300
                              : Colors.grey.shade300,
                        ),
                      ),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(10),
                        onTap: () => _showCardDetailSheet(s, pin, pc, r),
                        child: Padding(
                          padding: const EdgeInsets.all(10),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Text(
                                    '#${_serialOrder.indexOf(s) + 1}  $s',
                                    style: const TextStyle(
                                      fontFamily: 'monospace',
                                      fontWeight: FontWeight.bold,
                                      fontSize: 14,
                                    ),
                                  ),
                                  const Spacer(),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 3,
                                    ),
                                    decoration: BoxDecoration(
                                      color: badgeBg,
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: Text(
                                      r.status,
                                      style: TextStyle(
                                        color: badgeFg,
                                        fontWeight: FontWeight.bold,
                                        fontSize: 12,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              if (pin.isNotEmpty) ...[
                                const SizedBox(height: 4),
                                Text(
                                  'Mã thẻ: ${formatDisplayPin(pin)}',
                                  style: const TextStyle(
                                    fontFamily: 'monospace',
                                    fontSize: 12.5,
                                  ),
                                ),
                              ],
                              if (r.usedTime.isNotEmpty) ...[
                                const SizedBox(height: 2),
                                Text(
                                  'Thời gian nạp: ${r.usedTime}',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: Colors.red.shade700,
                                  ),
                                ),
                              ],
                              if (note.isNotEmpty) ...[
                                const SizedBox(height: 3),
                                Text(
                                  note,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: pc.ok == false
                                        ? Colors.deepOrange.shade800
                                        : Colors.grey.shade700,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  void _showCardDetailSheet(
    String serial,
    String pin,
    PinCheck pc,
    CheckResult r,
  ) {
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Chi tiết Seri: $serial',
                style: const TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 16,
                ),
              ),
              const SizedBox(height: 8),
              Text('Mã gốc: ${pin.isEmpty ? "(Trống)" : formatDisplayPin(pin)}'),
              if (pc.suggestion.isNotEmpty)
                Text('Mã gợi ý (thêm 0): ${pc.suggestion}'),
              Text('Tình trạng: ${r.status}'),
              if (r.usedTime.isNotEmpty) Text('Thời gian nạp: ${r.usedTime}'),
              if (r.raw.isNotEmpty) ...[
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: Colors.grey.shade100,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    r.raw,
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              ],
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () {
                        Clipboard.setData(
                          ClipboardData(
                            text: '$serial ${formatRawPin(pin)}'.trim(),
                          ),
                        );
                        Navigator.pop(ctx);
                        _snack('Đã copy Seri + Mã gốc.');
                      },
                      icon: const Icon(Icons.copy, size: 16),
                      label: const Text('Copy mã gốc'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: () {
                        Clipboard.setData(
                          ClipboardData(
                            text: '$serial ${_fixedPin(serial)}'.trim(),
                          ),
                        );
                        Navigator.pop(ctx);
                        _snack('Đã copy Seri + Mã đã sửa số 0.');
                      },
                      icon: const Icon(Icons.check, size: 16),
                      label: const Text('Copy mã đã sửa'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildAccountsTab() {
    final activeKey = _pool.active?.accountKey ?? '';
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        // Nút đăng nhập tự tạo & nạp cURL + Đồng bộ JSON với PC
        FilledButton.icon(
          style: FilledButton.styleFrom(
            padding: const EdgeInsets.symmetric(vertical: 13),
          ),
          onPressed: _openInAppGarenaLogin,
          icon: const Icon(Icons.vpn_key),
          label: const Text(
            '🔑 Đăng nhập Garena (Tự tạo & nạp cURL)',
            style: TextStyle(fontWeight: FontWeight.bold),
          ),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: _pickAccountsJsonFile,
                icon: const Icon(Icons.upload_file, size: 18),
                label: const Text('Nhập file JSON (từ PC)'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: _shareAccountsJsonFile,
                icon: const Icon(Icons.ios_share, size: 18),
                label: const Text('Chia sẻ file JSON'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),

        // Danh sách các tài khoản đang quản lý
        Card(
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: Colors.grey.shade300),
          ),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Danh sách Tài khoản (${_pool.accounts.length})',
                        style: const TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 14,
                        ),
                      ),
                    ),
                    if (_pool.accounts.isNotEmpty)
                      TextButton(
                        onPressed: () {
                          showDialog<void>(
                            context: context,
                            builder: (ctx) => AlertDialog(
                              title: const Text('Xoá tất cả tài khoản?'),
                              content: const Text(
                                ' Toàn bộ phiên đăng nhập đã lưu trên điện thoại sẽ bị xoá.',
                              ),
                              actions: [
                                TextButton(
                                  onPressed: () => Navigator.pop(ctx),
                                  child: const Text('Huỷ'),
                                ),
                                FilledButton(
                                  onPressed: () {
                                    Navigator.pop(ctx);
                                    setState(() => _pool.clear());
                                  },
                                  child: const Text('Xoá tất cả'),
                                ),
                              ],
                            ),
                          );
                        },
                        child: const Text(
                          'Xoá tất cả',
                          style: TextStyle(color: Colors.red),
                        ),
                      ),
                  ],
                ),
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    'Lưu danh sách TK trên điện thoại cho lần mở sau',
                    style: TextStyle(fontSize: 12.5),
                  ),
                  value: _pool.saveEnabled,
                  onChanged: (v) {
                    setState(() => _pool.saveEnabled = v);
                    unawaited(_pool.persist());
                  },
                ),
                if (_pool.accounts.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 16),
                    child: Text(
                      'Chưa có tài khoản nào.\nBấm "🔑 Đăng nhập Garena", nhập file garena_accounts.json từ PC hoặc dán lệnh cURL (cmd) bên dưới.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.grey, fontSize: 12.5),
                    ),
                  )
                else
                  ...List.generate(_pool.accounts.length, (i) {
                    final acc = _pool.accounts[i];
                    final isAct = acc.accountKey == activeKey;
                    final rem = acc.remainingToday(_cache);
                    final lim = acc.dailyLimit < 1 ? 100 : acc.dailyLimit;
                    String stateLabel;
                    Color stateColor;
                    if (acc.expired) {
                      stateLabel = 'Hết phiên';
                      stateColor = Colors.red;
                    } else if (acc.isExhaustedToday()) {
                      stateLabel = 'Hết lượt';
                      stateColor = Colors.deepOrange;
                    } else if (isAct) {
                      stateLabel = '▶ Đang dùng';
                      stateColor = Colors.green.shade700;
                    } else {
                      stateLabel = 'Sẵn sàng';
                      stateColor = Colors.blue.shade700;
                    }

                    return Container(
                      margin: const EdgeInsets.only(top: 6),
                      decoration: BoxDecoration(
                        color: isAct ? Colors.green.shade50 : null,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: isAct
                              ? Colors.green.shade400
                              : Colors.grey.shade300,
                        ),
                      ),
                      child: ListTile(
                        dense: true,
                        onTap: () {
                          setState(() => _pool.setActive(acc.accountKey));
                          _snack('Đã chuyển sang dùng TK "${acc.displayName}".');
                        },
                        title: Text(
                          '${i + 1}. ${acc.displayName}',
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                        subtitle: Text(
                          'UID: ${acc.uid.isEmpty ? "-" : acc.uid} • Còn ~$rem/$lim lượt',
                          style: const TextStyle(fontSize: 12),
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              stateLabel,
                              style: TextStyle(
                                color: stateColor,
                                fontWeight: FontWeight.bold,
                                fontSize: 11.5,
                              ),
                            ),
                            PopupMenuButton<String>(
                              onSelected: (cmd) async {
                                if (cmd == 'use') {
                                  setState(
                                    () => _pool.setActive(acc.accountKey),
                                  );
                                } else if (cmd == 'curl') {
                                  final c = acc.ensureCurlCmd();
                                  setState(() => _curlCtrl.text = c);
                                  await Clipboard.setData(
                                    ClipboardData(text: c),
                                  );
                                  _snack(
                                    '📋 Đã copy lệnh cURL (cmd) của "${acc.displayName}".',
                                  );
                                } else if (cmd == 'del') {
                                  setState(
                                    () => _pool.remove(acc.accountKey),
                                  );
                                }
                              },
                              itemBuilder: (_) => const [
                                PopupMenuItem(
                                  value: 'use',
                                  child: Text('✔ Dùng tài khoản này'),
                                ),
                                PopupMenuItem(
                                  value: 'curl',
                                  child: Text('📋 Xem & Copy lệnh cURL (cmd)'),
                                ),
                                PopupMenuItem(
                                  value: 'del',
                                  child: Text('🗑 Xoá tài khoản'),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    );
                  }),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),

        // Ô tự nhập / dán cURL (cmd) hoặc nội dung garena_accounts.json
        Card(
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: Colors.grey.shade300),
          ),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Tự nhập / Dán cURL (cmd) hoặc JSON',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 14,
                        ),
                      ),
                    ),
                    TextButton.icon(
                      onPressed: _importingCurl
                          ? null
                          : () async {
                              final d = await Clipboard.getData('text/plain');
                              final txt = d?.text?.trim() ?? '';
                              if (txt.isEmpty) {
                                _snack('Clipboard đang trống.');
                                return;
                              }
                              setState(() => _curlCtrl.text = txt);
                              await _importCurlOrJsonText(txt);
                            },
                      icon: const Icon(Icons.bolt, size: 17),
                      label: const Text('Dán & ĐN ngay'),
                    ),
                  ],
                ),
                TextField(
                  controller: _curlCtrl,
                  maxLines: 5,
                  minLines: 3,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                  decoration: const InputDecoration(
                    hintText:
                        'Dán 1 hoặc nhiều lệnh Copy as cURL (cmd), Cookie, hoặc toàn bộ nội dung file garena_accounts.json...',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 8),
                FilledButton.tonalIcon(
                  onPressed: _importingCurl
                      ? null
                      : () => _importCurlOrJsonText(_curlCtrl.text),
                  icon: _importingCurl
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.check),
                  label: Text(
                    _importingCurl
                        ? 'Đang kiểm tra phiên...'
                        : 'Nạp cURL / JSON vào danh sách TK',
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!_storageReady) {
      return const Scaffold(
        body: Center(child: CircularProgressIndicator()),
      );
    }
    final stats = _pool.summaryStats();

    return Scaffold(
      appBar: AppBar(
        title: const Text(
          appName,
          style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
        ),
        centerTitle: false,
      ),
      body: Column(
        children: [
          _buildTopQuotaHeader(),
          const Divider(height: 1),
          Expanded(
            child: IndexedStack(
              index: _tabIndex,
              children: [
                _buildCheckTab(),
                _buildResultsTab(),
                _buildAccountsTab(),
              ],
            ),
          ),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tabIndex,
        onDestinationSelected: (i) => setState(() => _tabIndex = i),
        destinations: [
          const NavigationDestination(
            icon: Icon(Icons.edit_note_outlined),
            selectedIcon: Icon(Icons.edit_note),
            label: 'Nhập & KT',
          ),
          NavigationDestination(
            icon: Badge(
              isLabelVisible: _serialOrder.isNotEmpty,
              label: Text('${_serialOrder.length}'),
              child: const Icon(Icons.fact_check_outlined),
            ),
            selectedIcon: Badge(
              isLabelVisible: _serialOrder.isNotEmpty,
              label: Text('${_serialOrder.length}'),
              child: const Icon(Icons.fact_check),
            ),
            label: 'Kết quả',
          ),
          NavigationDestination(
            icon: Badge(
              isLabelVisible: stats.totalCount > 0,
              label: Text('${stats.availCount}/${stats.totalCount}'),
              child: const Icon(Icons.manage_accounts_outlined),
            ),
            selectedIcon: Badge(
              isLabelVisible: stats.totalCount > 0,
              label: Text('${stats.availCount}/${stats.totalCount}'),
              child: const Icon(Icons.manage_accounts),
            ),
            label: 'Tài khoản',
          ),
        ],
      ),
    );
  }
}
