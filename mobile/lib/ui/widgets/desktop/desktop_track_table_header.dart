import 'package:flutter/material.dart';

/// Reusable column header row for desktop track tables.
class DesktopTrackTableHeader extends StatelessWidget {
  final bool onHasRemove;
  final EdgeInsetsGeometry padding;

  const DesktopTrackTableHeader({
    super.key,
    this.onHasRemove = false,
    this.padding = const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
  });

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final showAlbum = constraints.maxWidth >= 680;
        final showSource = constraints.maxWidth >= 860;
        const headerStyle = TextStyle(
          color: Color(0xFF94A3B8),
          fontSize: 11,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.7,
        );
        return Container(
          padding: padding,
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(color: Colors.white.withValues(alpha: 0.08)),
            ),
          ),
          child: Row(
            children: [
              const SizedBox(
                width: 38,
                child: Text('#', textAlign: TextAlign.center, style: headerStyle),
              ),
              const SizedBox(width: 8),
              const Expanded(flex: 5, child: Text('TITLE', style: headerStyle)),
              if (showAlbum) ...[
                const SizedBox(width: 12),
                const Expanded(flex: 3, child: Text('ALBUM', style: headerStyle)),
              ],
              if (showSource) ...[
                const SizedBox(width: 12),
                const SizedBox(
                  width: 58,
                  child: Text('SRC', textAlign: TextAlign.center, style: headerStyle),
                ),
              ],
              const SizedBox(width: 12),
              const SizedBox(
                width: 54,
                child: Icon(Icons.schedule_rounded, size: 15, color: Color(0xFF94A3B8)),
              ),
              SizedBox(width: onHasRemove ? 96 : 68),
            ],
          ),
        );
      },
    );
  }
}
