# Changelog

Versions are calendar-based (`vYYYY.MM.N`). Pushing a version tag tests the
code, publishes the image and writes the GitHub release from the entry here.

Images: `ghcr.io/imgkl/nocturneserver:<version>`, or `:latest`, for amd64 and arm64.
The looker is `:<version>-looker`, or `:latest-looker`.

## v2027.01.1 — 2027-01-02

- **Films are gone through at any hour, whenever nobody is watching.** Not only from one
  to seven at night any more. The setting is `NOCTURNE_LEARN=on` now; `night` means the
  same. What has just come is still first in line.
- It also waits while a film is only paused, on any device. Jellyfin itself forgets a
  paused film when an app says nothing for some minutes. The server remembers it until
  it is closed, for three hours at most, so "who is in this picture" keeps working in a
  long pause, too.
- **The settings show what is going on**: which film it is at, or why it waits, and for
  how many films and episodes the faces and the small pictures are ready. The same is at
  `GET /api/v1/admin/looks/status`.
- **Black bars are no longer looked for.** `film` in `GET /api/v1/clients/pictures` has no
  `area` any more, and what was found is deleted. Faces are looked for in the whole
  picture. The colours, people and small pictures that are there stay as they are, and
  nothing has to be done again.

## v2027.01.0 — 2027-01-01

- **Who is that?** With `NOCTURNE_LEARN=night` the looker also goes through whole
  films, at night, and right away for one that has just come. It compares the faces
  in them with the cast's pictures in Jellyfin. `GET /api/v1/clients/people/{id}?tag=…`
  gives the cast and when each of them can be seen, and
  `POST /api/v1/clients/people/{id}/look?tag=…&at=…` with a picture of a film that is
  open says who is in it, and where. Nothing is asked outside. A picture an app sends
  is never written down, and of the faces in a film only numbers are kept.
- **Small pictures to move through a film with.** `GET /api/v1/clients/strips/{id}?tag=…`
  has one for every ten seconds, 30 on a sheet, HDR in ordinary colours.
- `film` in `GET /api/v1/clients/pictures` has the two tags, `people` and `strip`, once
  they are there. Everything else stays as it was, and without the setting nothing of
  this happens.
- A server that is stopped in the middle of a film goes on with it after the start,
  not an hour later.

## v2026.12.7 — 2026-12-31

- **The large answers are ready before an app asks.** `GET /api/v1/clients/library`
  and `GET /api/v1/clients/pictures` are kept in memory, `200` and `304` alike, and
  made again in the background within seconds of a change, whoever made it. What is
  in them, their `ETag` and their `304` stay as they were.
- Both are sent as gzip to an app that says it can read it, which most do by
  themselves. That is about a third of the size.

## v2026.12.6 — 2026-12-31

- **What an app needs to know about a picture or a film, worked out once by the
  server.** `GET /api/v1/clients/pictures` has, for films, shows, seasons and
  episodes: a poster's colours and the corner with room in it, where to cut the
  wide picture and how bright its top is, the part of the logo with something on
  it and how to draw it, how dark the wide picture has to be behind the logo, and
  which part of a film isn't black bars. `GET /api/v1/clients/lines/{id}?tag=…`
  gives a film's colours from beginning to end, 768 bytes. Every part says which
  picture or file it was made from; what isn't known is left out.
- A second container, the looker, does that work: without keys and without
  internet, one thing at a time, and never while somebody watches something in
  Jellyfin. It is optional; see the README. Everything else stays as it was.

## v2026.12.5 — 2026-12-31

- **Who stands out in a film's wide picture.** A film that shares a Jellyfin
  collection with another one can now have `cutout` in
  `GET /api/v1/clients/library`, and `GET /api/v1/clients/cutouts/{id}?tag=…`
  gives those who stand out in its backdrop as WebP with transparency, so that an
  app can lay something behind them. `cutout` says which picture it belongs to,
  where the largest face is, and where somebody is as 64 x 36 dots. `"tag": null`
  means that nobody stands out; no `cutout` means that there is none for the
  picture Jellyfin has now.
- This version keeps and serves them. It doesn't make them yet.

## v2026.12.4 — 2026-12-30

- **A symbol for each film.** Each film in `GET /api/v1/clients/library` can now
  have `symbol`: the name of one Apple SF Symbol that shows a thing from that
  film, such as `airplane` for Airplane!. It comes from a list of 496
  that exist in iOS 26, filled where there is a filled version, without logos or
  symbols Apple keeps for its own products. A film that none of them fits has no
  such field.
- The AI chooses them, once for every film after the update and then for each
  new one. That costs about a third of a cent a film, and a few cents for a
  single new one. It stops at the monthly limit in Settings.

## v2026.12.3 — 2026-12-29

- **Awards by name.** Each film in `GET /api/v1/clients/library` now has
  `awardsByName`: the Oscars, Cannes, Venice, Berlin, TIFF, Golden Globes,
  BAFTA, National Film Awards, Filmfare Awards and Sundance, each with `won` and
  `nominated` (nominations that didn't win). `"atLeast": true` means there may
  be more than counted. A film with none of them has no such field. `awards`
  stays as it was.
- They are counted from Wikipedia, Wikidata and OMDb, without AI and at no cost:
  once for every film after the update, which takes about a quarter of an hour,
  then for each new film, and now and then again.
- Fixed: films known to the server since before it kept OMDb's awards had no
  `awards` at all.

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
