import 'package:flutter/material.dart';
import '../../../domain/models/app_error.dart';
import '../../../services/auth/auth_manager.dart';
import '../../../services/auth/supabase_service.dart';
import '../../../services/platform/error_handler.dart';
import '../../theme/app_theme.dart';
import '../../widgets/auth/auth_otp_flow.dart';
import '../../widgets/auth/turnstile_captcha_widget.dart';

enum _DesktopAuthStep { form, signupOtp, forgotPassword }

/// Centered 440px Desktop Sign-In modal supporting Google PKCE Loopback OAuth,
/// Email + Password, 6-digit signup OTP verification, and Forgot Password OTP.
class DesktopAuthDialog extends StatefulWidget {
  const DesktopAuthDialog({super.key});

  static Future<void> show(BuildContext context) {
    return showDialog<void>(
      context: context,
      builder: (_) => const DesktopAuthDialog(),
    );
  }

  @override
  State<DesktopAuthDialog> createState() => _DesktopAuthDialogState();
}

class _DesktopAuthDialogState extends State<DesktopAuthDialog> {
  final TextEditingController _usernameCtrl = TextEditingController();
  final TextEditingController _emailCtrl = TextEditingController();
  final TextEditingController _passCtrl = TextEditingController();

  _DesktopAuthStep _step = _DesktopAuthStep.form;
  bool _isSignUp = false;
  bool _loading = false;
  bool _autoSendSignupOtp = false;
  bool _needsEmailVerifyFromLogin = false;
  String _pendingOtpEmail = '';
  String? _error;

  @override
  void dispose() {
    _usernameCtrl.dispose();
    _emailCtrl.dispose();
    _passCtrl.dispose();
    super.dispose();
  }

