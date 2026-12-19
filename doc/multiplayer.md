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
  they are back. A host whose app was paused (a phone froze the tab) counts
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

## Authority server (`TICHU_BACKEND=supabase`)

The original design below runs every game on one server process instead.

## Architecture

```
Flutter Client (anonymous auth)
  │
  ├─ Mutations → Supabase Edge Function (tichu)
  │                 │
  │                 └─ proxy.ts → Dart Authority Server
  │                                  │
  │                                  ├─ TableAuthority (game engine)
  │                                  ├─ Heartbeat sweep (30s timeout)
  │                                  └─ SupabaseTableProjectionStore → Postgres
  │
  └─ Reads → Supabase Realtime subscriptions
               (RLS: auth.uid() = auth_user_id)
```

All game logic runs in the authority server. Clients never write game state directly. The Edge Function is an action-agnostic proxy that extracts the authenticated user ID from the JWT and forwards requests.

## What's implemented

- **Lobby lifecycle**: create, join (random 5-digit codes), team-based seat preference, manual seat claim, readiness, bot fill, match start.
- **Live match**: player-specific snapshots, idempotent action submission (players may act at the same time; the engine refuses moves the game has moved past), round acknowledgement gating: the next round starts once every player still at the table acknowledged the summary (one who left, or whose seat a bot plays after missed heartbeats, is not waited for).
- **Heartbeat presence**: clients send heartbeats every 15 seconds while they watch a lobby or match. The authority sweeps every 10 seconds with a 30-second timeout. Disconnected players are marked offline; heartbeat reconnects them.
- **Authority state lives in memory**: a restart loses open lobbies and running matches. Finished and running games are still recorded (game records).
- **Realtime fan-out**: per-player projected views in Postgres (`tichu_lobby_views`, `tichu_match_player_views`, `tichu_match_connection_views`) with RLS. Flutter subscribes via Supabase Realtime.
- **Backend selection**: compile-time `TICHU_BACKEND` flag: `peer` (default with Supabase configured), `local` (in-process, default without Supabase) or `supabase`.
- **Solo play**: "Play Solo" button on the home screen creates a lobby, fills bots, starts the match, and navigates directly to the game — no lobby screen.

## Prerequisites

