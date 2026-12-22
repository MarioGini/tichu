# Multiplayer Setup

## Peer-hosted games (the default)

Builds with a Supabase project (`SUPABASE_URL` and `SUPABASE_ANON_KEY`
dart-defines, as the GitHub Pages build has) use `TICHU_BACKEND=peer`: the
player who creates a game hosts it. No server runs the game; Supabase only
finds games and relays messages.

```
Host device                                  Guest device
  TableAuthority (engine, bots)                PeerClient
  PeerHost ◄── requests ── Realtime inbox ◄──  (join, ready, moves,
           ── answers, pushed views ──►         watch renewals)
  │
  └─ tichu_hosted_games (join code → host, public listing)
```

- **Directory**: `tichu_hosted_games` (migration
  `20261209000000_tichu_hosted_games.sql`). The host registers each game it
  runs under its join code and refreshes the row every 15 s, and in between
  only when the listing changes (seats taken, the game started); rows older
  than 45 s are ignored, so a closed app drops out of the list. Public games are
  listed while they wait for players; private ones are only found by code.
  Writes go through `tichu_host_game` / `tichu_unhost_game`, which check the
  caller; a code held by another live host is refused and the host picks a
  new one.
- **Inboxes**: each device listens on the private Realtime broadcast topic
  `tichu-inbox:<auth user id>`, joined with a freshly valid access token
  (a stored session's token has often expired at app start, and Realtime
  refuses the join); a refused join is retried after 0.5 s, backing off to
  5 s. Any signed-in user may send to an inbox
  through `tichu_send` (migration `20261210000000_tichu_send.sql`), which
  stamps the message with the sender's user id, so nobody can send in
  another's name; only its owner receives from it, so hands and access
  tokens reach nobody else. Every app run of one account (e.g. two tabs)
  reads the same inbox, so a host answers only requests for its own games
  and seats.
- **Requests**: a guest sends `join-lobby`, `claim-seat`, `set-ready-state`,
  `submit-action`, ... to the host's inbox; the host runs them on its
  `TableAuthority` and answers in the guest's inbox. Each access token is
  bound to the device that joined with it.
- **Views**: a guest watching its lobby or match renews the watch every 10 s
  (that is also its heartbeat); the host pushes every change of that
  player's own view, numbered so a late message never replaces a newer one.
  Messages can be lost, so the last change is pushed once more 1.5 s later.
  A guest silent for 30 s is shown offline and a bot plays for them until
  they are back. The others are told when the bot takes over and when the
  player returns; the player is told on return (`seatTakenWhileOffline`). A host whose app was paused (a phone froze the tab) counts
  that silence from when it resumes, since the heartbeats sent meanwhile
  were lost.
- **Solo games** stay on the device and work offline.
- **Back** in a lobby keeps the seat: home lists the game under the
  player's games with **Rejoin**. **Leave** gives the seat up; the host
  leaving a lobby closes it for everyone, since the game runs on the host's
  device.
- **Reloads**: a guest's device remembers the games it joined
  (`JoinedGamesStore`), so after a reload they are listed first, also once
  they started, and joining one again returns the same seat. A host's own
  games end with a reload; the list hides their leftover entries.

The Supabase project needs the migrations in `supabase/migrations` and
anonymous sign-ins enabled (Authentication settings).

Limits: the game lives in the host's app. If the host closes the tab (or a
phone suspends it), the game ends and guests are told the host is not
answering. The host's device holds every hand, so a host could cheat with
developer tools.

## Authority server (not used by the app)

The original design ran every game on one server process,
`tool/supabase_authority.dart`, behind the Edge Function in
`supabase/functions`. The app no longer connects to it. The server and its
`Dockerfile` are kept and can be built by hand
([deploy/authority/README.md](../deploy/authority/README.md)); CI does not
build the image.

## Testing

```bash
flutter test test/services/
```

runs lobbies, matches and the peer-hosted games in process, without a
network, and the authority server over HTTP on a random port.

## Game records (Watch AI)

Every game is recorded (each decision with the hand it was made from) under
its game id (a UUID). "Watch AI play" uploads its records to Supabase when
the build has `SUPABASE_URL` and `SUPABASE_ANON_KEY` dart-defines, whatever
`TICHU_BACKEND` is:

```
flutter run -d linux \
 --dart-define=SUPABASE_URL=https://your-project.supabase.co \
 --dart-define=SUPABASE_ANON_KEY=your-anon-key
```

Apply `supabase/migrations/*_tichu_game_records.sql` once (`supabase db push`
or paste it into the SQL editor). It creates `public.tichu_game_records`
with row-level security: the app's anonymous user can only write and read its
own rows; the service role reads everything. Without a Supabase project the
records go to `~/.local/share/tichu/game_records/<id>.json`.

Read a record back as a timeline:

```
SUPABASE_URL=https://your-project.supabase.co \
SUPABASE_SERVICE_ROLE_KEY=... \
dart run tool/game_record.dart <game-id> --hands
dart run tool/game_record.dart --latest
```

Analyse one decision of a record (`#N` from the timeline) with the endgame
search's rollouts and decision rules:

```
dart run tool/position_search.dart <game-id | round-id> --step 208
```
