# Bureau

To-dos, and soon notes and blogging, in one native app for Mac, iPhone and iPad, built so AI agents can use it too. Every change shows who made it, you or an agent. Named for a writing desk with drawers, and for an office whose staff work for you.

**[Download Bureau for Mac](https://github.com/stephenmhoc/bureau/releases/latest/download/Bureau.dmg)** (macOS 26, Apple silicon)

## Before you download

Bureau is one person's app, shared as it is. There's no hosted service and there are no accounts: each person runs their own server, and the app does nothing useful without one.

- **The server** is one Docker image ([`Server/Dockerfile`](Server/Dockerfile)). [`deploy/docker-compose.yml`](deploy/docker-compose.yml) and [`scripts/deploy.sh`](scripts/deploy.sh) show how it's run here, behind a Cloudflare Tunnel; they're written for that setup, so expect to change them for yours.
- **Requests are sealed** in the app with the server's public key, so what carries them, Cloudflare included, sees only ciphertext. The server itself can read your data.
- **iPhone and iPad** are on a private TestFlight. To run it yourself, build it with your own team and bundle IDs.

## Building

Needs Xcode 27 and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
xcodegen generate
scripts/test-mac.sh    # builds the Mac app and runs its tests
scripts/test-app.sh    # the iPhone app's, in the simulator
```

## How it works

- [Vision](docs/VISION.md)
- [Architecture](docs/ARCHITECTURE.md)
- [Implementation plan](docs/IMPLEMENTATION_PLAN.md)
- [Mockups](design/mockups/png/)

## License

[PolyForm Noncommercial 1.0.0](LICENSE): use it, change it and share it for anything that isn't commercial.
