/// The build of the app: the git commit it was made from, which CI passes
/// as `--dart-define=TICHU_COMMIT=<sha>`; `dev` for a build without it.
/// Game records and client logs carry it, so they show which build a
/// device ran.
const String appVersion = String.fromEnvironment(
  'TICHU_COMMIT',
  defaultValue: 'dev',
);