- [Dart SDK](https://dart.dev/get-dart) (3.x)
- [Flutter SDK](https://docs.flutter.dev/get-started/install)
- [Supabase CLI](https://supabase.com/docs/guides/cli) (`npm i -g supabase`)
- [Docker](https://docs.docker.com/get-docker/) (for `supabase start`)

## Local multiplayer setup

### 1. Start the local Supabase stack

```bash
supabase start
```

Note the `API URL`, `anon key`, `service_role key`, and `DB URL` from the output.

### 2. Enable anonymous auth

In `supabase/config.toml`, ensure:

```toml
[auth]
enable_anonymous_sign_ins = true
```

Then restart: `supabase stop && supabase start`.

### 3. Create the environment file for the Edge Function

```bash
cat > supabase/.env.local <<'EOF'
TICHU_AUTHORITY_URL=http://host.docker.internal:8081
TICHU_AUTHORITY_PROXY_SECRET=dev-secret
EOF
```

On Linux, use `http://172.17.0.1:8081` instead of `host.docker.internal`.

### 4. Start the authority server

Without Postgres projection (simpler, lobby state is in-memory only):

```bash
TICHU_AUTHORITY_PROXY_SECRET=dev-secret \
  dart run tool/supabase_authority.dart
```

With Postgres projection and durable lobby state (recommended):

```bash
TICHU_AUTHORITY_PROXY_SECRET=dev-secret \
SUPABASE_URL=http://127.0.0.1:54321 \
SUPABASE_SERVICE_ROLE_KEY=<service-role-key> \
SUPABASE_DB_URL=postgresql://postgres:postgres@127.0.0.1:54322/postgres?sslmode=disable \
  dart run tool/supabase_authority.dart
```

The authority bootstraps projection tables and RLS policies on startup.

### 5. Serve the Edge Function

```bash
supabase functions serve --env-file supabase/.env.local
```

### 6. Run the Flutter client

```bash
flutter run -d chrome \
  --dart-define=TICHU_BACKEND=supabase \
  --dart-define=SUPABASE_URL=http://127.0.0.1:54321 \
  --dart-define=SUPABASE_ANON_KEY=<anon-key>
```

The client calls the Edge Function `tichu`; another name goes in
`--dart-define=TICHU_SUPABASE_FUNCTION_NAME=<name>`.

### 7. Open a second client

Use an incognito window or a separate Chromium profile so each tab gets its own anonymous Supabase session. One player creates a lobby, shares the 5-digit code, and the other joins.

## Production deployment

The authority server needs a persistent host reachable by the Edge Function.

### Authority server

`tool/supabase_authority.dart` is a standalone Dart HTTP server. Deploy it wherever you can run a long-lived Dart process:

- **Cloud Run / Fly.io / Railway**: build with `dart compile exe tool/supabase_authority.dart -o authority` and deploy the binary.
- **Docker**: the repository's `Dockerfile` builds a distroless image; it is
  published to `ghcr.io/mariogini/tichu-authority`. An Oracle Cloud VM setup
  (Caddy for HTTPS, compose) is in
  [deploy/authority/README.md](../deploy/authority/README.md).
- **VPS**: run directly with `dart run`.

Environment variables for the authority:

| Variable | Required | Description |
|----------|----------|-------------|
| `TICHU_AUTHORITY_PROXY_SECRET` | Yes | Shared secret the Edge Function sends in `x-tichu-proxy-secret` |
| `SUPABASE_URL` | For projections | Supabase project URL |
| `SUPABASE_SERVICE_ROLE_KEY` | For projections | Service role key (authority is the only writer) |
| `SUPABASE_DB_URL` | For projections + durability | Direct Postgres connection string |

### Supabase project

1. Create a project at [supabase.com](https://supabase.com) or self-host.
2. Enable anonymous auth in Authentication → Settings.
3. Deploy the Edge Function:

```bash
supabase functions deploy tichu
```

4. Set Edge Function secrets:

```bash
supabase secrets set \
  TICHU_AUTHORITY_URL=https://your-authority-host:8081 \
  TICHU_AUTHORITY_PROXY_SECRET=your-production-secret
```

### Flutter client

Build for web with the Supabase backend:

```bash
flutter build web \
  --dart-define=TICHU_BACKEND=supabase \
  --dart-define=SUPABASE_URL=https://your-project.supabase.co \
  --dart-define=SUPABASE_ANON_KEY=<anon-key>
```

Host the `build/web/` output on any static host (Supabase Storage, Vercel, Netlify, etc.).

## Testing

### In-process (no network)

```bash
flutter test test/services/
```

All contract tests run against `TableAuthority` with a static engine. This validates lobby lifecycle, seat assignment, heartbeat presence, action idempotency, round acknowledgement gating, and Postgres projection fan-out.

### Authority server over HTTP

```bash
flutter test test/services/supabase/supabase_authority_server_test.dart
```

Starts a real `HttpServer` on a random port and exercises the full create → seat → start → play → heartbeat path.

### Manual multi-client

Open two browser windows against the same Supabase stack (see steps 6–7 above). For failure-mode testing:

- Throttle one client to Slow 3G in DevTools.
- Disable the network for one client and observe the heartbeat timeout marking them offline.
- Verify stale-revision rejection by having both clients race to submit.

## Known limitations

- **No crash recovery.** Lobbies and matches live only in the authority's memory; a restart loses them. Recovery could store the engine state with `encodeEngineState` / `decodeEngineState` (`lib/game/engine_state_codec.dart`, used today by the search workers).
- **No lobby expiry.** Abandoned lobbies stay in memory and Postgres until the authority restarts. A TTL sweep would fix this.
- **Anonymous auth only.** There are no real user accounts. Each browser session is a separate anonymous identity. The projection RLS is sound but tied to ephemeral UUIDs.
- **Single-process authority.** No horizontal scaling or failover. Fine for small-scale play.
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
