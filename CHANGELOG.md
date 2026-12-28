# Changelog

Versions are calendar-based (`vYYYY.MM.N`). Pushing a version tag tests the
code, publishes the image and writes the GitHub release from the entry here.

Images: `ghcr.io/imgkl/nocturneserver:<version>`, or `:latest`, for amd64 and arm64.

## v2026.12.2 — 2026-12-28

- **One call for apps.** `GET /api/v1/clients/library` returns every mood with
  its films in order, the reason for each, and the scores and awards. An app
  keeps it on the device; asked again with the last `ETag`, the server answers
  `304` with nothing in it unless something changed.

## v2026.12.0 — 2026-12-26

A rebuild. NocturneServer now does one thing: decide which films belong in
which mood.

- **A trace never earns a mood.** Each film is read on its own first, and a few
  jokes no longer make an action film a comedy. A film that truly is several
  things keeps all of them.
- **Moods are built by comparing films.** The films that could fit a mood are
  held against each other in small groups, and the best ones make the mood. A
  limit keeps any one mood from swallowing the library.
- **New films sort themselves.** Add one to Jellyfin and it is read and placed
  in its moods. Nothing already there is pushed out.
- **The owner's word wins.** Add a film to a mood or take it off, and it stays
  that way.
- **25 moods to start with**, each a sentence you might say when picking a
  film. They can be changed, added and removed.
- **Letterboxd.** With a public Letterboxd name in Settings, your own ratings
  help decide which of two equally fitting films comes first.
- **A new web page**, made for phones too.
- A monthly spending limit covers everything the server asks an AI.
- Fixed: the server could lose its connection to Jellyfin and stop noticing
  new films.

Updating from v0.3.x: keep a copy of `data/` first. The database is changed on
the first start and v0.3.x can't be relied on to read it afterwards. Tags given
by hand are kept. Films are read again, which needs an Anthropic key and costs
about 2 US cents a film, once; you start it yourself.
