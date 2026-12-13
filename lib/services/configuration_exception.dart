/// The build's settings (`--dart-define`) do not give the app what it
/// needs, e.g. a backend without its Supabase project. Shown instead of the
/// app at startup.
class ConfigurationException implements Exception {
  const ConfigurationException(this.message);

  final String message;

  @override
  String toString() => message;
}
