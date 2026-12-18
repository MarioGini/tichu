import 'dart:js_interop';

import 'package:tichu/services/invite/invite_link.dart';

@JS('navigator')
external _Navigator get _navigator;

extension type _Navigator._(JSObject _) implements JSObject {
  /// Null in browsers without the Web Share API.
  @JS('share')
  external JSFunction? get shareFunction;

  external _Promise share(_ShareData data);
}

extension type _ShareData._(JSObject _) implements JSObject {
  external factory _ShareData({String title, String text});
}

extension type _Promise._(JSObject _) implements JSObject {
  @JS('catch')
  external _Promise catchError(JSFunction onRejected);
}

@JS('window.location.href')
external String get _href;

@JS('window.history')
external _History get _history;

extension type _History._(JSObject _) implements JSObject {
  external void replaceState(JSAny? data, String unused, String url);
}

bool shareInvite({required String text}) {
  if (_navigator.shareFunction == null) return false;
  // The text carries the link already; a separate url makes some apps
  // show it twice. Closing the sheet rejects the promise: nothing to do.
  _navigator
      .share(_ShareData(title: 'Tichu', text: text))
      .catchError(((JSAny? _) {}).toJS);
  return true;
}

void clearInviteFromAddressBar() {
  final page = Uri.parse(_href);
  if (!page.queryParameters.containsKey(inviteQueryParameter)) return;
  final rest = {...page.queryParameters}..remove(inviteQueryParameter);
  final url = Uri(
    scheme: page.scheme,
    userInfo: page.userInfo,
    host: page.host,
    port: page.hasPort ? page.port : null,
    path: page.path,
    queryParameters: rest.isEmpty ? null : rest,
    fragment: page.hasFragment ? page.fragment : null,
  ).toString();
  _history.replaceState(null, '', url);
}
