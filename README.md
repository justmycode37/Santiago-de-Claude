# Santiago de Claude

A Swiss community event map and public transport journey planner: a website, an iPhone app and an Android app around one shared engine. Team project for the Powercoders Hackathon.

[Open the live app](https://justmycode37.github.io/Santiago-de-Claude/) · [Watch the demo](https://justmycode37.github.io/Santiago-de-Claude/demo/) · [What it can do](docs/features.md)

| Folder | What it is |
| --- | --- |
| [`apps/web/`](docs/development.md) | The website |
| [`apps/ios/`](apps/ios/README.md) | The iPhone app (Swift) |
| [`apps/android/`](apps/android/README.md) | The Android app (Kotlin) |
| [`engine/`](engine/README.md) | Shared Rust client and journey planner for all three apps and the server |
| `shared/` | What the apps share, written once: translations, test data |
| [`data/`](data/README.md) | Map, 3D, ski, bike, station and picture files |
| `tools/`, [`deploy/`](deploy/README.md), `docs/` | Data builders and checks, the server's setup, everything written about the app |

[Repository map](docs/repository.md) · [Shared Rust architecture and migration status](docs/shared-logic.md)

## Getting started

Needs [Node.js](https://nodejs.org) 22.18 or newer.

```bash
git clone https://github.com/justmycode37/Santiago-de-Claude.git
cd Santiago-de-Claude
npm install
rustup target add wasm32-unknown-unknown
rustup toolchain install nightly --profile minimal --component rust-src
cargo install wasm-bindgen-cli --locked --version "$(engine/client/build.sh --wants)"
engine/client/build.sh
npm run dev
```

Open `http://localhost:8000`; saved changes are built again. Everything else (tests, phones, another engine) is in [docs/development.md](docs/development.md).
