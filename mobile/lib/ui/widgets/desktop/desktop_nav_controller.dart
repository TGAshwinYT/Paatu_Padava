import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

class _NavHistoryEntry {
  final String tabId;
  final WidgetBuilder? builder;
  const _NavHistoryEntry(this.tabId, [this.builder]);
}

/// Coordinates tab switching, nested `Navigator` detail pushes, and
/// browser-style Back/Forward history inside `DesktopShell`.
class DesktopNavController {
  final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();
  final ValueNotifier<String> activeTabNotifier = ValueNotifier<String>('home');
  final ValueNotifier<bool> canGoBackNotifier = ValueNotifier<bool>(false);
  final ValueNotifier<bool> canGoForwardNotifier = ValueNotifier<bool>(false);
  final ValueNotifier<String> searchQueryNotifier = ValueNotifier<String>('');

  final List<_NavHistoryEntry> _backStack = [_NavHistoryEntry('home')];
  int _cursor = 0;
  bool _isTraversing = false;

  ValueListenable<bool> get canGoBack => canGoBackNotifier;
  ValueListenable<bool> get canGoForward => canGoForwardNotifier;

  void _syncFlags() {
    canGoBackNotifier.value = _cursor > 0;
    canGoForwardNotifier.value = _cursor < _backStack.length - 1;
  }

  static const int _maxHistoryEntries = 50;

  void _record(_NavHistoryEntry entry) {
    if (_isTraversing) return;
    if (_cursor < _backStack.length - 1) {
      _backStack.removeRange(_cursor + 1, _backStack.length);
    }
    final current = _backStack[_cursor];
    if (entry.builder == null && current.builder == null && current.tabId == entry.tabId) {
      return;
    }
    _backStack.add(entry);
    if (_backStack.length > _maxHistoryEntries) {
      _backStack.removeAt(0);
    }
    _cursor = _backStack.length - 1;
    _syncFlags();
  }

  void selectTab(String tabId) {
    _record(_NavHistoryEntry(tabId));
    activeTabNotifier.value = tabId;
    navigatorKey.currentState?.popUntil((route) => route.isFirst);
  }

  void submitSearch(String query) {
    if (searchQueryNotifier.value == query) {
      searchQueryNotifier.value = '';
    }
    searchQueryNotifier.value = query;
    selectTab('search');
  }

  Future<T?> pushRoute<T>(WidgetBuilder builder) async {
    final nav = navigatorKey.currentState;
    if (nav == null) return null;
    _record(_NavHistoryEntry(activeTabNotifier.value, builder));
    return nav.push<T>(
      PageRouteBuilder<T>(
        pageBuilder: (context, _, __) => builder(context),
        transitionDuration: const Duration(milliseconds: 160),
        reverseTransitionDuration: const Duration(milliseconds: 140),
        transitionsBuilder: (_, anim, __, child) => FadeTransition(
          opacity: CurvedAnimation(parent: anim, curve: Curves.easeOutCubic),
          child: child,
        ),
      ),
    );
  }

  void goBack() {
    if (_cursor <= 0) return;
    _isTraversing = true;
    try {
      _cursor--;
      _applyEntry(_backStack[_cursor]);
      _syncFlags();
    } finally {
      _isTraversing = false;
    }
  }

  void goForward() {
    if (_cursor >= _backStack.length - 1) return;
    _isTraversing = true;
    try {
      _cursor++;
      _applyEntry(_backStack[_cursor]);
      _syncFlags();
    } finally {
      _isTraversing = false;
    }
  }

  void _applyEntry(_NavHistoryEntry entry) {
    activeTabNotifier.value = entry.tabId;
    final nav = navigatorKey.currentState;
    if (nav == null) return;
    nav.popUntil((route) => route.isFirst);
    if (entry.builder != null) {
      nav.push(
        MaterialPageRoute(builder: entry.builder!),
      );
    }
  }

  void dispose() {
    activeTabNotifier.dispose();
    canGoBackNotifier.dispose();
    canGoForwardNotifier.dispose();
    searchQueryNotifier.dispose();
  }
}
