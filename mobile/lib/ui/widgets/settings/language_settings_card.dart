import 'package:flutter/material.dart';
import '../../../services/storage/settings_manager.dart';

class LanguageSettingsCard extends StatelessWidget {
  static const List<String> allLanguages = [
    'Tamil',
    'English',
    'Hindi',
    'Telugu',
    'Malayalam',
    'Kannada',
    'Punjabi',
    'Marathi',
    'Bengali',
    'Gujarati',
    'Bhojpuri',
    'Urdu',
    'Haryanvi',
    'Rajasthani',
    'Odia',
    'Assamese',
    'Spanish',
    'Korean',
  ];

  const LanguageSettingsCard({super.key});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xFF1A152B),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white.withValues(alpha: 0.06)),
      ),
      child: ValueListenableBuilder<List<String>>(
        valueListenable: SettingsManager.languagesNotifier,
        builder: (context, currentLangs, _) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Select your preferred music languages for smart recommendations and search boosting:',
                style: TextStyle(color: Color(0xFF94A3B8), fontSize: 13),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: allLanguages.map((lang) {
                  final langNorm = lang.trim().toLowerCase();
                  final isSelected = currentLangs
                      .any((l) => l.trim().toLowerCase() == langNorm);
                  return FilterChip(
                    label: Text(lang),
                    selected: isSelected,
                    selectedColor: const Color(0xFFA855F7),
                    backgroundColor: const Color(0xFF1E293B),
                    labelStyle: TextStyle(
                      color: isSelected ? Colors.white : Colors.white70,
                      fontSize: 12,
                      fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                    ),
                    checkmarkColor: Colors.white,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                    onSelected: (selected) {
                      final updated = List<String>.from(currentLangs);
                      if (selected) {
                        if (!updated.any((l) => l.trim().toLowerCase() == langNorm)) {
                          updated.add(lang);
                        }
                      } else {
                        if (updated.length > 1) {
                          updated.removeWhere((l) => l.trim().toLowerCase() == langNorm);
                        }
                      }
                      SettingsManager.setPreferredLanguages(updated);
                    },
                  );
                }).toList(),
              ),
              const SizedBox(height: 16),
              const Divider(color: Colors.white10),
              const SizedBox(height: 8),
              const Text(
                'Default Lyrics Display Mode:',
                style: TextStyle(color: Color(0xFF94A3B8), fontSize: 13),
              ),
              const SizedBox(height: 8),
              ValueListenableBuilder<String>(
                valueListenable: SettingsManager.lyricsPreferredLanguageNotifier,
                builder: (context, preferredLang, _) {
                  final isEnglish = preferredLang == 'english';
                  return Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      ChoiceChip(
                        label: const Text('Default / Native Script'),
                        selected: !isEnglish,
                        selectedColor: const Color(0xFFA855F7),
                        backgroundColor: const Color(0xFF1E293B),
                        labelStyle: TextStyle(
                          color: !isEnglish ? Colors.white : Colors.white70,
                          fontSize: 12,
                          fontWeight: !isEnglish ? FontWeight.bold : FontWeight.normal,
                        ),
                        onSelected: (val) {
                          if (val) SettingsManager.setLyricsPreferredLanguage('default');
                        },
                      ),
                      ChoiceChip(
                        label: const Text('Romanized English'),
                        selected: isEnglish,
                        selectedColor: const Color(0xFFA855F7),
                        backgroundColor: const Color(0xFF1E293B),
                        labelStyle: TextStyle(
                          color: isEnglish ? Colors.white : Colors.white70,
                          fontSize: 12,
                          fontWeight: isEnglish ? FontWeight.bold : FontWeight.normal,
                        ),
                        onSelected: (val) {
                          if (val) SettingsManager.setLyricsPreferredLanguage('english');
                        },
                      ),
                    ],
                  );
                },
              ),
            ],
          );
        },
      ),
    );
  }
}
