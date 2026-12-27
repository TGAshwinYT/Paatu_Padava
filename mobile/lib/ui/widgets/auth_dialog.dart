import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../services/auth/auth_manager.dart';
import '../../services/platform/error_handler.dart';
import '../../domain/models/app_error.dart';
import '../screens/onboarding_screen.dart';
import '../theme/app_dimensions.dart';
import 'auth/auth_otp_flow.dart';
import 'auth/auth_signed_in_profile_card.dart';
import 'auth/turnstile_captcha_widget.dart';
import 'guest_playlist_import_dialog.dart';

enum _AuthStep { form, signupOtp, forgotPassword }

class AuthDialog extends StatefulWidget {
  const AuthDialog({super.key});

  static Future<void> show(BuildContext context) {
    return showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      constraints: const BoxConstraints(maxWidth: 540),
      backgroundColor: Colors.transparent,
      builder: (ctx) => const AuthDialog(),
    );
  }

  @override
  State<AuthDialog> createState() => _AuthDialogState();
}

class _AuthDialogState extends State<AuthDialog> with SingleTickerProviderStateMixin {
  late TabController _tabController;
  final TextEditingController _loginEmailCtrl = TextEditingController();
  final TextEditingController _loginPassCtrl = TextEditingController();

  final TextEditingController _regUsernameCtrl = TextEditingController();
  final TextEditingController _regEmailCtrl = TextEditingController();
  final TextEditingController _regPassCtrl = TextEditingController();

  final TurnstileCaptchaController _captchaCtrl = TurnstileCaptchaController();
  String? _captchaToken;
  _AuthStep _step = _AuthStep.form;
  String _pendingOtpEmail = '';
  bool _autoSendSignupOtp = false;
  bool _needsEmailVerifyFromLogin = false;
  bool _isLoading = false;
  String? _errorMessage;

  // Google Sign-In is hidden until Web Client ID and SHA-1 registration are fully verified
  static const bool _enableGoogleSignIn = bool.fromEnvironment(
    'ENABLE_GOOGLE_SIGN_IN',
    defaultValue: false,
  );

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
    _tabController.addListener(() {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tabController.dispose();
    _loginEmailCtrl.dispose();
    _loginPassCtrl.dispose();
    _regUsernameCtrl.dispose();
    _regEmailCtrl.dispose();
    _regPassCtrl.dispose();
    super.dispose();
  }

  Future<void> _handleLogin() async {
    final email = _loginEmailCtrl.text.trim();
    final pass = _loginPassCtrl.text.trim();
    if (email.isEmpty || pass.isEmpty) {
      setState(() => _errorMessage = 'Please enter both email and password');
      return;
    }

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final success = await AuthManager.login(email, pass, captchaToken: _captchaToken);
      if (!mounted) return;
      _captchaCtrl.reset();

      setState(() => _isLoading = false);

      if (success) {
        final nav = Navigator.of(context, rootNavigator: true);
        final messenger = ScaffoldMessenger.of(nav.context);
        nav.pop();
        if (AuthManager.pendingGuestImportCountNotifier.value > 0) {
          await GuestPlaylistImportDialog.showIfNeeded(nav.context);
        }
        messenger.showSnackBar(
          SnackBar(
            content: Text('Welcome back, ${AuthManager.currentUser?.username ?? 'Listener'}!'),
            backgroundColor: const Color(0xFF9333EA),
          ),
        );
      } else {
        final notice = AuthManager.authNoticeNotifier.value ??
            'Invalid email or password. Please verify your credentials.';
        final lower = notice.toLowerCase();
        setState(() {
          _errorMessage = notice;
          _needsEmailVerifyFromLogin =
              lower.contains('verify your email') || lower.contains('confirm your email');
          if (_needsEmailVerifyFromLogin) _pendingOtpEmail = email;
        });
      }
    } catch (e) {
      if (!mounted) return;
      _captchaCtrl.reset();
      final msg = ErrorHandler.resolve(e, context: 'AuthDialog._handleLogin').userMessage;
      final lower = msg.toLowerCase();
      setState(() {
        _isLoading = false;
        _errorMessage = msg;
        _needsEmailVerifyFromLogin =
            lower.contains('verify your email') || lower.contains('confirm your email');
        if (_needsEmailVerifyFromLogin) _pendingOtpEmail = email;
      });
    }
  }

