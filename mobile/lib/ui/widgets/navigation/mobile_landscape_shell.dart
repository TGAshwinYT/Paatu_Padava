import 'package:flutter/material.dart';
import '../mini_player.dart';

/// SafeArea-aware landscape navigation shell for phones (`shortestSide < 600`).
class MobileLandscapeShell extends StatelessWidget {
  final int currentIndex;
  final ValueChanged<int> onDestinationSelected;
  final List<Widget> screens;
  final Widget? offlineBanner;

  const MobileLandscapeShell({
    super.key,
    required this.currentIndex,
    required this.onDestinationSelected,
    required this.screens,
    this.offlineBanner,
  });

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0D0B14),
      body: SafeArea(
        child: Row(
          children: [
            Container(
              decoration: BoxDecoration(
                color: const Color(0xFF161224),
                border: Border(
                  right: BorderSide(
                    color: Colors.white.withValues(alpha: 0.06),
                    width: 1,
                  ),
                ),
              ),
              child: NavigationRail(
                selectedIndex: currentIndex,
                onDestinationSelected: onDestinationSelected,
                backgroundColor: Colors.transparent,
                minWidth: 68,
                labelType: NavigationRailLabelType.all,
                indicatorColor: const Color(0xFFA855F7).withValues(alpha: 0.22),
                selectedIconTheme: const IconThemeData(
                  color: Color(0xFFA855F7),
                  size: 22,
                ),
                unselectedIconTheme: const IconThemeData(
                  color: Color(0xFF64748B),
                  size: 22,
                ),
                selectedLabelTextStyle: const TextStyle(
                  color: Color(0xFFA855F7),
                  fontWeight: FontWeight.bold,
                  fontSize: 11,
                ),
                unselectedLabelTextStyle: const TextStyle(
                  color: Color(0xFF64748B),
                  fontSize: 11,
                ),
                destinations: const [
                  NavigationRailDestination(
                    icon: Icon(Icons.home_outlined),
                    selectedIcon: Icon(Icons.home_rounded),
                    label: Text('Home'),
                  ),
                  NavigationRailDestination(
                    icon: Icon(Icons.search_outlined),
                    selectedIcon: Icon(Icons.search_rounded),
                    label: Text('Search'),
                  ),
                  NavigationRailDestination(
                    icon: Icon(Icons.library_music_outlined),
                    selectedIcon: Icon(Icons.library_music_rounded),
                    label: Text('Library'),
                  ),
                ],
              ),
            ),
            Expanded(
              child: Column(
                children: [
                  if (offlineBanner != null) offlineBanner!,
                  Expanded(
                    child: Stack(
                      children: [
                        IndexedStack(
                          index: currentIndex,
                          children: screens,
                        ),
                        const Positioned(
                          left: 0,
                          right: 0,
                          bottom: 0,
                          child: MiniPlayer(hasBottomNav: false),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
