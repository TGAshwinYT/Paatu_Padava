import 'package:flutter/material.dart';
import '../../../domain/models/song.dart';
import '../../theme/app_theme.dart';

/// Displays Spotify-style auto-correction notice with exact-query override,
/// or fallback "Did you mean" prompt when auto-correction was not triggered.
class SearchCorrectionBanner extends StatelessWidget {
  final String? autoCorrectedTo;
  final String? autoCorrectedFrom;
  final String? didYouMean;
  final void Function(String originalQuery)? onSearchExactTap;
  final void Function(String suggestion) onDidYouMeanTap;

  const SearchCorrectionBanner({
    super.key,
    this.autoCorrectedTo,
    this.autoCorrectedFrom,
    this.didYouMean,
    this.onSearchExactTap,
    required this.onDidYouMeanTap,
  });

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;

    if (autoCorrectedTo != null && autoCorrectedFrom != null) {
      final cleanTo = Song.sanitize(autoCorrectedTo!);
      final cleanFrom = Song.sanitize(autoCorrectedFrom!);
      return Container(
        margin: const EdgeInsets.fromLTRB(16, 4, 16, 8),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        decoration: BoxDecoration(
          color: AppColors.surfaceElevated,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: AppColors.surfaceBorder),
        ),
        child: Row(
          children: [
            const Icon(Icons.auto_fix_high_rounded, color: AppColors.electricCyan, size: 18),
            const SizedBox(width: 8),
            Expanded(
              child: InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: () => onSearchExactTap?.call(cleanFrom),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text.rich(
                    TextSpan(
                      text: 'Showing results for ',
                      style: textTheme.bodySmall?.copyWith(color: AppColors.textSecondary),
                      children: [
                        TextSpan(
                          text: cleanTo,
                          style: textTheme.bodySmall?.copyWith(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        TextSpan(
                          text: ' · Search instead for ',
                          style: textTheme.bodySmall?.copyWith(color: AppColors.textSecondary),
                        ),
                        TextSpan(
                          text: cleanFrom,
                          style: textTheme.bodySmall?.copyWith(
                            color: AppColors.electricCyan,
                            fontWeight: FontWeight.w600,
                            decoration: TextDecoration.underline,
                          ),
                        ),
                      ],
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    }

    if (didYouMean == null) return const SizedBox.shrink();
    final cleanSuggestion = Song.sanitize(didYouMean!);
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      decoration: BoxDecoration(
        color: AppColors.surfaceElevated,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.surfaceBorder),
      ),
      child: Row(
        children: [
          const Icon(Icons.search_rounded, color: AppColors.neonViolet, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () => onDidYouMeanTap(cleanSuggestion),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text.rich(
                  TextSpan(
                    text: 'Did you mean: ',
                    style: textTheme.bodySmall?.copyWith(color: AppColors.textSecondary),
                    children: [
                      TextSpan(
                        text: cleanSuggestion,
                        style: textTheme.bodySmall?.copyWith(
                          color: Colors.white,
                          fontWeight: FontWeight.bold,
                          decoration: TextDecoration.underline,
                        ),
                      ),
                    ],
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
