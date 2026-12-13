/// The build of the app: the git commit it was made from, which CI passes
/// as `--dart-define=TICHU_COMMIT=<sha>`; `dev` for a build without it.
/// Game records and client logs carry it, so they show which build a
/// device ran.
const String appVersion = String.fromEnvironment(
  'TICHU_COMMIT',
  defaultValue: 'dev',
);

/// The pull request the build comes from: the one merged into `develop`
/// (CI reads it from the merge commit) or the one CI checks. CI passes it as
/// `--dart-define=TICHU_PR=<number>`; empty without it.
const String appPullRequest = String.fromEnvironment('TICHU_PR');

/// The build for people to read, e.g. `PR #100 · f224cd7`, or `dev`.
String get appBuildLabel =>
    buildLabel(commit: appVersion, pullRequest: appPullRequest);

/// The label of a build of [commit] from [pullRequest] (empty: none).
String buildLabel({required String commit, required String pullRequest}) {
  final shortCommit = commit.length > 7 ? commit.substring(0, 7) : commit;
  return pullRequest.isEmpty ? shortCommit : 'PR #$pullRequest · $shortCommit';
}
