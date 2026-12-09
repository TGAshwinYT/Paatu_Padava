import 'package:flutter/material.dart';
import '../../theme/app_theme.dart';
import 'desktop_shell_scope.dart';

/// Wraps horizontal carousels on desktop with smooth left/right scroll buttons
/// (`300ms` `Curves.easeOutCubic`) so laptop users never have to drag-scroll.
class DesktopCarouselWrapper extends StatefulWidget {
  final Widget Function(ScrollController controller) builder;
  final double scrollStep;

  const DesktopCarouselWrapper({
    super.key,
    required this.builder,
    this.scrollStep = 380.0,
  });

  @override
  State<DesktopCarouselWrapper> createState() => _DesktopCarouselWrapperState();
}

class _DesktopCarouselWrapperState extends State<DesktopCarouselWrapper> {
  final ScrollController _controller = ScrollController();
  bool _hovered = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _scrollBy(double delta) {
    if (!_controller.hasClients) return;
    final pos = _controller.position;
    final target = (_controller.offset + delta).clamp(0.0, pos.maxScrollExtent);
    final disableAnim = MediaQuery.disableAnimationsOf(context);
    if (disableAnim) {
      _controller.jumpTo(target);
    } else {
      _controller.animateTo(
        target,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOutCubic,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final child = widget.builder(_controller);
    if (DesktopShellScope.maybeOf(context) == null) return child;

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Stack(
        alignment: Alignment.center,
        children: [
          child,
          Positioned(
            left: 4,
            child: _ScrollArrowButton(
              icon: Icons.chevron_left_rounded,
              visible: _hovered,
              onPressed: () => _scrollBy(-widget.scrollStep),
            ),
          ),
          Positioned(
            right: 4,
            child: _ScrollArrowButton(
              icon: Icons.chevron_right_rounded,
              visible: _hovered,
              onPressed: () => _scrollBy(widget.scrollStep),
            ),
          ),
        ],
      ),
    );
  }
}

class _ScrollArrowButton extends StatelessWidget {
  final IconData icon;
  final bool visible;
  final VoidCallback onPressed;

  const _ScrollArrowButton({
    required this.icon,
    required this.visible,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      ignoring: !visible,
      child: AnimatedOpacity(
        duration: const Duration(milliseconds: 150),
        opacity: visible ? 1.0 : 0.0,
        child: Material(
          color: AppColors.surfaceElevated.withValues(alpha: 0.92),
          shape: const CircleBorder(),
          elevation: 4,
          child: InkWell(
            customBorder: const CircleBorder(),
            mouseCursor: SystemMouseCursors.click,
            onTap: onPressed,
            child: Padding(
              padding: const EdgeInsets.all(6),
              child: Icon(icon, color: AppColors.textWhite, size: 22),
            ),
          ),
        ),
      ),
    );
  }
}