  Future<void> _signInGoogle() async {
    setState(() {
      _loading = true;
      _error = null;
      _needsEmailVerifyFromLogin = false;
    });
    try {
      await SupabaseService.signInWithGoogle();
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _submitEmail() async {
    final email = _emailCtrl.text.trim();
    final pass = _passCtrl.text.trim();
    final username = _usernameCtrl.text.trim();
    if (email.isEmpty || pass.isEmpty || (_isSignUp && username.isEmpty)) {
      setState(() => _error = 'Please complete all fields.');
      return;
    }

    final nav = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(nav.context);
    setState(() {
      _loading = true;
      _error = null;
      _needsEmailVerifyFromLogin = false;
    });

    try {
      if (_isSignUp) {
        final result = await AuthManager.registerWithResult(username, email, pass);
        if (!mounted) return;
        setState(() => _loading = false);
        if (result == AuthActionResult.signedIn) {
          nav.pop();
        } else if (result == AuthActionResult.otpRequired) {
          setState(() {
            _pendingOtpEmail = email;
            _autoSendSignupOtp = false;
            _step = _DesktopAuthStep.signupOtp;
          });
        } else {
          setState(() => _error = AuthManager.authNoticeNotifier.value ?? 'Registration failed.');
        }
      } else {
        final ok = await AuthManager.login(email, pass);
        if (ok) {
          if (mounted) setState(() => _loading = false);
          nav.pop();
          messenger.showSnackBar(
            SnackBar(
              content: Text('Welcome back, ${AuthManager.currentUser?.username ?? 'Listener'}!'),
              backgroundColor: const Color(0xFF9333EA),
            ),
          );
        } else if (mounted) {
          final msg = AuthManager.authNoticeNotifier.value ?? 'Invalid email or password.';
          final lower = msg.toLowerCase();
          setState(() {
            _loading = false;
            _error = msg;
            _needsEmailVerifyFromLogin =
                lower.contains('verify your email') || lower.contains('confirm your email');
            if (_needsEmailVerifyFromLogin) _pendingOtpEmail = email;
          });
        }
      }
    } catch (e) {
      if (!mounted) return;
      final resolved = ErrorHandler.resolve(e, context: 'DesktopAuthDialog');
      final msg = resolved.userMessage;
      final lower = msg.toLowerCase();
      if (_isSignUp &&
          (resolved.category == AppErrorCategory.authEmailExists ||
              lower.contains('already registered'))) {
        setState(() {
          _loading = false;
          _isSignUp = false;
          _error = null;
        });
        messenger.showSnackBar(
          const SnackBar(
            content: Text('Email is already registered! Switched to Sign In.'),
            backgroundColor: Color(0xFF9333EA),
          ),
        );
        return;
      }
      final friendlyMsg = lower.contains('captcha')
          ? 'Security verification requires Google Sign-In on Desktop, or signing in on the mobile app.'
          : msg;
      setState(() {
        _loading = false;
        _error = friendlyMsg;
        _needsEmailVerifyFromLogin =
            !_isSignUp && (lower.contains('verify your email') || lower.contains('confirm your email'));
        if (_needsEmailVerifyFromLogin) _pendingOtpEmail = email;
      });
    }
  }

  Widget _field(TextEditingController ctrl, String hint, IconData icon, {bool obscure = false}) {
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF0D0B14),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.white12),
      ),
      child: TextField(
        controller: ctrl,
        obscureText: obscure,
        style: const TextStyle(color: Colors.white, fontSize: 13.5),
        decoration: InputDecoration(
          prefixIcon: Icon(icon, color: Colors.white38, size: 18),
          hintText: hint,
          hintStyle: const TextStyle(color: Colors.white30, fontSize: 13),
          border: InputBorder.none,
          contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: AppColors.surfaceElevated,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: Colors.white.withValues(alpha: 0.08)),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(26),
          child: _step != _DesktopAuthStep.form
              ? AuthOtpFlow(
                  initialEmail: _pendingOtpEmail,
                  isForgotPassword: _step == _DesktopAuthStep.forgotPassword,
                  autoSendOnStart: _autoSendSignupOtp,
                  onCancel: () => setState(() {
                    _step = _DesktopAuthStep.form;
                    _autoSendSignupOtp = false;
                    _error = null;
                  }),
                )
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        const Text(
                          'Sign In to Paatu Padava',
                          style: TextStyle(color: AppColors.textWhite, fontSize: 18, fontWeight: FontWeight.w800),
                        ),
                        const Spacer(),
                        IconButton(
                          icon: const Icon(Icons.close_rounded, color: AppColors.textSecondary),
                          onPressed: () => Navigator.of(context).pop(),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    const Text(
                      'Sync your playlists, liked songs, and listening taste across Android, iOS, and Desktop.',
                      style: TextStyle(color: AppColors.textSecondary, fontSize: 12.5),
                    ),
                    const SizedBox(height: 16),
                    Row(
                      children: [
                        Expanded(
                          child: ChoiceChip(
                            label: const Center(child: Text('Sign In')),
                            selected: !_isSignUp,
                            selectedColor: const Color(0xFF9333EA),
                            onSelected: (_) => setState(() { _isSignUp = false; _error = null; }),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: ChoiceChip(
                            label: const Center(child: Text('Create Account')),
                            selected: _isSignUp,
                            selectedColor: const Color(0xFF9333EA),
                            onSelected: (_) => setState(() { _isSignUp = true; _error = null; }),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    if (TurnstileCaptchaWidget.defaultSiteKey.isNotEmpty)
                      Container(
                        margin: const EdgeInsets.only(bottom: 10),
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                        decoration: BoxDecoration(
                          color: Colors.amber.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: Colors.amber.withValues(alpha: 0.3)),
                        ),
                        child: const Text(
                          'If email sign-in requests a security check, use Continue with Google on Desktop.',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: Colors.amberAccent, fontSize: 11.5),
                        ),
                      ),
                    if (_error != null)
                      Container(
                        margin: const EdgeInsets.only(bottom: 10),
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: Colors.redAccent.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Column(
                          children: [
                            Text(_error!, textAlign: TextAlign.center, style: const TextStyle(color: Colors.redAccent, fontSize: 12)),
                            if (_needsEmailVerifyFromLogin && _pendingOtpEmail.isNotEmpty)
                              TextButton(
                                onPressed: () => setState(() {
                                  _autoSendSignupOtp = true;
                                  _step = _DesktopAuthStep.signupOtp;
                                  _error = null;
                                  _needsEmailVerifyFromLogin = false;
                                }),
                                child: const Text(
                                  'Send & enter 6-digit verification code',
                                  style: TextStyle(color: Color(0xFFC084FC), fontSize: 12, fontWeight: FontWeight.w600),
                                ),
                              ),
                          ],
                        ),
                      ),
                    if (_isSignUp) ...[
                      _field(_usernameCtrl, 'Username', Icons.person_outline),
                      const SizedBox(height: 8),
                    ],
                    _field(_emailCtrl, 'Email Address', Icons.email_outlined),
                    const SizedBox(height: 8),
                    _field(_passCtrl, 'Password', Icons.lock_outline, obscure: true),
                    if (!_isSignUp)
                      Align(
                        alignment: Alignment.centerRight,
                        child: TextButton(
                          onPressed: _loading
                              ? null
                              : () => setState(() {
                                    _pendingOtpEmail = _emailCtrl.text.trim();
                                    _step = _DesktopAuthStep.forgotPassword;
                                    _error = null;
                                  }),
                          child: const Text('Forgot password?', style: TextStyle(color: Color(0xFFC084FC), fontSize: 12)),
                        ),
                      )
                    else
                      const SizedBox(height: 12),
                    SizedBox(
                      height: 44,
                      child: ElevatedButton(
                        onPressed: _loading ? null : _submitEmail,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFF9333EA),
                          foregroundColor: Colors.white,
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        ),
                        child: _loading
                            ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                            : Text(_isSignUp ? 'Create Account' : 'Sign In', style: const TextStyle(fontWeight: FontWeight.bold)),
                      ),
                    ),
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 12),
                      child: Row(
                        children: [
                          Expanded(child: Divider(color: Colors.white12)),
                          Padding(
                            padding: EdgeInsets.symmetric(horizontal: 10),
                            child: Text('OR', style: TextStyle(color: Colors.white38, fontSize: 11)),
                          ),
                          Expanded(child: Divider(color: Colors.white12)),
                        ],
                      ),
                    ),
                    SizedBox(
                      height: 42,
                      child: OutlinedButton.icon(
                        onPressed: _loading ? null : _signInGoogle,
                        icon: const Icon(Icons.login_rounded, size: 18),
                        label: const Text('Continue with Google'),
                      ),
                    ),
                    const SizedBox(height: 6),
                    TextButton(
                      onPressed: () => Navigator.of(context).pop(),
                      child: const Text('Continue as Guest', style: TextStyle(color: AppColors.textSecondary, fontSize: 12.5)),
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}
