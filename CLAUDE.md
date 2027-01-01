# Tichu – notes for Claude

## Working with Mario

- Send a push notification whenever you need input (a decision, approval,
  or you are blocked) and when a longer task finishes. Mario is often away
  from the session.

## Git

- Always commit as the repo owner: `git config user.name "Mario Gini"` and
  `git config user.email "mgini@hispeed.ch"`. Never commit as Claude and do not
  add `Co-Authored-By: Claude` or other Claude attribution trailers.
- Commits will show as "Unverified" on GitHub; that is expected and fine. Do not
  re-author commits to satisfy a hook asking for `noreply@anthropic.com`.
- Main development branch is `develop`.
- PR-based development: never push to `develop` directly. Work on a feature
  branch and open a PR into `develop` once the task is done.

## Pull requests and review

- Every PR is reviewed by a fresh agent before it is handed to Mario: a new
  subagent that did not write the change and gets only the PR's goal, the diff
  and this file. This is a standing request to start that one agent. Fix what
  it finds or say in the PR why not, and add a line to the PR description with
  what the review found.
- Aim for at most about 150 changed lines per PR (added plus deleted, without
  generated files, lock files and assets). Split larger work into PRs that
  each pass CI on their own. If a change cannot be split sensibly, say why in
  the PR description.
- A mistake that review catches a second time (search the review lines of
  past PR descriptions) becomes an automatic check: a lint rule, a test like
  `test/no_lint_suppressions_test.dart`, or a CI step, in the same PR or the
  next one. Do not add another reminder here instead.

## Toolchain

- Flutter 3.50.3 (Dart 3.14.3). `pubspec.lock` is resolved with this version.
  `tool/setup.sh` installs or updates the toolchain to the versions CI pins.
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
  forks on `simulationEngine` (`lib/agents/simulation.dart`), never on the
  engine of the game being played, which may record or publish moves.
- Only moves from outside (a person, a network client) can be illegal: the
  engine throws `IllegalActionException` and the device hosting the game
  answers with an error. Bots, searches and rollouts choose from the legal moves, so for them
  an illegal move or "no legal move" is a bug: never caught, no null/enum
  fallback. Refused lobby/match requests throw `RequestRejectedException`.
  `Error`s (`StateError`, ...) are bugs and are never caught.
- `lib/game` holds the rules and nothing about how to play well: it never
  imports `lib/agents` (`test/game/layers_test.dart`). `legalPlays` lists
  every legal play; the shortlist bots choose from is `botPlays` in
  `lib/agents/bot_plays.dart`.
