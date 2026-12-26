import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:paatu_padava_mobile/services/platform/announcements_service.dart';
import 'package:paatu_padava_mobile/services/storage/sync_manager.dart';
import 'package:paatu_padava_mobile/ui/screens/notifications_screen.dart';
import 'package:paatu_padava_mobile/ui/widgets/sync_status_indicator.dart';

void main() {
  late Directory tempDir;

  setUpAll(() {
    tempDir = Directory.systemTemp.createTempSync('notifications_test_hive_');
    Hive.init(tempDir.path);
  });

  tearDownAll(() async {
    await Hive.close();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  tearDown(() {
    AnnouncementsService.resetForTest();
    SyncManager.syncStatusNotifier.value = SyncStatus.idle;
    SyncManager.syncErrorNotifier.value = null;
  });

  testWidgets('SyncStatusIndicator shows unread dot and opens NotificationsScreen',
      (tester) async {
    AnnouncementsService.resetForTest(
      items: const [
        AppAnnouncement(
          id: 'a1',
          tag: 'UPDATE',
          title: 'Version 3.2 is live',
          body: 'Enjoy smoother crossfade and instant skips.',
        ),
      ],
    );

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          appBar: PreferredSize(
            preferredSize: Size.fromHeight(56),
            child: Center(child: SyncStatusIndicator()),
          ),
          body: SizedBox.shrink(),
        ),
      ),
    );

    expect(find.byKey(const ValueKey('sync_bell_badge_dot')), findsOneWidget);

    await tester.tap(find.byType(SyncStatusIndicator));
    await tester.pumpAndSettle();

    expect(find.byType(NotificationsScreen), findsOneWidget);
    expect(find.text('Version 3.2 is live'), findsOneWidget);
    expect(find.text('Sync now'), findsOneWidget);
  });

  testWidgets('SyncStatusIndicator shows spinner while syncing and badge on error',
      (tester) async {
    SyncManager.syncStatusNotifier.value = SyncStatus.syncing;

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: Center(child: SyncStatusIndicator())),
      ),
    );
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    SyncManager.syncStatusNotifier.value = SyncStatus.error;
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byKey(const ValueKey('sync_bell_badge_dot')), findsOneWidget);
  });

  testWidgets('NotificationsScreen shows empty state when no announcements exist',
      (tester) async {
    AnnouncementsService.resetForTest(items: const []);

    await tester.pumpWidget(
      const MaterialApp(home: NotificationsScreen()),
    );
    await tester.pump();

    expect(find.text('You are all caught up'), findsOneWidget);
    expect(find.text('Sync now'), findsOneWidget);
  });
}
