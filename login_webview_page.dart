import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../core/garena_engine.dart';

class LoginWebViewResult {
  final AuthSession session;
  final String autoCurlCmd;
  const LoginWebViewResult(this.session, this.autoCurlCmd);
}

class LoginWebViewPage extends StatefulWidget {
  const LoginWebViewPage({super.key});

  @override
  State<LoginWebViewPage> createState() => _LoginWebViewPageState();
}

class _LoginWebViewPageState extends State<LoginWebViewPage> {
  static const MethodChannel _cookieChannel =
      MethodChannel('garena_checker/cookies');

  WebViewController? _controller;
  Timer? _pollTimer;
  bool _initializing = true;
  bool _verifying = false;
  bool _completed = false;
  String _statusText = 'Đang chuẩn bị phiên đăng nhập độc lập...';
  String _browserUa = defaultUserAgent;
  String _currentHost = 'lienquan.hotro.garena.vn';
  final Set<String> _rejectedCookies = {};

  @override
  void initState() {
    super.initState();
    _initWebView();
  }

  Future<void> _initWebView() async {
    try {
      await _cookieChannel.invokeMethod('clearCookies');
    } catch (_) {}
    try {
      await WebViewCookieManager().clearCookies();
    } catch (_) {}
    try {
      final ua = await _cookieChannel.invokeMethod<String>('getUserAgent');
      if (ua != null && ua.trim().isNotEmpty) {
        _browserUa = ua.trim();
      }
    } catch (_) {}

    final ctrl = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageStarted: (url) => _onUrlChanged(url),
          onPageFinished: (url) {
            _onUrlChanged(url);
            _tryCaptureSession();
          },
        ),
      )
      ..loadRequest(Uri.parse(directGarenaLoginUrl));

    if (!mounted) return;
    setState(() {
      _controller = ctrl;
      _initializing = false;
      _statusText =
          'Đăng nhập tài khoản Garena của bạn. Xong ứng dụng sẽ tự tạo & nạp cURL!';
    });

    _pollTimer = Timer.periodic(
      const Duration(milliseconds: 1200),
      (_) => _tryCaptureSession(),
    );
  }

  void _onUrlChanged(String url) {
    final hm = RegExp(
      r'https?://((?:[a-z0-9-]+\.)?hotro\.garena\.vn)\b',
      caseSensitive: false,
    ).firstMatch(url);
    if (hm != null) {
      final cand = (hm.group(1) ?? '').toLowerCase();
      if (subdomainTeams.containsKey(cand) && cand != 'hotro.garena.vn') {
        _currentHost = cand;
      }
    }
  }

  Future<void> _tryCaptureSession() async {
    if (_completed || _verifying || !mounted) return;
    String cookieStr = '';
    try {
      final raw = await _cookieChannel.invokeMethod<String>(
        'getCookies',
        {'url': 'https://$_currentHost/graphql'},
      );
      cookieStr = (raw ?? '').trim();
    } catch (_) {
      return;
    }

    if (cookieStr.isEmpty || _rejectedCookies.contains(cookieStr)) return;

    _verifying = true;
    try {
      final autoCurl = buildCurlCmd(
        cookieStr,
        host: _currentHost,
        userAgent: _browserUa,
      );
      final outcome = await verifySession(
        autoCurl,
        timeout: const Duration(seconds: 8),
      );
      if (!mounted || _completed) return;
      if (outcome.ok && outcome.session != null) {
        _completed = true;
        _pollTimer?.cancel();
        outcome.session!.curlCmd = autoCurl;
        setState(() {
          _statusText =
              '✔ Đã tự tạo & nạp cURL cho TK "${outcome.session!.displayName}"!';
        });
        Navigator.of(context).pop(
          LoginWebViewResult(outcome.session!, autoCurl),
        );
        return;
      }
      final errLow = outcome.error.toLowerCase();
      if (errLow.contains('unauthorized') ||
          errLow.contains('401') ||
          errLow.contains('403') ||
          errLow.contains('chưa hợp lệ')) {
        _rejectedCookies.add(cookieStr);
      }
    } finally {
      _verifying = false;
    }
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Đăng nhập Garena (Tự nạp cURL)'),
        actions: [
          IconButton(
            tooltip: 'Tải lại',
            icon: const Icon(Icons.refresh),
            onPressed: () =>
                _controller?.loadRequest(Uri.parse(directGarenaLoginUrl)),
          ),
        ],
      ),
      body: Column(
        children: [
          Container(
            width: double.infinity,
            color: Colors.blue.shade50,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              children: [
                if (_verifying || _initializing)
                  const Padding(
                    padding: EdgeInsets.only(right: 8),
                    child: SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  )
                else
                  const Padding(
                    padding: EdgeInsets.only(right: 8),
                    child: Icon(Icons.vpn_key, size: 18, color: Colors.blue),
                  ),
                Expanded(
                  child: Text(
                    _statusText,
                    style: const TextStyle(fontSize: 12.5),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: _initializing || _controller == null
                ? const Center(child: CircularProgressIndicator())
                : WebViewWidget(controller: _controller!),
          ),
        ],
      ),
    );
  }
}
