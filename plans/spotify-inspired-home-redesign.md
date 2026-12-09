# Paatu Padava — Clean Spotify-Inspired Home UI/UX Redesign Plan

## 1. Design Philosophy: Original Identity, Spotify-Grade Ergonomics
Instead of copying multiple apps (YouTube Music + Apple Music + Spotify) onto one crowded Home screen, we adopt **one clean, scannable visual hierarchy** inspired by Spotify's layout discipline—while keeping **Paatu Padava's own signature identity** (deep obsidian `#0A0E1A` surface, subtle neon violet `#8B5CF6` & electric cyan `#06B6D4` accents, Outfit typography, and regional-first multi-language intelligence).

### What We Remove (Declutter & Deduplication)
1. **Remove `Golden Era & Decades` (`DecadesMixesShelf`)** from Home (low engagement, adds vertical scroll bloat).
2. **Remove `Mood & Activity Stations` (`MoodStationCard` carousel + `FeelingChipsBar`)** from Home (generic/unused, ignores time-of-day).
3. **Eliminate 3x Chart Duplication**:
   - Currently `Top 10 Official Charts` (`NumberedChartView`), `Chartbusters & Trending`, and `Popular Hits in <Language>` all render from the same `trendingMerged` / chart pool.
   - Replace all three with **one unified `Charts` horizontal carousel** (e.g., *Hot Hits Tamil*, *Hot Hits Hindi*, *Global Top Hits*) with 1-tap play and full-list drilldown.

### What We Upgrade (Time-of-Day & Personalization)
* **Streamlined Top Selection Pills (`HomeCategoryPills`)**:
  - Replace `[All, Playlists, Made For You, Moods & Stations]` with **`[All, Music, Playlists, Made For You]`**.
  - **Time-of-Day Awareness**: `HomeFeedProvider` reads `DateTime.now().hour` (Morning `5–11`, Afternoon `12–16`, Evening `17–21`, Late Night `22–4`) to adapt the **Start listening** session seed and **Made For `<User>`** ordering automatically—no manual mood picker required.

---

## 2. Target Home Screen Layout (Top-to-Bottom)

```text
+--------------------------------------------------+
| [Logo] Paatu Padava          [Sync] [Gear] [Avi] |  <- Compact Header
| Good evening, Ashwin                             |  <- Time-aware Greeting
| [ All ]  [ Music ]  [ Playlists ]  [ Made For ]  |  <- Clean Pill Bar
+--------------------------------------------------+
| +--------------------+  +--------------------+   |
| | [Art] Liked Songs  |  | [Art] Daily Mix 01 |   |  <- 2x3 Quick Grid
| +--------------------+  +--------------------+   |     (Instant 1-tap play)
| +--------------------+  +--------------------+   |
| | [Art] Vikram OST   |  | [Art] My Playlist  |   |
| +--------------------+  +--------------------+   |
+--------------------------------------------------+
| Recents                                Show all >|  <- Horizontal Square Cards
| [ My Playlist ]  [ Listening Stats ]  [ Recent ] |     (Playlists + Recap)
+--------------------------------------------------+
| Jump into a session based on your tastes         |
| Start listening                                  |  <- 3-Row Swipeable Track
| [Art] Thalli Pogathey  (Sid Sriram)          [:] |     Columns (max 3 rows/col,
| [Art] Oh Oh            (Anirudh)             [:] |     horizontal PageView/List)
| [Art] Unakkenna Venum  (Harris Jayaraj)      [:] |
+--------------------------------------------------+
| Made For Ashwin                                  |  <- Square Mix Cards
| [ Release Radar ]  [ Daily Mix 01 ]  [ Mix 02 ]  |     (Artist list subtitle)
+--------------------------------------------------+
| Popular radio                                    |  <- Artist Radio Cards
| [ Arijit Singh ]   [ Anirudh ]   [ Yuvan ]       |     (RadioEngine seeds)
+--------------------------------------------------+
| Charts                                           |  <- Single Unified Charts
| [ Hot Hits Tamil ] [ Hot Hits Hindi ] [ Top 50 ] |     (Replaces 3x duplicates)
+--------------------------------------------------+
| Popular albums and singles                       |  <- Square Cards w/ Type Tag
| [Album] Aashiqui 2   [Single] Baliye             |     ("Album" / "Single")
+--------------------------------------------------+
| Popular artists                                  |  <- Circular Artist Avatars
| ( Anirudh )   ( A.R. Rahman )   ( Yuvan )        |
+--------------------------------------------------+
| Find your next favourite song                    |  <- Tall 9:16 Portrait Cards
| +--------------+  +--------------+               |     ("Similar to <Track>")
| |              |  |              |               |
| | Similar to   |  | Similar to   |               |
| | Vaama Vaama  |  | Magaraasi    |               |
| +--------------+  +--------------+               |
+--------------------------------------------------+
| Discover new songs                               |  <- Tall 9:16 Portrait Cards
| +--------------+  +--------------+               |     ("Similar to taste",
| | Similar to   |  | New releases |               |      "New releases for you")
| | your taste   |  | for you      |               |
| +--------------+  +--------------+               |
+--------------------------------------------------+
| [ MiniPlayer (Docked above NavBar) ]             |
| [ Home ]           [ Search ]        [ Library ] |
+--------------------------------------------------+
```

