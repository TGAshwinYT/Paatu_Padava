import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../../services/auth/auth_manager.dart';
import '../../screens/onboarding_screen.dart';

/// Profile card displayed inside [AuthDialog] when the user is signed in.
class AuthSignedInProfileCard extends StatelessWidget {
  final AuthUser currentUser;

  const AuthSignedInProfileCard({
    super.key,
    required this.currentUser,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            CircleAvatar(
              radius: 28,
              backgroundColor: const Color(0xFF9333EA),
              child: Text(
                currentUser.username.isNotEmpty
                    ? currentUser.username[0].toUpperCase()
                    : 'U',
                style: const TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.bold,
                  color: Colors.white,
                ),
              ),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    currentUser.username,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.outfit(
                      color: Colors.white,
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  Text(
                    currentUser.email,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.outfit(color: Colors.white54, fontSize: 13),
                  ),
                  if (currentUser.preferredLanguages.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        'Languages: ${currentUser.preferredLanguages.join(", ")}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.outfit(
                          color: const Color(0xFF1DB954),
                          fontSize: 11,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 20),
        OutlinedButton.icon(
          onPressed: () {
            Navigator.pop(context);
            Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const OnboardingScreen()),
            );
          },
          icon: const Icon(Icons.tune_rounded, color: Color(0xFF1DB954), size: 18),
          label: Text(
            'Edit Music Taste (Languages & Artists)',
            style: GoogleFonts.outfit(color: Colors.white),
          ),
          style: OutlinedButton.styleFrom(
            side: BorderSide(color: const Color(0xFF1DB954).withValues(alpha: 0.4)),
            padding: const EdgeInsets.symmetric(vertical: 13),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          ),
        ),
        const SizedBox(height: 10),
        ElevatedButton.icon(
          onPressed: () async {
            await AuthManager.logout();
            if (context.mounted) Navigator.pop(context);
          },
          icon: const Icon(Icons.logout, color: Colors.white70, size: 18),
          label: Text('Sign Out', style: GoogleFonts.outfit(color: Colors.white)),
          style: ElevatedButton.styleFrom(
            backgroundColor: Colors.redAccent.withValues(alpha: 0.2),
            padding: const EdgeInsets.symmetric(vertical: 14),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            elevation: 0,
          ),
        ),
      ],
    );
  }
}
