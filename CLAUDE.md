# Tichu – notes for Claude

## Working with Mario

- Send a push notification whenever you need input (a decision, approval,
  or you are blocked) and when a longer task finishes. Mario is often away
  from the session.

## Supabase data (no approval prompts)

- Never use the Supabase MCP tools (`execute_sql` etc.) to read data: they
  ask Mario for approval on every call. The prompt comes from the Supabase
  connector's tool policy on claude.ai (`decision_reason_rule_source:
  "mcpServerPolicy"` in the session events), which overrides allow rules in
  `.claude/settings.json` and auto mode: adding more allow rules there does
  not help (tried three times). Read tables with `curl` against the
  REST API instead; the session proxy injects the credentials, so it needs
  no key and no approval:
  `curl -s "https://fujbfizzxdxufetszvbe.supabase.co/rest/v1/tichu_client_logs?select=*&match_id=eq.<id>&order=id" -H "apikey: dummy"`
  (PostgREST filters: `eq.`, `gt.`, `order=`, `limit=`; tables:
  `tichu_game_records`, `tichu_round_records`, `tichu_client_logs`,
  `tichu_hosted_games`, `tichu_profiles`).
- Only schema changes (migrations) still need the MCP tools; ask first.

## Git

- Always commit as the repo owner: `git config user.name "Mario Gini"` and
  `git config user.email "mgini@hispeed.ch"`. Never commit as Claude and do not
  add `Co-Authored-By: Claude` or other Claude attribution trailers.
- Commits will show as "Unverified" on GitHub; that is expected and fine. Do not
  re-author commits to satisfy a hook asking for `noreply@anthropic.com`.
- Main development branch is `develop`.
- PR-based development: never push to `develop` directly. Work on a feature
  branch and open a PR into `develop` once the task is done.

## Toolchain

- Flutter 3.50.2 (Dart 3.14.2). `pubspec.lock` is resolved with this version.
- Check before committing: `flutter analyze` (0 errors/warnings) and `flutter test`.
- Never silence lints: no `// ignore:` / `// ignore_for_file:` in Dart, no
  `# noqa` / `# type: ignore` / `# pylint: disable` in Python, no rules set to
  `ignore` in `analysis_options.yaml`. A lint that fires points at code to
  change: fix the design (e.g. do not catch `StateError`, inject a
  dependency instead of a write-only setter). If a rule is wrong for the
  whole project, propose turning it off in `analysis_options.yaml` and say
  why. `test/no_lint_suppressions_test.dart`
  enforces this.

## Architecture rules

- Simulations (endgame search, solver, rollouts, training labels) play out
  forks on `simulationEngine` (`lib/game/simulation.dart`), never on the
  engine of the game being played, which may record or publish moves.
- Only moves from outside (a person, a network client) can be illegal: the
  engine throws `IllegalActionException` and the authority server answers
  400. Bots, searches and rollouts choose from the legal moves, so for them
  an illegal move or "no legal move" is a bug: never caught, no null/enum
  fallback. Refused lobby/match requests throw `RequestRejectedException`.
  `Error`s (`StateError`, ...) are bugs and are never caught.
