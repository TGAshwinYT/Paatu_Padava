import 'package:flutter/material.dart';
import '../../theme/app_dimensions.dart';
import 'desktop_nav_controller.dart';

/// Inherited scope exposing the active [DesktopLayoutTier] and
/// [DesktopNavController] to center-pane descendants, ensuring center-pane
/// `MediaQuery.size` overrides never misclassify narrow desktop panes as mobile.
class DesktopShellScope extends InheritedWidget {
  final DesktopLayoutTier tier;
  final DesktopNavController? navController;

  const DesktopShellScope({
    super.key,
    required this.tier,
    this.navController,
    required super.child,
  });

  static DesktopShellScope? maybeOf(BuildContext context) {
    return context.dependOnInheritedWidgetOfExactType<DesktopShellScope>();
  }

  @override
  bool updateShouldNotify(DesktopShellScope oldWidget) {
    return tier != oldWidget.tier || navController != oldWidget.navController;
  }
}
