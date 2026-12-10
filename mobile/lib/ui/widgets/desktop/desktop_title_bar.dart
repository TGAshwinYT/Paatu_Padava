import 'package:flutter/material.dart';
import 'package:window_manager/window_manager.dart';
import '../../../platform/desktop_bootstrap.dart';
import '../../theme/app_theme.dart';
import 'desktop_nav_controller.dart';

/// 40px frameless BloomeeTunes-style desktop title bar with drag-to-move,
/// Back/Forward history, centered `Ctrl+K` search pill, and window controls.
class DesktopTitleBar extends StatelessWidget {
  final DesktopNavController navController;
  final TextEditingController searchController;
  final FocusNode searchFocusNode;

  const DesktopTitleBar({
    super.key,
    required this.navController,
    required this.searchController,
    required this.searchFocusNode,
  });

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: Container(
        height: 44,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: AppColors.surfaceDark,
          border: Border(
            bottom: BorderSide(color: Colors.white.withValues(alpha: 0.06)),
          ),
        ),
        child: Row(
          children: [
            ValueListenableBuilder<bool>(
              valueListenable: navController.canGoBack,
              builder: (_, canBack, __) => IconButton(
                tooltip: 'Back',
                icon: Icon(
                  Icons.arrow_back_ios_new_rounded,
                  size: 16,
                  color: canBack ? AppColors.textWhite : AppColors.textMuted,
                ),
                onPressed: canBack ? navController.goBack : null,
              ),
            ),
            ValueListenableBuilder<bool>(
              valueListenable: navController.canGoForward,
              builder: (_, canFwd, __) => IconButton(
                tooltip: 'Forward',
                icon: Icon(
                  Icons.arrow_forward_ios_rounded,
                  size: 16,
                  color: canFwd ? AppColors.textWhite : AppColors.textMuted,
                ),
                onPressed: canFwd ? navController.goForward : null,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: DragToMoveArea(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 420),
                    child: SizedBox(
                      height: 32,
                      child: TextField(
                        controller: searchController,
                        focusNode: searchFocusNode,
                        style: const TextStyle(color: AppColors.textWhite, fontSize: 12.5),
                        textInputAction: TextInputAction.search,
                        onSubmitted: navController.submitSearch,
                        decoration: InputDecoration(
                          hintText: 'Search songs, artists, albums (Ctrl+K)',
                          hintStyle: const TextStyle(color: AppColors.textMuted, fontSize: 12),
                          prefixIcon: const Icon(Icons.search_rounded, size: 17, color: AppColors.textMuted),
                          filled: true,
                          fillColor: AppColors.surfaceElevated,
                          contentPadding: const EdgeInsets.symmetric(vertical: 0, horizontal: 12),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(16),
                            borderSide: BorderSide.none,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            if (DesktopBootstrap.isDesktop) ...[
              _WindowButton(
                tooltip: 'Minimize',
                icon: Icons.remove_rounded,
                onPressed: () => windowManager.minimize(),
              ),
              _WindowButton(
                tooltip: 'Maximize / Restore',
                icon: Icons.crop_square_rounded,
                iconSize: 15,
                onPressed: () async {
                  if (await windowManager.isMaximized()) {
                    await windowManager.unmaximize();
                  } else {
                    await windowManager.maximize();
                  }
                },
              ),
              _WindowButton(
                tooltip: 'Close to Tray',
                icon: Icons.close_rounded,
                hoverColor: const Color(0xFFE11D48),
                onPressed: () => windowManager.hide(),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _WindowButton extends StatefulWidget {
  final String tooltip;
  final IconData icon;
  final double iconSize;
  final Color? hoverColor;
  final VoidCallback onPressed;

  const _WindowButton({
    required this.tooltip,
    required this.icon,
    this.iconSize = 17,
    this.hoverColor,
    required this.onPressed,
  });

  @override
  State<_WindowButton> createState() => _WindowButtonState();
}

class _WindowButtonState extends State<_WindowButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          onTap: widget.onPressed,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            width: 34,
            height: 28,
            margin: const EdgeInsets.only(left: 4),
            decoration: BoxDecoration(
              color: _hovered
                  ? (widget.hoverColor ?? Colors.white.withValues(alpha: 0.10))
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Icon(widget.icon, size: widget.iconSize, color: AppColors.textWhite),
          ),
        ),
      ),
    );
  }
}
