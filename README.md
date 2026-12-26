# NocturneServer

A self-hosted mood layer for Jellyfin. Every film gets the moods it truly has, each mood ranks its films
against each other, and apps read the result over HTTP. The web page is where the owner checks and
corrects it. With a Letterboxd name in Settings, the owner's own ratings help decide which films come first.

Swift (Hummingbird, SQLite) backend in
`Sources/`, React + Vite frontend in `frontend/nocturne-web/`.

## Run with Docker

```bash
docker run -d --name nocturne-server -p 3242:3242 \
  -v "$(pwd)/data:/app/data" \
  -v "$(pwd)/config:/app/config" \
  -v "$(pwd)/logs:/app/logs" \
  --restart unless-stopped \
  ghcr.io/imgkl/nocturneserver:latest
```

Open `http://localhost:3242` and connect Jellyfin. Images are built for amd64 and arm64. To stay on one version,
use its tag instead of `latest`; [CHANGELOG.md](CHANGELOG.md) lists them.

## Develop

```bash
./run.sh      # build the frontend and server, then start on http://localhost:8001
swift test    # run the tests
```

## Release

Add an entry `## vYYYY.MM.N — date` to `CHANGELOG.md`, commit, then push a tag of the same name. GitHub Actions
runs the tests, publishes the image and writes the release.

## License

MIT