  Future<void> _handleRegister() async {
    final username = _regUsernameCtrl.text.trim();
    final email = _regEmailCtrl.text.trim();
    final pass = _regPassCtrl.text.trim();
    if (username.isEmpty || email.isEmpty || pass.isEmpty) {
      setState(() => _errorMessage = 'Please complete all registration fields');
      return;
    }

    setState(() {
      _isLoading = true;
      _errorMessage = null;
      _needsEmailVerifyFromLogin = false;
    });

    try {
      final result = await AuthManager.registerWithResult(username, email, pass, captchaToken: _captchaToken);
      if (!mounted) return;
      _captchaCtrl.reset();
      setState(() => _isLoading = false);

      if (result == AuthActionResult.signedIn) {
        Navigator.pop(context);
        Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const OnboardingScreen()),
        );
      } else if (result == AuthActionResult.otpRequired) {
        setState(() {
          _pendingOtpEmail = email;
          _autoSendSignupOtp = false;
          _step = _AuthStep.signupOtp;
          _errorMessage = null;
        });
      } else {
        setState(
          () => _errorMessage = AuthManager.authNoticeNotifier.value ??
              'Registration could not be completed. Please try again.',
        );
      }
    } catch (e) {
      final err = ErrorHandler.resolve(e, context: 'AuthDialog._handleRegister');
      if (!mounted) return;
      _captchaCtrl.reset();
      if (err.category == AppErrorCategory.authEmailExists || err.userMessage.toLowerCase().contains('already registered')) {
        setState(() {
          _isLoading = false;
          _errorMessage = null;
        });
        _tabController.animateTo(0);
        _loginEmailCtrl.text = email;
        _loginPassCtrl.text = pass;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Email is already registered! Switched to Sign In.'),
            backgroundColor: Color(0xFF9333EA),
            duration: Duration(seconds: 3),
          ),
        );
      } else {
        setState(() {
          _isLoading = false;
          _errorMessage = err.userMessage;
        });
      }
    }
  }

  Future<void> _onAuthSuccessNav(BuildContext context) async {
    final user = AuthManager.currentUser;
    final hasTaste = user != null && user.preferredLanguages.isNotEmpty && user.favoriteArtists.length >= 3;
    final nav = Navigator.of(context, rootNavigator: true);
    final messenger = ScaffoldMessenger.of(nav.context);
    nav.pop();
    if (AuthManager.pendingGuestImportCountNotifier.value > 0) {
      await GuestPlaylistImportDialog.showIfNeeded(nav.context);
    }
    if (hasTaste) {
      messenger.showSnackBar(
        SnackBar(
          content: Text('Welcome back, ${user.username}!'),
          backgroundColor: const Color(0xFF9333EA),
        ),
      );
    } else {
      nav.push(MaterialPageRoute(builder: (_) => const OnboardingScreen()));
    }
  }

  Future<void> _handleGoogleSignIn() async {
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final success = await AuthManager.loginWithGoogle();
      if (!mounted) return;
      setState(() => _isLoading = false);

      if (success) {
        await _onAuthSuccessNav(context);
      } else {
        setState(() => _errorMessage = 'Google sign in failed.');
      }
    } catch (e) {
      if (!mounted) return;
      _captchaCtrl.reset();
      final resolved = ErrorHandler.resolve(e, context: 'AuthDialog._handleGoogleSignIn');
      setState(() {
        _isLoading = false;
        _errorMessage = resolved.userMessage;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final mediaQuery = MediaQuery.of(context);
    final bottomInset = mediaQuery.viewInsets.bottom;
    final safePad = mediaQuery.padding;
    final isCompactHeight = AppDimensions.isCompactHeight(context);
    final maxSheetHeight = mediaQuery.size.height * (isCompactHeight ? 0.94 : 0.90);

    return ValueListenableBuilder<AuthUser?>(
      valueListenable: AuthManager.authNotifier,
      builder: (context, currentUser, _) {
        return Container(
          decoration: BoxDecoration(
            color: const Color(0xFF1A152B),
            borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
            border: Border(top: BorderSide(color: const Color(0xFF9333EA).withValues(alpha: 0.4), width: 1.5)),
          ),
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxSheetHeight),
            child: SingleChildScrollView(
              padding: EdgeInsets.only(
                left: 24 + safePad.left,
                right: 24 + safePad.right,
                top: isCompactHeight ? 12 : 20,
                bottom: bottomInset + safePad.bottom + (isCompactHeight ? 14 : 24),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Drag handle
                  Center(
                    child: Container(
                      width: 40,
                      height: 4,
                      decoration: BoxDecoration(
                        color: Colors.white24,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),

                  // If already logged in, show User Profile Card
                  if (currentUser != null && !currentUser.isGuest)
                    AuthSignedInProfileCard(currentUser: currentUser)
                  else if (_step == _AuthStep.signupOtp || _step == _AuthStep.forgotPassword)
                    AuthOtpFlow(
                      initialEmail: _pendingOtpEmail,
                      isForgotPassword: _step == _AuthStep.forgotPassword,
                      autoSendOnStart: _autoSendSignupOtp,
                      onCancel: () => setState(() {
                        final wasSignup = _step == _AuthStep.signupOtp;
                        _step = _AuthStep.form;
                        _autoSendSignupOtp = false;
                        _errorMessage = null;
                        _tabController.animateTo(wasSignup ? 1 : 0);
                      }),
                    )
                  else ...[
                // Brand Logo & Heading
                Center(
                  child: Container(
                    width: 54,
                    height: 54,
                    margin: const EdgeInsets.only(bottom: 8),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(16),
                      boxShadow: [
                        BoxShadow(
                          color: const Color(0xFF9333EA).withValues(alpha: 0.35),
                          blurRadius: 14,
                          offset: const Offset(0, 4),
                        ),
                      ],
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(16),
                      child: Image.asset('assets/logo.png', fit: BoxFit.cover),
                    ),
                  ),
                ),
                Center(
                  child: Text(
                    'Paatu Padava',
                    style: GoogleFonts.outfit(color: Colors.white, fontSize: 20, fontWeight: FontWeight.bold),
                  ),
                ),
                Center(
                  child: Text(
                    'Sync playlists, favorites & personalized recommendations',
                    style: GoogleFonts.outfit(color: Colors.white54, fontSize: 12),
                  ),
                ),
                const SizedBox(height: 16),

                if (currentUser != null && currentUser.isGuest) ...[
                  Container(
                    margin: const EdgeInsets.only(bottom: 14),
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.06),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: Colors.white12),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Icon(Icons.person_outline_rounded, color: Colors.white70, size: 16),
                        const SizedBox(width: 8),
                        Text(
                          'Currently in Guest Mode (Offline Playlists)',
                          style: GoogleFonts.outfit(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.w600),
                        ),
                      ],
                    ),
                  ),
                ],

                if (_enableGoogleSignIn) ...[
                  // Google Sign In Button
                  OutlinedButton.icon(
                    onPressed: _isLoading ? null : _handleGoogleSignIn,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white,
                      side: BorderSide(color: Colors.white.withValues(alpha: 0.15)),
                      backgroundColor: const Color(0xFF0D0B14),
                      padding: const EdgeInsets.symmetric(vertical: 13),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                    ),
                    icon: const Icon(Icons.g_mobiledata_rounded, color: Colors.white, size: 26),
                    label: Text(
                      'Continue with Google',
                      style: GoogleFonts.outfit(fontSize: 14, fontWeight: FontWeight.w600),
                    ),
                  ),
                  const SizedBox(height: 14),

                  Row(
                    children: [
                      Expanded(child: Divider(color: Colors.white.withValues(alpha: 0.08))),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        child: Text('OR', style: GoogleFonts.outfit(color: Colors.white38, fontSize: 11)),
                      ),
                      Expanded(child: Divider(color: Colors.white.withValues(alpha: 0.08))),
                    ],
                  ),
                  const SizedBox(height: 14),
                ],

                // Animated Neon Sliding Control (Tabs: Sign In / Create Account)
                Container(
                  height: 48,
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    color: const Color(0xFF0D0B14),
                    borderRadius: BorderRadius.circular(24),
                    border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
                  ),
                  child: Row(
                    children: [
                      _buildTabButton('Sign In', 0),
                      _buildTabButton('Create Account', 1),
                    ],
                  ),
                ),
                const SizedBox(height: 16),

                if (_errorMessage != null)
                  Container(
                    margin: const EdgeInsets.only(bottom: 12),
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: Colors.redAccent.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Column(
                      children: [
                        Text(
                          _errorMessage!,
                          style: GoogleFonts.outfit(color: Colors.redAccent, fontSize: 12),
                          textAlign: TextAlign.center,
                        ),
                        if (_needsEmailVerifyFromLogin && _pendingOtpEmail.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          TextButton(
                            onPressed: () => setState(() {
                              _autoSendSignupOtp = true;
                              _step = _AuthStep.signupOtp;
                              _errorMessage = null;
                              _needsEmailVerifyFromLogin = false;
                            }),
                            child: const Text(
                              'Send & enter 6-digit verification code',
                              style: TextStyle(color: Color(0xFFC084FC), fontSize: 12, fontWeight: FontWeight.w600),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),

                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 200),
                  child: _tabController.index == 0
                      ? _buildSignInForm()
                      : _buildSignUpForm(),
                ),
                TurnstileCaptchaWidget(
                  controller: _captchaCtrl,
                  onTokenChanged: (t) => _captchaToken = t,
                ),

                const SizedBox(height: 12),

                // Continue as Guest Option
                Center(
                  child: TextButton(
                    onPressed: () async {
                      await AuthManager.loginAsGuest();
                      if (context.mounted) Navigator.pop(context);
                    },
                    child: Text(
                      'Continue in Guest Mode',
                      style: GoogleFonts.outfit(color: Colors.white38, fontSize: 13),
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  },
);
  }

  Widget _buildSignInForm() {
    return Column(
      key: const ValueKey('signin_form'),
      mainAxisSize: MainAxisSize.min,
      children: [
        _buildTextField(_loginEmailCtrl, 'Email Address', Icons.email_outlined),
        const SizedBox(height: 12),
        _buildTextField(_loginPassCtrl, 'Password', Icons.lock_outline, isPassword: true),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton(
            onPressed: _isLoading
                ? null
                : () => setState(() {
                      _pendingOtpEmail = _loginEmailCtrl.text.trim();
                      _step = _AuthStep.forgotPassword;
                      _errorMessage = null;
                      _needsEmailVerifyFromLogin = false;
                    }),
            child: const Text(
              'Forgot password?',
              style: TextStyle(color: Color(0xFFC084FC), fontSize: 12, fontWeight: FontWeight.w600),
            ),
          ),
        ),
        const SizedBox(height: 4),
        SizedBox(
          width: double.infinity,
          height: 48,
          child: ElevatedButton(
            onPressed: _isLoading ? null : _handleLogin,
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF9333EA),
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
              shadowColor: const Color(0xFF9333EA).withValues(alpha: 0.4),
              elevation: 4,
            ),
            child: _isLoading
                ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                : Text('Sign In', style: GoogleFonts.outfit(fontWeight: FontWeight.bold, fontSize: 15)),
          ),
        ),
      ],
    );
  }

  Widget _buildSignUpForm() {
    return Column(
      key: const ValueKey('signup_form'),
      mainAxisSize: MainAxisSize.min,
      children: [
        _buildTextField(_regUsernameCtrl, 'Username', Icons.person_outline),
        const SizedBox(height: 8),
        _buildTextField(_regEmailCtrl, 'Email Address', Icons.email_outlined),
        const SizedBox(height: 8),
        _buildTextField(_regPassCtrl, 'Password', Icons.lock_outline, isPassword: true),
        const SizedBox(height: 14),
        SizedBox(
          width: double.infinity,
          height: 48,
          child: ElevatedButton(
            onPressed: _isLoading ? null : _handleRegister,
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF9333EA),
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
              shadowColor: const Color(0xFF9333EA).withValues(alpha: 0.4),
              elevation: 4,
            ),
            child: _isLoading
                ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                : Text('Create Account', style: GoogleFonts.outfit(fontWeight: FontWeight.bold, fontSize: 15)),
          ),
        ),
      ],
    );
  }

  Widget _buildTabButton(String label, int index) {
    final active = _tabController.index == index;
    return Expanded(
      child: GestureDetector(
        onTap: () { if (!active) _tabController.animateTo(index); },
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
          decoration: BoxDecoration(
            color: active ? const Color(0xFF9333EA) : Colors.transparent,
            borderRadius: BorderRadius.circular(20),
            boxShadow: active ? [BoxShadow(color: const Color(0xFF9333EA).withValues(alpha: 0.4), blurRadius: 10, offset: const Offset(0, 2))] : null,
          ),
          child: Center(
            child: Text(label, style: GoogleFonts.outfit(color: active ? Colors.white : Colors.white60, fontWeight: FontWeight.bold, fontSize: 14)),
          ),
        ),
      ),
    );
  }

  Widget _buildTextField(TextEditingController controller, String hint, IconData icon, {bool isPassword = false}) {
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF0D0B14),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.white12),
      ),
      child: TextField(
        controller: controller,
        obscureText: isPassword,
        style: GoogleFonts.outfit(color: Colors.white, fontSize: 14),
        decoration: InputDecoration(
          prefixIcon: Icon(icon, color: Colors.white38, size: 20),
          hintText: hint,
          hintStyle: GoogleFonts.outfit(color: Colors.white30, fontSize: 13),
          border: InputBorder.none,
          contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
        ),
      ),
    );
  }
}
