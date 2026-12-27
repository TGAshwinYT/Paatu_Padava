import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Modular 6-digit email OTP verification step used for signup confirmation
/// and forgot-password recovery. Survives 360dp phones at text scale 1.5.
class OtpVerificationStep extends StatefulWidget {
  final String email;
  final String title;
  final String subtitle;
  final String submitLabel;
  final bool showNewPasswordField;
  final bool isLoading;
  final String? errorMessage;
  final Future<void> Function(String code, String? newPassword) onVerify;
  final Future<bool> Function() onResend;
  final VoidCallback onChangeEmail;

  const OtpVerificationStep({
    super.key,
    required this.email,
    required this.title,
    required this.subtitle,
    required this.submitLabel,
    required this.onVerify,
    required this.onResend,
    required this.onChangeEmail,
    this.showNewPasswordField = false,
    this.isLoading = false,
    this.errorMessage,
  });

  @override
  State<OtpVerificationStep> createState() => _OtpVerificationStepState();
}

class _OtpVerificationStepState extends State<OtpVerificationStep> {
  final TextEditingController _codeCtrl = TextEditingController();
  final TextEditingController _newPassCtrl = TextEditingController();
  Timer? _cooldownTimer;
  int _cooldownSeconds = 60;
  bool _resending = false;
  bool _obscurePassword = true;

  @override
  void initState() {
    super.initState();
    _startCooldown();
  }

  @override
  void dispose() {
    _cooldownTimer?.cancel();
    _codeCtrl.dispose();
    _newPassCtrl.dispose();
    super.dispose();
  }

  void _startCooldown() {
    _cooldownTimer?.cancel();
    setState(() => _cooldownSeconds = 60);
    _cooldownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      if (_cooldownSeconds <= 1) {
        timer.cancel();
        setState(() => _cooldownSeconds = 0);
      } else {
        setState(() => _cooldownSeconds--);
      }
    });
  }

  Future<void> _handleResend() async {
    if (_cooldownSeconds > 0 || _resending || widget.isLoading) return;
    setState(() => _resending = true);
    try {
      final sent = await widget.onResend();
      if (mounted && sent) _startCooldown();
    } finally {
      if (mounted) setState(() => _resending = false);
    }
  }

  void _submit() {
    if (widget.isLoading) return;
    final code = _codeCtrl.text.replaceAll(RegExp(r'\D'), '');
    final newPass = widget.showNewPasswordField ? _newPassCtrl.text.trim() : null;
    widget.onVerify(code, newPass);
  }

  @override
  Widget build(BuildContext context) {
    final canResend = _cooldownSeconds == 0 && !_resending && !widget.isLoading;

    return Column(
      key: ValueKey('otp_step_${widget.showNewPasswordField}'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Center(
          child: Container(
            width: 52,
            height: 52,
            decoration: BoxDecoration(
              color: const Color(0xFF9333EA).withValues(alpha: 0.16),
              shape: BoxShape.circle,
              border: Border.all(color: const Color(0xFF9333EA).withValues(alpha: 0.4)),
            ),
            child: const Icon(Icons.mark_email_read_outlined, color: Color(0xFFC084FC), size: 26),
          ),
        ),
        const SizedBox(height: 12),
        Text(
          widget.title,
          textAlign: TextAlign.center,
          style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 6),
        Text(
          widget.subtitle,
          textAlign: TextAlign.center,
          style: const TextStyle(color: Colors.white60, fontSize: 12.5, height: 1.4),
        ),
        const SizedBox(height: 4),
        Text(
          widget.email,
          textAlign: TextAlign.center,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(color: Color(0xFFC084FC), fontSize: 13, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 16),
        if (widget.errorMessage != null)
          Container(
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Colors.redAccent.withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(
              widget.errorMessage!,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.redAccent, fontSize: 12),
            ),
          ),
        Container(
          decoration: BoxDecoration(
            color: const Color(0xFF0D0B14),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: Colors.white12),
          ),
          child: TextField(
            controller: _codeCtrl,
            keyboardType: TextInputType.number,
            textAlign: TextAlign.center,
            maxLength: 6,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            autofillHints: const [AutofillHints.oneTimeCode],
            style: const TextStyle(
              color: Colors.white,
              fontSize: 22,
              fontWeight: FontWeight.bold,
              letterSpacing: 8,
            ),
            decoration: const InputDecoration(
              counterText: '',
              hintText: '••••••',
              hintStyle: TextStyle(color: Colors.white24, letterSpacing: 8),
              border: InputBorder.none,
              contentPadding: EdgeInsets.symmetric(horizontal: 14, vertical: 14),
            ),
            onChanged: (value) {
              if (!widget.showNewPasswordField && value.length == 6 && !widget.isLoading) {
                _submit();
              }
            },
          ),
        ),
        if (widget.showNewPasswordField) ...[
          const SizedBox(height: 10),
          Container(
            decoration: BoxDecoration(
              color: const Color(0xFF0D0B14),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: Colors.white12),
            ),
            child: TextField(
              controller: _newPassCtrl,
              obscureText: _obscurePassword,
              style: const TextStyle(color: Colors.white, fontSize: 14),
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.lock_outline, color: Colors.white38, size: 20),
                suffixIcon: IconButton(
                  icon: Icon(
                    _obscurePassword ? Icons.visibility_off_outlined : Icons.visibility_outlined,
                    color: Colors.white38,
                    size: 18,
                  ),
                  onPressed: () => setState(() => _obscurePassword = !_obscurePassword),
                ),
                hintText: 'New password (8+ chars, letter & number)',
                hintStyle: const TextStyle(color: Colors.white30, fontSize: 12.5),
                border: InputBorder.none,
                contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
              ),
            ),
          ),
        ],
        const SizedBox(height: 16),
        SizedBox(
          width: double.infinity,
          height: 48,
          child: ElevatedButton(
            onPressed: widget.isLoading ? null : _submit,
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF9333EA),
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            ),
            child: widget.isLoading
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2),
                  )
                : Text(
                    widget.submitLabel,
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                  ),
          ),
        ),
        const SizedBox(height: 10),
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          runSpacing: 4,
          children: [
            TextButton(
              onPressed: widget.isLoading ? null : widget.onChangeEmail,
              child: const Text(
                'Change email',
                style: TextStyle(color: Colors.white60, fontSize: 12.5),
              ),
            ),
            TextButton(
              onPressed: canResend ? _handleResend : null,
              child: Text(
                _resending
                    ? 'Sending...'
                    : (_cooldownSeconds > 0 ? 'Resend in ${_cooldownSeconds}s' : 'Resend code'),
                style: TextStyle(
                  color: canResend ? const Color(0xFFC084FC) : Colors.white30,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
