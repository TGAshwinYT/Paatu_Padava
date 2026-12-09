import 'dart:async';
import 'dart:io';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';
import '../platform/app_logger.dart';

/// Handles desktop Google OAuth PKCE sign-in via an ephemeral loopback HTTP
/// listener on `127.0.0.1` so Windows/Linux/macOS do not depend on `google_sign_in`.
class DesktopOAuthHelper {
  DesktopOAuthHelper._();

  static const Duration _oauthTimeout = Duration(minutes: 2);

  static Future<AuthResponse?> signInWithGoogle(SupabaseClient client) async {
    HttpServer? server;
    try {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final redirectTo = 'http://127.0.0.1:${server.port}';
      final oauthRes = await client.auth.getOAuthSignInUrl(
        provider: OAuthProvider.google,
        redirectTo: redirectTo,
      );

      final launched = await launchUrl(
        Uri.parse(oauthRes.url),
        mode: LaunchMode.externalApplication,
      );
      if (!launched) {
        throw 'Could not open your browser for Google Sign-In.';
      }

      final request = await server.first.timeout(
        _oauthTimeout,
        onTimeout: () => throw TimeoutException('Google Sign-In timed out.'),
      );

      final params = request.uri.queryParameters;
      final error = params['error_description'] ?? params['error'];
      final code = params['code'];

      if (error != null && error.isNotEmpty) {
        await _writeHtmlResponse(
          request.response,
          title: 'Sign-In Cancelled',
          body: 'You can close this browser tab and return to Paatu Padava.',
          statusCode: HttpStatus.badRequest,
        );
        throw error;
      }

      if (code == null || code.isEmpty) {
        await _writeHtmlResponse(
          request.response,
          title: 'Missing Auth Code',
          body: 'No authorization code was returned. Please try again.',
          statusCode: HttpStatus.badRequest,
        );
        return null;
      }

      try {
        final sessionRes = await client.auth.exchangeCodeForSession(code);
        await _writeHtmlResponse(
          request.response,
          title: 'Signed In to Paatu Padava',
          body: 'Authentication succeeded. You can close this tab and return to the app.',
        );
        return AuthResponse(
          session: sessionRes.session,
          user: sessionRes.session.user,
        );
      } catch (e) {
        await _writeHtmlResponse(
          request.response,
          title: 'Sign-In Failed',
          body: 'Could not complete authentication. Please return to the app and try again.',
          statusCode: HttpStatus.internalServerError,
        );
        rethrow;
      }
    } on TimeoutException {
      throw 'Google Sign-In timed out after 2 minutes. Please try again.';
    } catch (e, stack) {
      AppLogger.recordError(e, stack, context: 'DesktopOAuthHelper.signInWithGoogle');
      rethrow;
    } finally {
      await server?.close(force: true);
    }
  }

  static Future<void> _writeHtmlResponse(
    HttpResponse response, {
    required String title,
    required String body,
    int statusCode = HttpStatus.ok,
  }) async {
    response.statusCode = statusCode;
    response.headers.contentType = ContentType.html;
    response.write(
      '<!DOCTYPE html><html><head><meta charset="utf-8"><title>$title</title>'
      '<style>body{background:#0D0B14;color:#F8F7FC;font-family:system-ui,sans-serif;'
      'display:flex;align-items:center;justify-content:center;height:100vh;margin:0}'
      '.card{background:#171424;border:1px solid #2A2440;border-radius:16px;'
      'padding:32px;max-width:420px;text-align:center}'
      'h2{color:#A855F7;margin-top:0}</style></head>'
      '<body><div class="card"><h2>$title</h2><p>$body</p></div></body></html>',
    );
    await response.close();
  }
}
