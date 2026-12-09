---
title: Paatu_Padava
emoji: 🎵
colorFrom: indigo
colorTo: purple
sdk: docker
pinned: false
---

# 🎵 Paatu Padava (பாட்டு பாடவா) — v3.0.0

[![CI Pipeline](https://github.com/TGAshwinYT/Paatu_Padava/actions/workflows/ci.yml/badge.svg)](https://github.com/TGAshwinYT/Paatu_Padava/actions/workflows/ci.yml)
[![Build Release (Android & iOS)](https://github.com/TGAshwinYT/Paatu_Padava/actions/workflows/build-apk.yml/badge.svg)](https://github.com/TGAshwinYT/Paatu_Padava/actions/workflows/build-apk.yml)
[![Flutter](https://img.shields.io/badge/Flutter-v3.x-02569B?logo=flutter&logoColor=white)](https://flutter.dev)
[![Rust](https://img.shields.io/badge/Rust-FFI_%26_WASM-DEA584?logo=rust&logoColor=black)](https://www.rust-lang.org)
[![FastAPI](https://img.shields.io/badge/FastAPI-Python_3.13-009688?logo=fastapi&logoColor=white)](https://fastapi.tiangolo.com)
[![React](https://img.shields.io/badge/React-v19_TypeScript-61DAFB?logo=react&logoColor=black)](https://react.dev)
[![Supabase](https://img.shields.io/badge/Supabase-Auth_%26_Cloud_DB-3ECF8E?logo=supabase&logoColor=white)](https://supabase.com)

**Paatu Padava** is a cross-platform, regional-first music streaming ecosystem (Tamil, Hindi, Telugu, Malayalam, Kannada, Punjabi, and English) featuring 320 kbps audio resolution, a Windows Desktop & Mobile Flutter client, offline-first caching, LAN multi-speaker PartySync, and collaborative filtering recommendations.

---

## System Architecture

![Paatu Padava System Architecture](docs/images/system_architecture.svg)

| Workspace | Stack | Role |
|---|---|---|
| **`mobile/`** | Flutter (`Android`, `iOS`, `Windows Desktop`), `just_audio_media_kit`, Hive, SQLite FFI | Cross-platform player with adaptive 4-tier `DesktopShell`, SMTC hardware media keys, system tray, gapless playback, LAN PartySync, and offline downloads |
| **`rust_core/`** | Rust (`flutter_rust_bridge` 2.13, `wasm-pack`) | High-speed `Trigram` / `SymSpell` search, pulli-safe Tamil text normalization, and Mutex-guarded PCM16 karaoke DSP (`rust_core.dll` / `.so` / `.wasm`) |
| **`frontend-react/`** | React 19, TypeScript, Vite, Tailwind CSS, PWA | Responsive web player with 10-band Web Audio EQ, offline app-shell caching, and lazy-loaded routes |
| **`backend-data-hf/`** | FastAPI, Python 3.13, SQLAlchemy, Upstash Redis | Stream resolution & decryption, multi-provider search orchestration, JWT/JWKS auth, and collaborative recommendations |
| **`tools/mcp/mcp_server.py`** | Model Context Protocol (MCP) | Local AI tooling bridge for search, smart shuffle, and recommendations |

---

## 120 Hz Audio, Stream Resolution & DSA Pipeline

![120 Hz Audio, Stream Resolution and DSA Pipeline](docs/images/audio_dsa_pipeline.svg)

> For deep-dive engineering specifications, see **[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)** and **[AGENTS.md](AGENTS.md)**.

---

## Repository & Clean Architecture Structure

Organized following standard product-engineering monorepo and layered Clean Architecture boundaries:

```text
Paatu_Paaduva/
├── .github/                      # CI/CD workflows (Android, iOS, Windows Desktop, Rust, Backend, Web)
├── backend-data-hf/              # FastAPI + Python 3.13 API, DES decryption & recommendation engine
├── docs/                         # Architecture documentation & visual diagrams (docs/images/*.svg)
├── frontend-react/               # React 19 + TypeScript PWA web client
├── plans/                        # RFCs, feature specs & migration scripts
├── rust_core/                    # Shared Rust DSP & search core (FFI DLL/.so + WebAssembly)
├── scripts/                      # Developer launch & automation scripts (start_server.bat)
├── tools/                        # AI & developer tooling (tools/mcp/mcp_server.py)
├── mobile/                       # Unified Flutter client (Android, iOS & Windows Desktop)
│   ├── lib/
│   │   ├── core/dsa/             # Pure algorithms: MinHash, SymSpell, BK-Tree, TrigramIndex, BloomFilter
│   │   ├── domain/models/        # Canonical immutable entities & states (Song, UserPlaylist, TrackEntity, LyricsState)
│   │   ├── data/                 # Repositories mediating local storage and remote APIs
│   │   ├── logic/                # State controllers, StreamResolver, SearchQueryPlanner, AudioQueueHandler
│   │   ├── services/             # Domain-grouped infrastructure: audio/, auth/, network/, party/, platform/, player/, search/, spotify/, storage/, youtube/
│   │   ├── platform/             # OS bootstraps & native bridges (DesktopBootstrap, AudioPlatform)
│   │   └── ui/                   # Presentation only: screens/{library,player,settings}/, widgets/{desktop,home,player,search,settings}/, theme/
│   ├── test/                     # Unit, regression & responsive layout matrix tests (mobile + desktop)
│   └── windows/                  # Windows CMake runner & rust_core.dll packaging
├── AGENTS.md                     # Architectural, DSA, SD & 120 Hz UI performance laws
├── Dockerfile                    # Hugging Face Spaces container build (backend-data-hf)
└── innertube_clients.json        # Shared InnerTube OTA client matrix (synced with mobile/assets/ in CI)
```

---

## Quick Start

### 1. Windows Desktop & Mobile (`mobile/`)
```bash
# Optional: build native Rust DSP/Search DLL for Windows
cd rust_core && cargo build --release && cd ..

cd mobile
flutter pub get

# Run on Windows Desktop (requires Windows Developer Mode for plugin symlinks)
flutter run -d windows

# Or build release .exe bundle
flutter build windows --release
```
Run static analysis and tests:
```bash
cd mobile
flutter analyze --no-fatal-infos
flutter test --no-pub --exclude-tags golden
```

### 2. Backend (`backend-data-hf/`)
```bash
cd backend-data-hf
python -m venv .venv
.venv/Scripts/activate   # or source .venv/bin/activate
pip install -r requirements.txt
uvicorn main:app --reload --port 7860
```
Run backend tests:
```bash
cd backend-data-hf
python -m unittest discover -s tests
```

### 3. Web App (`frontend-react/`)
```bash
cd frontend-react
npm ci
npm run dev
```
Run tests, lint, and production build:
```bash
cd frontend-react
npm test && npm run lint && npm run build
```

---

## ⚖️ Legal Disclaimer & Fair Use Notice

* **Non-Commercial & Educational**: Paatu Padava is an open-source project created strictly for personal, educational, and research purposes. It is 100% free, non-monetized, carries zero advertisements, and charges no subscription fees.
* **No Content Hosting**: **This project does NOT host, store, or distribute any copyrighted media files, MP3s, or audio tracks on any server.** All media streams, metadata, and lyrics are fetched client-side in real time directly from publicly available third-party endpoints and decentralized networks (including JioSaavn public CDN, YouTube, Audius, and LRCLIB).
* **Intellectual Property**: All song titles, album art, audio recordings, and artist names are the property and copyright of their respective record labels, artists, and rights holders. Paatu Padava claims no ownership over any third-party content.
* **DMCA Inquiries**: If you are a copyright owner and have questions or concerns regarding client-side public indexing, please open an issue on the GitHub repository or contact the maintainer directly.

---

## 📄 License

This project is open-source and licensed under the [MIT License](LICENSE).

---

Made with ❤️ by [Ashwin (TGAshwinYT)](https://github.com/TGAshwinYT)
