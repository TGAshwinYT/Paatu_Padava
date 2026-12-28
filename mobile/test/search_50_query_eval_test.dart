import 'package:flutter_test/flutter_test.dart';
import 'package:paatu_padava_mobile/domain/models/track_entity.dart';
import 'package:paatu_padava_mobile/services/search/lyrics_search_service.dart';

class _EvalCase {
  final String category;
  final String query;
  final String expectedId;
  const _EvalCase(this.category, this.query, this.expectedId);
}

void main() {
  final tracks = <({TrackEntity track, String lyrics, String? roman})>[
    (
      track: TrackEntity(id: 'ta_1', title: 'Enna Solla Pogirai', artist: 'Shankar Mahadevan', album: 'Kandukondain Kandukondain', duration: 360, coverUrl: '', source: 'saavn'),
      lyrics: '[00:12.00] என்ன சொல்ல போகிறாய்\n[00:18.00] சந்தனத் தென்றலை ஜன்னல்கள்',
      roman: '[00:12.00] enna solla pogirai\n[00:18.00] sandhanath thendralai jannalgal',
    ),
    (
      track: TrackEntity(id: 'ta_2', title: 'Munbe Vaa', artist: 'Shreya Ghoshal', album: 'Sillunu Oru Kaadhal', duration: 350, coverUrl: '', source: 'saavn'),
      lyrics: '[00:10.00] முன்பே வா என் அன்பே வா\n[00:16.00] ஊனே வா உயிரே வா',
      roman: '[00:10.00] munbe vaa en anbe vaa\n[00:16.00] oone vaa uyire vaa',
    ),
    (
      track: TrackEntity(id: 'ta_3', title: 'Vaseegara', artist: 'Bombay Jayashri', album: 'Minnale', duration: 299, coverUrl: '', source: 'saavn'),
      lyrics: '[00:14.00] வசீகரா என் நெஞ்சினிக்க\n[00:20.00] உன் பொன் மடியில் தூங்கினால்',
      roman: '[00:14.00] vaseegara en nenjinikka\n[00:20.00] un pon madiyil thoonginaal',
    ),
    (
      track: TrackEntity(id: 'ta_4', title: 'Uyire', artist: 'Hariharan', album: 'Bombay', duration: 430, coverUrl: '', source: 'saavn'),
      lyrics: '[00:15.00] உயிரே உயிரே வந்து என்னோடு கலந்துவிடு\n[00:22.00] உயிரே உயிரே என்னை உன்னோடு சேர்த்துவிடு',
      roman: '[00:15.00] uyire uyire vandhu ennodu kalandhuvidu\n[00:22.00] uyire uyire ennai unnodu serthuvidu',
    ),
    (
      track: TrackEntity(id: 'ta_5', title: 'Pachai Nirame', artist: 'Hariharan', album: 'Alaipayuthey', duration: 350, coverUrl: '', source: 'saavn'),
      lyrics: '[00:10.00] பச்சை நிறமே பச்சை நிறமே\n[00:17.00] இச்சை மூட்டும் பச்சை நிறமே',
      roman: '[00:10.00] pachai nirame pachai nirame\n[00:17.00] ichai moottum pachai nirame',
    ),
    (
      track: TrackEntity(id: 'ta_6', title: 'Kannathil Muthamittal', artist: 'Chinmayi', album: 'Kannathil Muthamittal', duration: 380, coverUrl: '', source: 'saavn'),
      lyrics: '[00:11.00] ஒரு தெய்வம் தந்த பூவே\n[00:19.00] கண்ணில் தேடல் என்ன தாயே',
      roman: '[00:11.00] oru deivam thandha poove\n[00:19.00] kannil thedal enna thaaye',
    ),
    (
      track: TrackEntity(id: 'ta_7', title: 'New York Nagaram', artist: 'A.R. Rahman', album: 'Sillunu Oru Kaadhal', duration: 375, coverUrl: '', source: 'saavn'),
      lyrics: '[00:13.00] நியூயார்க் நகரம் உறங்கும் நேரம்\n[00:21.00] தனிமை அடர்ந்தது',
      roman: '[00:13.00] new york nagaram urangum neram\n[00:21.00] thanimai adarndhadhu',
    ),
    (
      track: TrackEntity(id: 'ta_8', title: 'Nenjukkul Peidhidum', artist: 'Hariharan', album: 'Vaaranam Aayiram', duration: 365, coverUrl: '', source: 'saavn'),
      lyrics: '[00:12.00] நெஞ்சுக்குள் பெய்திடும் மாமழை\n[00:18.00] நீருக்குள் மூழ்கிடும் தாமரை',
      roman: '[00:12.00] nenjukkul peidhidum maamazhai\n[00:18.00] neerukkul moozhgidum thaamarai',
    ),
    (
      track: TrackEntity(id: 'ta_9', title: 'Anbae Peranbae', artist: 'Sid Sriram', album: 'NGK', duration: 270, coverUrl: '', source: 'saavn'),
      lyrics: '[00:14.00] அன்பே பேரன்பே நீ இல்லாமல் நானில்லை\n[00:20.00] என் சுவாசமும் உன் பெயரையே சொல்லும்',
      roman: '[00:14.00] anbae peranbae nee illaamal naanillai\n[00:20.00] en swaasamum un peyaraiye sollum',
    ),
    (
      track: TrackEntity(id: 'ta_10', title: 'Kaathalae Kaathalae', artist: 'Chinmayi', album: '96', duration: 193, coverUrl: '', source: 'saavn'),
      lyrics: '[00:08.00] காதலே காதலே தனிப்பெரும் துணையே\n[00:15.00] கூடவா கூடவா போதும் போதும்',
      roman: '[00:08.00] kaathalae kaathalae thanipperum thunaiye\n[00:15.00] koodavaa koodavaa podhum podhum',
    ),
    (
      track: TrackEntity(id: 'hi_1', title: 'Tum Hi Ho', artist: 'Arijit Singh', album: 'Aashiqui 2', duration: 262, coverUrl: '', source: 'saavn'),
      lyrics: 'हम तेरे बिन अब रह नहीं सकते\nतेरे बिना क्या वजूद मेरा',
      roman: 'hum tere bin ab reh nahi sakte\ntere bina kya wajood mera',
    ),
    (
      track: TrackEntity(id: 'hi_2', title: 'Channa Mereya', artist: 'Arijit Singh', album: 'Ae Dil Hai Mushkil', duration: 289, coverUrl: '', source: 'saavn'),
      lyrics: 'अच्छा चलता हूँ दुआओं में याद रखना\nमेरे ज़िक्र का जुबां पे स्वाद रखना',
      roman: 'achha chalta hoon duaon mein yaad rakhna\nmere zikr ka zubaan pe swaad rakhna',
    ),
    (
      track: TrackEntity(id: 'hi_3', title: 'Kesariya', artist: 'Arijit Singh', album: 'Brahmastra', duration: 268, coverUrl: '', source: 'saavn'),
      lyrics: 'केसरिया तेरा इश्क़ है पिया\nरंग जाऊं जो मैं हाथ लगाऊं',
      roman: 'kesariya tera ishq hai piya\nrang jaaun jo main haath lagaun',
    ),
    (
      track: TrackEntity(id: 'hi_4', title: 'Kal Ho Naa Ho', artist: 'Sonu Nigam', album: 'Kal Ho Naa Ho', duration: 321, coverUrl: '', source: 'saavn'),
      lyrics: 'हर घड़ी बदल रही है रूप ज़िंदगी\nछांव है कहीं कहीं है धूप ज़िंदगी',
      roman: 'har ghadi badal rahi hai roop zindagi\nchhaon hai kahin kahin hai dhoop zindagi',
    ),
    (
      track: TrackEntity(id: 'en_1', title: 'Blinding Lights', artist: 'The Weeknd', album: 'After Hours', duration: 200, coverUrl: '', source: 'saavn'),
      lyrics: 'I said ooh I am blinded by the lights\nNo I cannot sleep until I feel your touch',
      roman: null,
    ),
    (
      track: TrackEntity(id: 'en_2', title: 'Perfect', artist: 'Ed Sheeran', album: 'Divide', duration: 263, coverUrl: '', source: 'saavn'),
      lyrics: 'Baby I am dancing in the dark\nWith you between my arms barefoot on the grass',
      roman: null,
    ),
    (
      track: TrackEntity(id: 'en_3', title: 'Night Changes', artist: 'One Direction', album: 'Four', duration: 226, coverUrl: '', source: 'saavn'),
      lyrics: 'Just how fast the night changes\nEverything that you have ever dreamed of',
      roman: null,
    ),
    (
      track: TrackEntity(id: 'en_4', title: 'Shape of You', artist: 'Ed Sheeran', album: 'Divide', duration: 234, coverUrl: '', source: 'saavn'),
      lyrics: 'The club is not the best place to find a lover\nSo the bar is where I go',
      roman: null,
    ),
  ];

  // 50 real-style evaluation queries across Tamil, Tanglish, Hindi, English, typos, and multi-line hooks.
  const evalCases = <_EvalCase>[
    // Tamil native (10)
    _EvalCase('tamil', 'என்ன சொல்ல போகிறாய்', 'ta_1'),
    _EvalCase('tamil', 'சந்தனத் தென்றலை ஜன்னல்கள்', 'ta_1'),
    _EvalCase('tamil', 'முன்பே வா என் அன்பே', 'ta_2'),
    _EvalCase('tamil', 'வசீகரா என் நெஞ்சினிக்க', 'ta_3'),
    _EvalCase('tamil', 'உயிரே உயிரே வந்து என்னோடு', 'ta_4'),
    _EvalCase('tamil', 'பச்சை நிறமே', 'ta_5'),
    _EvalCase('tamil', 'ஒரு தெய்வம் தந்த பூவே', 'ta_6'),
    _EvalCase('tamil', 'நியூயார்க் நகரம் உறங்கும் நேரம்', 'ta_7'),
    _EvalCase('tamil', 'நெஞ்சுக்குள் பெய்திடும் மாமழை', 'ta_8'),
    _EvalCase('tamil', 'காதலே காதலே தனிப்பெரும் துணையே', 'ta_10'),
    // Tanglish (10)
    _EvalCase('tanglish', 'enna solla pogirai', 'ta_1'),
    _EvalCase('tanglish', 'munbe vaa en anbe', 'ta_2'),
    _EvalCase('tanglish', 'oone vaa uyire vaa', 'ta_2'),
    _EvalCase('tanglish', 'vaseegara en nenjinikka', 'ta_3'),
    _EvalCase('tanglish', 'pon madiyil thoonginaal', 'ta_3'),
    _EvalCase('tanglish', 'uyire vandhu ennodu', 'ta_4'),
    _EvalCase('tanglish', 'pachai nirame', 'ta_5'),
    _EvalCase('tanglish', 'oru deivam thandha poove', 'ta_6'),
    _EvalCase('tanglish', 'nenjukkul peidhidum maamazhai', 'ta_8'),
    _EvalCase('tanglish', 'anbae peranbae nee illaamal', 'ta_9'),
    // Hindi native + romanized (8)
    _EvalCase('hindi', 'हम तेरे बिन अब रह', 'hi_1'),
    _EvalCase('hindi', 'तेरे बिना क्या वजूद मेरा', 'hi_1'),
    _EvalCase('hindi', 'अच्छा चलता हूँ दुआओं', 'hi_2'),
    _EvalCase('hindi', 'केसरिया तेरा इश्क़', 'hi_3'),
    _EvalCase('hindi', 'हर घड़ी बदल रही', 'hi_4'),
    _EvalCase('hindi_roman', 'hum tere bin ab reh nahi sakte', 'hi_1'),
    _EvalCase('hindi_roman', 'achha chalta hoon duaon mein', 'hi_2'),
    _EvalCase('hindi_roman', 'kesariya tera ishq hai piya', 'hi_3'),
    // English + 2-line hooks (8)
    _EvalCase('english', 'blinded by the lights', 'en_1'),
    _EvalCase('english', 'dancing in the dark', 'en_2'),
    _EvalCase('english', 'barefoot on the grass', 'en_2'),
    _EvalCase('english', 'how fast the night changes', 'en_3'),
    _EvalCase('english', 'best place to find a lover', 'en_4'),
    _EvalCase('two_line', 'lights no i cannot sleep', 'en_1'),
    _EvalCase('two_line', 'dark with you between my arms', 'en_2'),
    _EvalCase('two_line', 'lover so the bar is where', 'en_4'),
    // Misspellings / partial words (7)
    _EvalCase('typo', 'enna sola pogirai', 'ta_1'),
    _EvalCase('typo', 'vasigara nenjinikka', 'ta_3'),
    _EvalCase('typo', 'nenjukul peidhidum mamazhai', 'ta_8'),
    _EvalCase('typo', 'katalae katalae thunaiye', 'ta_10'),
    _EvalCase('typo', 'blinded by the liht', 'en_1'),
    _EvalCase('typo', 'barefot on the gras', 'en_2'),
    _EvalCase('typo', 'kesaria tera ishq', 'hi_3'),
    // Cross-line / long 4+ word queries (7)
    _EvalCase('long_phrase', 'தென்றலை ஜன்னல்கள்', 'ta_1'),
    _EvalCase('long_phrase', 'en swaasamum un peyaraiye sollum', 'ta_9'),
    _EvalCase('long_phrase', 'new york nagaram urangum neram thanimai', 'ta_7'),
    _EvalCase('long_phrase', 'har ghadi badal rahi hai roop zindagi', 'hi_4'),
    _EvalCase('long_phrase', 'mere zikr ka zubaan pe swaad rakhna', 'hi_2'),
    _EvalCase('long_phrase', 'everything that you have ever dreamed of', 'en_3'),
    _EvalCase('long_phrase', 'koodavaa koodavaa podhum podhum', 'ta_10'),
  ];

  setUp(() {
    LyricsSearchService.instance.clear(clearPersistent: false);
    for (final item in tracks) {
      LyricsSearchService.instance.indexLyrics(
        item.track,
        item.lyrics,
        romanizedLyrics: item.roman,
        persist: false,
      );
    }
  });

  test('50-query lyric search accuracy benchmark (Top-3 hit rate)', () {
    expect(evalCases.length, 50);

    int top1 = 0;
    int top3 = 0;
    final misses = <String>[];

    for (final c in evalCases) {
      final hits = LyricsSearchService.instance.searchLyrics(c.query, limit: 3);
      final rank = hits.indexWhere((h) => h.songId == c.expectedId);
      if (rank == 0) top1++;
      if (rank >= 0 && rank < 3) {
        top3++;
      } else {
        misses.add('[${c.category}] "${c.query}" -> expected ${c.expectedId}, got ${hits.map((h) => h.songId).toList()}');
      }
    }

    // ignore: avoid_print
    print('50-query lyric eval: Top-1=$top1/50 (${(top1 * 2)}%), Top-3=$top3/50 (${(top3 * 2)}%)');
    if (misses.isNotEmpty) {
      // ignore: avoid_print
      print('Misses (${misses.length}):\n${misses.join('\n')}');
    }

    expect(top3, greaterThanOrEqualTo(40));
  });

  test('Negative precision tests: ordinary titles sharing 1 word must NOT match', () {
    LyricsSearchService.instance.clear(clearPersistent: false);
    LyricsSearchService.instance.indexLyrics(
      TrackEntity(id: 'neg_1', title: 'Random Love Song', artist: 'A', album: '', duration: 200, coverUrl: '', source: 'saavn'),
      'i love you so much every single day',
      language: 'english',
      persist: false,
    );
    LyricsSearchService.instance.indexLyrics(
      TrackEntity(id: 'neg_2', title: 'Tum Hi Ho', artist: 'Arijit', album: '', duration: 262, coverUrl: '', source: 'saavn'),
      'हम तेरे बिन अब रह नहीं सकते',
      language: 'hindi',
      persist: false,
    );

    // 2-word title sharing only 1 word ("love") must return empty
    expect(LyricsSearchService.instance.searchLyrics('love story'), isEmpty);
    expect(LyricsSearchService.instance.searchLyrics('single night'), isEmpty);
    expect(LyricsSearchService.instance.searchLyrics('day dream'), isEmpty);

    // Language filter must exclude Hindi song from Tamil-only search
    expect(LyricsSearchService.instance.searchLyrics('तेरे बिन', language: 'tamil'), isEmpty);
    expect(LyricsSearchService.instance.searchLyrics('तेरे बिन', language: 'hindi'), isNotEmpty);
  });
}
