/// A lobby or match request the table services refuse: an unknown lobby,
/// match or access token, a taken seat, a request only
/// the host may make... The caller asked for something that is not
/// possible now; the device hosting the game answers it with an error.
class RequestRejectedException implements Exception {
  const RequestRejectedException(this.message);

  final String message;

  @override
  String toString() => 'Request rejected: $message';
}
