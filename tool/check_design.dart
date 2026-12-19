import 'dart:io';

import 'package:analyzer/dart/analysis/analysis_context_collection.dart';
import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/diagnostic/diagnostic.dart';
import 'package:path/path.dart' as p;

import 'design_rules.dart';
import 'infrastructure_rules.dart';
import 'workspace.dart';

// The file is resolved by Dart in the workspace. Its logical location selects
// exactly the same policy as the equivalent production package.
typedef Fixture = ({String path, String expected});

Future<void> main() async {
  final workspace = Workspace();
  final failures = workspace.violations;
  for (final package in workspace.packages.values) {
    checkInfrastructureManifest(package, failures);
  }
  final fixtures = <String, Fixture>{};
  final temp = Directory('tool').createTempSync('cases_');
  try {
    for (final file in Directory(
      'tool/fixtures',
    ).listSync().whereType<File>()) {
      if (!file.path.endsWith('.fixture')) continue;
      final name = p.basenameWithoutExtension(file.path);
      final parts = name.split('.');
      final source = File(p.join(temp.path, '${parts.first}.dart'));
      file.copySync(source.path);
      fixtures[source.path] = (
        path: switch (parts[1]) {
          'accountdomain' => '$accountRoot/account_domain/lib/case.dart',
          'accountapp' => '$accountRoot/account_application/lib/case.dart',
          'accountdata' => '$accountRoot/account_data/lib/case.dart',
          'accountview' => '$accountRoot/account_presentation/lib/case.dart',
          'playbackdata' => '$playbackRoot/playback_data/lib/case.dart',
          'playbackdomain' => '$playbackRoot/playback_domain/lib/case.dart',
          'playbackview' => '$playbackRoot/playback_presentation/lib/case.dart',
          'playbackapp' => '$playbackRoot/playback_application/lib/case.dart',
          'catalogueview' =>
            '$catalogueRoot/catalogue_presentation/lib/case.dart',
          'catalogueapp' =>
            '$catalogueRoot/catalogue_application/lib/case.dart',
          'cataloguedata' => '$catalogueRoot/catalogue_data/lib/case.dart',
          'protectionapp' =>
            '$protectionRoot/protection_application/lib/case.dart',
          'libraryapp' => '$libraryRoot/library_application/lib/case.dart',
          'guideapp' => '$guideRoot/guide_application/lib/case.dart',
          'navigation' => '$navigationPath/lib/case.dart',
          'player' => '$playerAdapter/lib/src/engine.dart',
          'playercore' => '$playerCore/lib/player_core.dart',
          'database' => '$databaseAdapter/lib/database_sqlite.dart',
          'dbcore' => '$databaseCore/lib/database_core.dart',
          'vault' => '$vaultAdapter/lib/vault_platform.dart',
          'vaultcore' => '$vaultCore/lib/vault_core.dart',
          'adapter' => '$adapterPath/lib/network_dio.dart',
          'contract' => '$corePath/lib/network_core.dart',
          'androidstorage' => '$hostPath/lib/android_storage.dart',
          'hostlib' => '$hostPath/lib/test/case.dart',
          'host' => '$hostPath/lib/case.dart',
          'library' => '$design/lib/src/case.dart',
          'seekbar' => '$design/lib/src/seek_bar.dart',
          'foundation' => '$design/lib/src/foundations.dart',
          'domain' => 'lib/schedule.dart',
          'consumer' => 'examples/gallery/lib/case.dart',
          _ => throw StateError(name),
        },
        expected: parts.last,
      );
    }
    if (!fixtures.values.any((f) => f.expected == 'pass') ||
        !fixtures.values.any((f) => f.expected != 'pass')) {
      throw StateError('Positive and negative fixtures required');
    }
    final contexts = AnalysisContextCollection(
      includedPaths: [Directory.current.path],
    );
    try {
      for (final file in [...workspace.files, ...fixtures.keys]) {
        final absolute = p.normalize(p.absolute(file));
        final result = await contexts
            .contextFor(absolute)
            .currentSession
            .getResolvedUnit(absolute);
        if (result is! ResolvedUnitResult)
          throw StateError('Cannot resolve $file: $result');
        for (final diagnostic in result.diagnostics) {
          if (diagnostic.severity == Severity.error)
            failures.add(diagnostic.toString());
        }
        final fixture = fixtures[file];
        final rules = DesignRules(workspace, result, fixture?.path ?? file)
          ..run();
        if (fixture == null || fixture.expected == 'pass') {
          failures.addAll(rules.errors.values);
        } else if (!rules.errors.keys.any(
          (key) => key.startsWith('${fixture.expected}:'),
        )) {
          failures.add(
            '$file expected ${fixture.expected}, got ${rules.errors.values}',
          );
        }
      }
    } finally {
      await contexts.dispose();
    }
  } finally {
    temp.deleteSync(recursive: true);
  }
  if (failures.isNotEmpty) {
    stderr.writeln(failures.join('\n'));
    exitCode = 1;
  } else {
    stdout.writeln(
      'Workspace checks passed for ${workspace.files.length} sources and ${fixtures.length} fixtures.',
    );
  }
}
