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

### The looker

A second container can look at every picture and every film once, so that apps don't have to: the colours of a poster
and where it has room, where to cut a wide picture, the part of a logo with something on it, a film's colours from
beginning to end, and where its black bars are. Apps read that from `GET /api/v1/clients/pictures`. Without this
container the answer is empty and everything else works as before.

It has no keys and needs no internet, so it gets a network of its own with the server and nobody else. It has to see
the films at **the same paths as Jellyfin does**, and may only read them:

```yaml
services:
  nocturne:
    image: ghcr.io/imgkl/nocturneserver:latest
    environment:
      - NOCTURNE_LOOKER_URL=http://looker:3243
    networks: [default, looker]
    # ports and volumes as above
  looker:
    image: ghcr.io/imgkl/nocturneserver:latest-looker
    restart: unless-stopped
    read_only: true
    tmpfs: [/tmp]
    cap_drop: [ALL]
    security_opt: ["no-new-privileges:true"]
    cpus: 2
    networks: [looker]
    volumes:
      - /path/to/films:/movies:ro    # right: the path that Jellyfin shows for them
networks:
  looker:
    internal: true
```

It does one thing at a time at the lowest priority, begins nothing while somebody watches something in Jellyfin, and
stops within a few seconds when somebody starts. On a Raspberry Pi 5 a film takes about half a minute, one with black
bars a few minutes.

## Develop

```bash
./run.sh      # build the frontend and server, then start on http://localhost:8001
swift test    # run the tests
docker build -t looker looker && docker run --rm --network none looker python test.py
```

## Release

Add an entry `## vYYYY.MM.N — date` to `CHANGELOG.md`, commit, then push a tag of the same name. GitHub Actions
runs the tests, publishes both images and writes the release.

## License

MIT
