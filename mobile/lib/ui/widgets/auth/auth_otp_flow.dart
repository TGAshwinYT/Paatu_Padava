import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show OtpType;
import '../../../services/auth/auth_manager.dart';
import '../../screens/onboarding_screen.dart';
import 'otp_verification_step.dart';
import 'turnstile_captcha_widget.dart';

/// Encapsulates the 6-digit signup OTP verification and forgot-password recovery
/// steps so [AuthDialog] stays modular and under the 25 KB file-size limit.
class AuthOtpFlow extends StatefulWidget {
  final String initialEmail;
  final bool isForgotPassword;
  final bool autoSendOnStart;
  final VoidCallback onCancel;

  const AuthOtpFlow({
    super.key,
    required this.initialEmail,
    this.isForgotPassword = false,
    this.autoSendOnStart = false,
    required this.onCancel,
  });

  @override
  State<AuthOtpFlow> createState() => _AuthOtpFlowState();
}

class _AuthOtpFlowState extends State<AuthOtpFlow> {
  late final TextEditingController _emailCtrl;
  final TurnstileCaptchaController _captchaCtrl = TurnstileCaptchaController();
  String? _captchaToken;
  late bool _enteringForgotEmail;
  late String _pendingEmail;
  bool _isLoading = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _pendingEmail = widget.initialEmail.trim();
    _emailCtrl = TextEditingController(text: _pendingEmail);
    _enteringForgotEmail = widget.isForgotPassword;
    if (widget.autoSendOnStart &&
        !widget.isForgotPassword &&
        _pendingEmail.isNotEmpty &&
        !TurnstileCaptchaWidget.isSupported) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _resendSignupOtp());
    }
  }

  @override
  void dispose() {
    _emailCtrl.dispose();
    super.dispose();
  }

  Future<void> _verifySignupOtp(String code, String? _) async {
    if (code.length != 6) {
      setState(() => _errorMessage = 'Please enter the 6-digit verification code.');
      return;
    }
    final nav = Navigator.of(context, rootNavigator: true);
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });
    try {
      final ok = await AuthManager.verifyEmailOtpAndSignIn(
        email: _pendingEmail,
        code: code,
        type: OtpType.signup,
      );
      if (ok) {
        if (mounted) setState(() => _isLoading = false);
        nav.pop();
        nav.push(MaterialPageRoute(builder: (_) => const OnboardingScreen()));
      } else if (mounted) {
        setState(() {
          _isLoading = false;
          _errorMessage = 'Verification could not be completed. Please try again.';
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _errorMessage = e.toString();
      });
    }
  }

  Future<bool> _resendSignupOtp() async {
    setState(() => _errorMessage = null);
    try {
      await AuthManager.resendSignupOtp(_pendingEmail, captchaToken: _captchaToken);
      _captchaCtrl.reset();
      if (!mounted) return true;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('A new 6-digit code has been sent to your email.'),
          backgroundColor: Color(0xFF9333EA),
        ),
      );
      return true;
    } catch (e) {
      if (!mounted) return false;
      setState(() => _errorMessage = e.toString());
      return false;
    }
  }

  Future<bool> _sendResetOtp() async {
    final email = _enteringForgotEmail ? _emailCtrl.text.trim() : _pendingEmail;
    if (email.isEmpty) {
      setState(() => _errorMessage = 'Please enter your email address.');
      return false;
    }
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });
    try {
      await AuthManager.sendPasswordResetOtp(email, captchaToken: _captchaToken);
      _captchaCtrl.reset();
      if (!mounted) return true;
      setState(() {
        _isLoading = false;
        _pendingEmail = email;
        _enteringForgotEmail = false;
      });
      return true;
    } catch (e) {
      if (!mounted) return false;
      setState(() {
        _isLoading = false;
        _errorMessage = e.toString();
      });
      return false;
    }
  }

  Future<void> _verifyResetOtp(String code, String? newPassword) async {
    if (code.length != 6) {
      setState(() => _errorMessage = 'Please enter the 6-digit recovery code.');
      return;
    }
    if (newPassword == null || newPassword.isEmpty) {
      setState(() => _errorMessage = 'Please enter your new password.');
      return;
    }
    final nav = Navigator.of(context, rootNavigator: true);
    final messenger = ScaffoldMessenger.of(nav.context);
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });
    try {
      final ok = await AuthManager.verifyEmailOtpAndSignIn(
        email: _pendingEmail,
        code: code,
        type: OtpType.recovery,
        newPassword: newPassword,
      );
      if (ok) {
        if (mounted) setState(() => _isLoading = false);
        nav.pop();
        messenger.showSnackBar(
          const SnackBar(
            content: Text('Password updated! You are now signed in.'),
            backgroundColor: Color(0xFF9333EA),
          ),
        );
      } else if (mounted) {
        setState(() {
          _isLoading = false;
          _errorMessage = 'Could not reset password. Please try again.';
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _errorMessage = e.toString();
      });
    }
  }

  Widget _buildForgotEmailField() => Container(
        decoration: BoxDecoration(
          color: const Color(0xFF0D0B14),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: Colors.white12),
        ),
        child: TextField(
          controller: _emailCtrl,
          keyboardType: TextInputType.emailAddress,
          style: const TextStyle(color: Colors.white, fontSize: 14),
          decoration: const InputDecoration(
            prefixIcon: Icon(Icons.email_outlined, color: Colors.white38, size: 20),
            hintText: 'Email Address',
            hintStyle: TextStyle(color: Colors.white30, fontSize: 13),
            border: InputBorder.none,
            contentPadding: EdgeInsets.symmetric(horizontal: 14, vertical: 14),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    Widget body;
    if (_enteringForgotEmail) {
      body = Column(
        key: const ValueKey('forgot_email_step'),
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'Forgot Password',
            textAlign: TextAlign.center,
            style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 6),
          const Text(
            'Enter your email and we will send a 6-digit recovery code.',
            textAlign: TextAlign.center,
            style: TextStyle(color: Colors.white60, fontSize: 12.5),
          ),
          const SizedBox(height: 14),
          if (_errorMessage != null)
            Container(
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Colors.redAccent.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                _errorMessage!,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.redAccent, fontSize: 12),
              ),
            ),
          _buildForgotEmailField(),
          const SizedBox(height: 16),
          SizedBox(
            width: double.infinity,
            height: 48,
            child: ElevatedButton(
              onPressed: _isLoading ? null : _sendResetOtp,
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF9333EA),
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
              ),
              child: _isLoading
                  ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                  : const Text('Send Recovery Code', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
            ),
          ),
          const SizedBox(height: 8),
          TextButton(
            onPressed: _isLoading ? null : widget.onCancel,
            child: const Text('Back to Sign In', style: TextStyle(color: Colors.white60, fontSize: 12.5)),
          ),
        ],
      );
    } else if (widget.isForgotPassword) {
      body = OtpVerificationStep(
        email: _pendingEmail,
        title: 'Reset Password',
        subtitle: 'Enter the 6-digit code sent to',
        submitLabel: 'Update Password',
        showNewPasswordField: true,
        isLoading: _isLoading,
        errorMessage: _errorMessage,
        onVerify: _verifyResetOtp,
        onResend: _sendResetOtp,
        onChangeEmail: () => setState(() {
          _enteringForgotEmail = true;
          _errorMessage = null;
        }),
      );
    } else {
      body = OtpVerificationStep(
        email: _pendingEmail,
        title: 'Verify Your Email',
        subtitle: 'Enter the 6-digit code we sent to',
        submitLabel: 'Verify & Continue',
        isLoading: _isLoading,
        errorMessage: _errorMessage,
        onVerify: _verifySignupOtp,
        onResend: _resendSignupOtp,
        onChangeEmail: widget.onCancel,
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        body,
        TurnstileCaptchaWidget(
          controller: _captchaCtrl,
          onTokenChanged: (t) => _captchaToken = t,
        ),
      ],
    );
  }
}
