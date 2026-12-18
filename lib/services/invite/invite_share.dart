import 'package:tichu/services/invite/invite_share_web.dart'
    if (dart.library.io) 'package:tichu/services/invite/invite_share_io.dart'
    as impl;

/// Opens the system share sheet with [text] where the platform has one
/// (browsers with the Web Share API, mostly on phones). Returns false where
/// it has none; the caller then copies the invite instead.
bool shareInvite({required String text}) => impl.shareInvite(text: text);

/// Removes the invite (`?join=`) from the address bar, so reloading the
/// page does not show the invite again. Does nothing outside the browser.
void clearInviteFromAddressBar() => impl.clearInviteFromAddressBar();
