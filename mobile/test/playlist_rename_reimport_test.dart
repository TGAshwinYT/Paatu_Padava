import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:paatu_padava_mobile/domain/models/user_playlist.dart';
import 'package:paatu_padava_mobile/services/spotify/spotify_import_links.dart';

void main() {
  late Directory tempDir;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('playlist_rename_test_');
    Hive.init(tempDir.path);
  });

  tearDownAll(() async {
    await Hive.close();
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  test('UserPlaylist copyWith rename preserves externalSource and externalSourceId', () {
    final original = UserPlaylist(
      id: 'pl_1',
      title: 'Top Hits',
      createdAt: 1000,
      tracks: const [],
      externalSource: 'spotify',
      externalSourceId: '37i9dQZF1DXcBWIGoYBM5M',
    );

    final renamed = original.copyWith(title: 'My Custom Chill Mix');
    final roundTripped = UserPlaylist.fromMap(renamed.toMap());

    expect(roundTripped.title, equals('My Custom Chill Mix'));
    expect(roundTripped.externalSource, equals('spotify'));
    expect(roundTripped.externalSourceId, equals('37i9dQZF1DXcBWIGoYBM5M'));
  });

  test('SpotifyImportLinks.relinkPlaylistId preserves link after account UUID migration', () async {
    await SpotifyImportLinks.save(
      SpotifyImportLink(
        spotifyKey: 'playlist:37i9dQZF1DXcBWIGoYBM5M',
        playlistId: 'guest_uuid_1',
        importedKeys: const {'song_a', 'song_b'},
        updatedAt: 1000,
      ),
    );

    await SpotifyImportLinks.relinkPlaylistId('guest_uuid_1', 'account_uuid_2');

    final link = await SpotifyImportLinks.get('playlist:37i9dQZF1DXcBWIGoYBM5M');
    expect(link, isNotNull);
    expect(link!.playlistId, equals('account_uuid_2'));
    expect(link.importedKeys, containsAll(['song_a', 'song_b']));
  });
}