---

## 3. Performance & Responsive Engineering Rules
1. **Sliver-First Virtualization**: Convert the single `SliverToBoxAdapter(Column(...))` in `home_screen.dart` into a true `CustomScrollView` with individual `SliverToBoxAdapter` / `SliverList` sections so off-screen shelves are lazily built.
2. **120 Hz / 8.33 ms Frame Budget**:
   - Wrap every horizontal shelf in `RepaintBoundary`.
   - Use fixed `itemExtent` / `cacheExtent` on all horizontal `ListView.builder` carousels.
   - Use `memCacheWidth` / `memCacheHeight` on `CachedNetworkImage` to cap decoded bitmap memory.
3. **360x640 dp @ 1.5x Text Scale Safety**:
   - All card titles/subtitles use `maxLines: 1` or `2` with `TextOverflow.ellipsis`.
   - Dynamic card heights scale with `MediaQuery.textScalerOf(context)`.
   - Bottom clearance uses `AppDimensions.bottomClearance(context, hasActiveTrack: ..., hasBottomNav: true)`.
4. **Modular File Budget (< 400 lines per file)**:
   - Keep `home_screen.dart` < 300 lines as a thin sliver orchestrator.
   - New modular widgets under `mobile/lib/ui/widgets/home/`:
     - `start_listening_carousel.dart` (3-row horizontal track column pager)
     - `popular_radio_shelf.dart` (artist radio cards wired to `RadioEngine`)
     - `charts_shelf.dart` (single unified Charts carousel)
     - `portrait_discovery_shelf.dart` (9:16 portrait cards for *Find your next favourite song* & *Discover new songs*)
     - `recents_shelf.dart` (compact Recents + Listening Stats shortcut)

---

## 4. Using Stitch MCP for UI/UX Prototyping
To design and iterate on the visual polish using **Stitch MCP**:
1. **Connect Stitch MCP** in Antigravity (`Agent panel -> ... -> MCP Servers -> Manage`).
2. **Generate Screen Mockups**: Feed the Section Layout above into Stitch MCP with Paatu Padava's design tokens:
   - Background: `#0A0E1A` (Obsidian Dark), Elevated Card: `#131B2E`
   - Primary Accent: `#8B5CF6` (Neon Violet), Secondary Accent: `#06B6D4` (Electric Cyan)
   - Font: `Outfit`, Corner Radius: `12px` (square cards), `16px` (portrait discovery cards), `20px` (pills)
3. **Export & Implement**: Once the Stitch layout is approved, implement the modular Flutter widgets under `mobile/lib/ui/widgets/home/` and verify with `flutter analyze`, `ui_layout_matrix_test.dart`, and `flutter test`.
