# Tichu

The card game Tichu for four players in two teams: play with friends online,
or on your own against AI players.

**[Play in the browser](https://mariogini.github.io/tichu/)**: nothing to
install, on desktop or phone.

## Ways to play

- **Play vs AI**: you and a bot partner against two bots. Works offline.
- **With friends**: choose *Create game* and share the invite link or the
  5-digit join code. Bots can fill empty seats.
- **Open games**: join a public game from the list on the home screen.
- **Watch AI**: four bots play each other.

New to Tichu? *How to play* in the app explains the rules.

The player who creates an online game hosts it on their device, so keep the
app open until the game is over. If another player drops out, a bot plays
for them until they are back.

## Build and run

The app runs on the web and on Linux.

### Setup

On Ubuntu/Debian, one script installs everything needed (Flutter, system
packages, Python tools). Rerun it to update after a version bump.

```
git clone https://github.com/MarioGini/tichu.git
cd tichu
tool/setup.sh
```

If `flutter` is not found afterwards, add it to your `PATH` as the script
prints at the end.

### Run

```
flutter run -d linux     # or: -d chrome
```

In the browser the bots are several times slower unless you run
`tool/build_web.sh` first. It compiles their neural nets to WebAssembly and
their endgame search to a web worker. Run it again when that code changes.

### Release builds

```
flutter build linux         # build/linux/x64/release/bundle/tichu
tool/build_web.sh build     # build/web, includes the step above
```

The Linux app needs the whole `bundle` folder, not just the executable. The
web build is static files for any web server. To serve it from a
subdirectory, add `--base-href /tichu/`; `tool/build_web.sh build` passes
extra options on to `flutter build web`. It builds the app twice: as
WebAssembly for Chrome and Edge, where it starts faster, and as JavaScript for
the other browsers.

### Online games

Online games use [Supabase](https://supabase.com) to find games and connect
the players. Without a Supabase project you can still play against the AI.
To use your own project, set it up as described in
[doc/multiplayer.md](doc/multiplayer.md) and pass its URL and key to any of
the run or build commands above:

```
flutter run -d chrome \
  --dart-define=SUPABASE_URL=https://your-project.supabase.co \
  --dart-define=SUPABASE_ANON_KEY=your-anon-key
```

### Tests and checks

CI runs these on every pull request into `develop`:

```
dart format .
flutter analyze
flutter test
```

CI also plays a full game against the bots in the web build, in Chrome. To
run it yourself, build the web app first (`tool/build_web.sh build`):

```
cd tool/web_game
npm ci
node play.mjs
```

Pull requests that change the UI get screenshots of the main screens, linked
in a comment. `flutter test tool/ui_preview --update-goldens` writes them to
`tool/ui_preview/out/`.

For the Python code in `rl/`:

```
rl/.venv/bin/ruff check .
rl/.venv/bin/ruff format .
rl/.venv/bin/ty check
```

## More documentation

- [doc/multiplayer.md](doc/multiplayer.md): how online games work, Supabase
  setup, game records
- [doc/sounds.md](doc/sounds.md): where the sounds come from
- [rl/README.md](rl/README.md): training the AI and running bot matches
