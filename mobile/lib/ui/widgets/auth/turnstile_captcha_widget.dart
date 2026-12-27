import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

/// Controller for resetting the single-use Cloudflare Turnstile token after an auth attempt.
class TurnstileCaptchaController {
  VoidCallback? _onReset;

  void _attach(VoidCallback onReset) => _onReset = onReset;
  void _detach() => _onReset = null;

  void reset() => _onReset?.call();
}

/// Cloudflare Turnstile CAPTCHA widget backed by `webview_flutter` on Android/iOS.
///
/// The public Site Key defaults to the project's Turnstile widget and can be
/// overridden or disabled at build time via `--dart-define=TURNSTILE_SITE_KEY=...`.
/// Renders nothing on Desktop/Web/tests where `webview_flutter` is unsupported.
class TurnstileCaptchaWidget extends StatefulWidget {
  static const String defaultSiteKey = String.fromEnvironment(
    'TURNSTILE_SITE_KEY',
    defaultValue: '',
  );

  static const String defaultBaseUrl = String.fromEnvironment(
    'TURNSTILE_BASE_URL',
    defaultValue: 'https://bdolimatfkyqibiedlqp.supabase.co',
  );

  static bool get isSupported =>
      defaultSiteKey.isNotEmpty && !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  final String siteKey;
  final String baseUrl;
  final TurnstileCaptchaController? controller;
  final ValueChanged<String?> onTokenChanged;

  const TurnstileCaptchaWidget({
    super.key,
    this.siteKey = defaultSiteKey,
    this.baseUrl = defaultBaseUrl,
    this.controller,
    required this.onTokenChanged,
  });

  @override
  State<TurnstileCaptchaWidget> createState() => _TurnstileCaptchaWidgetState();
}

class _TurnstileCaptchaWidgetState extends State<TurnstileCaptchaWidget> {
  WebViewController? _webCtrl;
  bool _hasError = false;
  bool _verified = false;

  bool get _active =>
      widget.siteKey.isNotEmpty && !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  @override
  void initState() {
    super.initState();
    widget.controller?._attach(_resetWidget);
    if (_active) _initWebView();
  }

  @override
  void didUpdateWidget(covariant TurnstileCaptchaWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller?._detach();
      widget.controller?._attach(_resetWidget);
    }
  }

  @override
  void dispose() {
    widget.controller?._detach();
    super.dispose();
  }

  void _initWebView() {
    try {
      final ctrl = WebViewController()
        ..setJavaScriptMode(JavaScriptMode.unrestricted)
        ..setBackgroundColor(const Color(0xFF0D0B14))
        ..addJavaScriptChannel(
          'TurnstileChannel',
          onMessageReceived: (msg) => _handleMessage(msg.message),
        )
        ..loadHtmlString(_buildHtml(widget.siteKey), baseUrl: widget.baseUrl);
      _webCtrl = ctrl;
    } catch (_) {
      _hasError = true;
    }
  }

  void _handleMessage(String raw) {
    if (!mounted) return;
    try {
      final data = jsonDecode(raw) as Map<String, dynamic>;
      final type = data['type']?.toString();
      if (type == 'token') {
        final token = data['token']?.toString();
        setState(() {
          _verified = token != null && token.isNotEmpty;
          _hasError = false;
        });
        widget.onTokenChanged(token);
      } else if (type == 'expired') {
        setState(() => _verified = false);
        widget.onTokenChanged(null);
      } else if (type == 'error') {
        setState(() {
          _verified = false;
          _hasError = true;
        });
        widget.onTokenChanged(null);
      }
    } catch (_) {
      widget.onTokenChanged(null);
    }
  }

  void _resetWidget() {
    if (!mounted) return;
    setState(() {
      _verified = false;
      _hasError = false;
    });
    widget.onTokenChanged(null);
    _webCtrl?.runJavaScript('if (window.turnstile) { window.turnstile.reset(); }').catchError((_) {});
  }

  String _buildHtml(String siteKey) {
    final safeKey = const HtmlEscape().convert(siteKey);
    return '''
<!DOCTYPE html>
<html>
<head>
  <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no">
  <script src="https://challenges.cloudflare.com/turnstile/v0/api.js" async defer></script>
  <style>
    html, body {
      margin: 0;
      padding: 0;
      background: #0D0B14;
      display: flex;
      justify-content: center;
      align-items: center;
      min-height: 68px;
      overflow: hidden;
    }
  </style>
</head>
<body>
  <div class="cf-turnstile"
       data-sitekey="$safeKey"
       data-theme="dark"
       data-callback="onTurnstileToken"
       data-expired-callback="onTurnstileExpired"
       data-error-callback="onTurnstileError"></div>
  <script>
    function post(payload) {
      if (window.TurnstileChannel && window.TurnstileChannel.postMessage) {
        window.TurnstileChannel.postMessage(JSON.stringify(payload));
      }
    }
    function onTurnstileToken(token) { post({ type: 'token', token: token }); }
    function onTurnstileExpired() { post({ type: 'expired' }); }
    function onTurnstileError() { post({ type: 'error' }); }
  </script>
</body>
</html>
''';
  }

  @override
  Widget build(BuildContext context) {
    if (!_active || _webCtrl == null) return const SizedBox.shrink();

    if (_hasError) {
      return Container(
        margin: const EdgeInsets.only(top: 10),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: const Color(0xFF0D0B14),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: Colors.amber.withValues(alpha: 0.35)),
        ),
        child: Row(
          children: [
            const Icon(Icons.shield_outlined, color: Colors.amberAccent, size: 18),
            const SizedBox(width: 8),
            const Expanded(
              child: Text(
                'Security check could not load.',
                style: TextStyle(color: Colors.white70, fontSize: 12),
              ),
            ),
            TextButton(
              onPressed: () {
                setState(() => _hasError = false);
                _webCtrl?.loadHtmlString(_buildHtml(widget.siteKey), baseUrl: widget.baseUrl);
              },
              child: const Text('Retry', style: TextStyle(color: Color(0xFFC084FC), fontSize: 12)),
            ),
          ],
        ),
      );
    }

    return Container(
      margin: const EdgeInsets.only(top: 10),
      height: 70,
      decoration: BoxDecoration(
        color: const Color(0xFF0D0B14),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: _verified ? const Color(0xFF22C55E).withValues(alpha: 0.45) : Colors.white12,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: WebViewWidget(controller: _webCtrl!),
    );
  }
}
