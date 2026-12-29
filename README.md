# Santiago de Claude

A Swiss public transport journey planner: a website, an iPhone app, and an Android app backed by one shared Rust routing engine.

[Open the live app](https://justmycode37.github.io/Santiago-de-Claude/)

| Folder | What it is |
| --- | --- |
| [`apps/web/`](docs/development.md) | Web PWA (TypeScript + MapLibre GL JS) |
| [`apps/ios/`](apps/ios/README.md) | iPhone app (SwiftUI + MapKit) |
| [`apps/android/`](apps/android/README.md) | Android app (Kotlin + Compose + MapLibre Native) |
| [`engine/`](engine/README.md) | Kante transit routing, real-time, and search engine (Rust + gRPC-Web) |
| `shared/` | Shared server address, translations (`de`, `fr`, `it`), and fixtures |
| `tools/`, [`deploy/`](deploy/README.md), `docs/` | Build/check scripts, server deployment, and documentation |

More, and the rules we work by: [docs/repository.md](docs/repository.md).

## Getting started

Needs [Node.js](https://nodejs.org) 22.18 or newer.

```bash
git clone https://github.com/justmycode37/Santiago-de-Claude.git
cd Santiago-de-Claude
npm ci
npm run dev
```

Open `http://localhost:8000`. Everything else (tests, mobile builds, Rust engine) is in [docs/development.md](docs/development.md).
