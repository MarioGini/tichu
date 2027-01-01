import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// What each file and folder directly under lib may import from the others.
const _mayImport = {
  'app_version.dart': <String>{},
  'theme': <String>{},
  'game': {'app_version.dart'},
  'agents': {'game'},
  'headless': {'game', 'agents'},
  'profile': {'game', 'agents'},
  'services': {'app_version.dart', 'game', 'agents'},
  'widgets': {'game', 'theme'},
  'screens': {
    'app_version.dart',
    'game',
    'agents',
    'profile',
    'services',
    'theme',
    'widgets',
  },
  'main.dart': {'screens', 'services', 'theme'},
};

/// What runs without Flutter: the command line tools are compiled with
/// `dart compile`.
const _pureDart = {'app_version.dart', 'game', 'agents', 'headless'};

final _flutterUri = RegExp('^(package:(flutter|material_ui)/|dart:ui)');

/// Every quoted Dart file or library: imports, exports, parts and the
/// alternatives of conditional imports.
final _quotedUri = RegExp(
  r'''["']((?:dart:|package:)[^"']+|[^"']+\.dart)["']''',
);

typedef _Source = ({String path, String module, List<Uri> uris});

/// The Dart files of lib; relative URIs are resolved to package URIs.
List<_Source> _sources() => [
  for (final entity in Directory('lib').listSync(recursive: true))
    if (entity is File && entity.path.endsWith('.dart'))
      (
        path: entity.path,
        module: entity.uri.pathSegments[1],
        uris: [
          for (final match in _quotedUri.allMatches(entity.readAsStringSync()))
            Uri.parse(
              'package:tichu/${entity.uri.pathSegments.skip(1).join('/')}',
            ).resolve(match[1]!),
        ],
      ),
];

void main() {
  final sources = _sources();

  test('everything directly under lib has a rule', () {
    expect({for (final source in sources) source.module}, {..._mayImport.keys});
  });

  test('the folders of lib import only the ones they may', () {
    expect([
      for (final (:path, :module, :uris) in sources)
        for (final uri in uris)
          if (uri.isScheme('package') && uri.pathSegments.first == 'tichu')
            if (uri.pathSegments[1] != module &&
                !(_mayImport[module]?.contains(uri.pathSegments[1]) ?? false))
              '$path -> $uri',
    ], isEmpty);
  });

  test('the rules, the bots and the tools run without Flutter', () {
    expect([
      for (final (:path, :module, :uris) in sources)
        if (_pureDart.contains(module))
          for (final uri in uris)
            if (_flutterUri.hasMatch('$uri')) '$path -> $uri',
    ], isEmpty);
  });
}
