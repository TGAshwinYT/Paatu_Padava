import 'package:flutter/material.dart';
import 'package:window_manager/window_manager.dart';
import '../../../platform/desktop_bootstrap.dart';
import '../../theme/app_theme.dart';
import 'desktop_nav_controller.dart';

/// 44px frameless BloomeeTunes-style desktop title bar with drag-to-move,
/// Back/Forward history, and window controls.
class DesktopTitleBar extends StatelessWidget {
  final DesktopNavController navController;

  const DesktopTitleBar({
    super.key,
    required this.navController,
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
            const Expanded(
              child: DragToMoveArea(child: SizedBox.expand()),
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
                tooltip: DesktopBootstrap.isTrayReady ? 'Close to Tray' : 'Close',
                icon: Icons.close_rounded,
                hoverColor: const Color(0xFFE11D48),
                onPressed: () => DesktopBootstrap.handleCloseRequest(),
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
  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 34,
      height: 28,
      child: IconButton(
        padding: EdgeInsets.zero,
        tooltip: widget.tooltip,
        hoverColor: widget.hoverColor ?? Colors.white.withValues(alpha: 0.10),
        icon: Icon(widget.icon, size: widget.iconSize, color: AppColors.textWhite),
        onPressed: widget.onPressed,
      ),
    );
  }
}
