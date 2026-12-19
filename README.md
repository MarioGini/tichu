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

## Run it yourself

The app runs on the web and on Linux. On Ubuntu/Debian, `tool/setup.sh`
installs everything needed (Flutter, system packages, Python tools), or
updates it later.

```
tool/setup.sh
flutter run -d linux     # or: -d chrome
```

Online games use [Supabase](https://supabase.com) to find games and connect
the players. Without a Supabase project you can still play against the AI.
To use your own project, set it up as described in
[doc/multiplayer.md](doc/multiplayer.md) and pass its URL and key:

```
flutter run -d chrome \
  --dart-define=SUPABASE_URL=https://your-project.supabase.co \
  --dart-define=SUPABASE_ANON_KEY=your-anon-key
```

For a web release, `tool/build_web.sh build` also compiles the parts that
make the bots fast in the browser.

## More documentation

- [doc/multiplayer.md](doc/multiplayer.md): how online games work, Supabase
  setup, game records
- [deploy/authority/README.md](deploy/authority/README.md): the optional
  game server
- [rl/README.md](rl/README.md): training the AI and running bot matches
