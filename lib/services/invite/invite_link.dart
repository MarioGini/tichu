/// Invite links: the web app's address with `?join=<code>`, which opens
/// the app with that game's invite.
library;

/// The query parameter that carries a game's join code.
const inviteQueryParameter = 'join';

/// The link that invites to the game with [joinCode]: [page] (the web
/// app's address) with the code as `?join=`, without a fragment.
Uri inviteUrl(Uri page, String joinCode) => page.removeFragment().replace(
  queryParameters: {...page.queryParameters, inviteQueryParameter: joinCode},
);

/// The join code an invite link [url] carries, or null.
String? joinCodeFromUrl(Uri url) {
  final code = url.queryParameters[inviteQueryParameter]?.trim();
  return code == null || !_codePattern.hasMatch(code) ? null : code;
}

/// Join codes are short: digits (local and peer games) or ids.
final _codePattern = RegExp(r'^[A-Za-z0-9-]{1,64}$');

/// The text an invite sends: the link where there is one, and the code.
String inviteMessage(String joinCode, {Uri? page}) => page == null
    ? 'Join my Tichu game with the code $joinCode.'
    : 'Join my Tichu game: ${inviteUrl(page, joinCode)}\n'
          '(or enter the code $joinCode)';
