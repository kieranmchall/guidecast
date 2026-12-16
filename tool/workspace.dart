import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

const design = 'packages/shared/design_system';

Iterable<File> sources(Directory dir) sync* {
  for (final entry in dir.listSync(followLinks: false)) {
    if (entry is Directory) {
      if (!{
        '.git',
        '.dart_tool',
        'build',
        '.plugin_symlinks',
      }.contains(p.basename(entry.path))) {
        yield* sources(entry);
      }
    } else if (entry is File) {
      yield entry;
    }
  }
}

class Package {
  Package(this.path, this.manifest);
  final String path;
  final YamlMap manifest;
  String get name => manifest['name'] as String;
  Set<String> dependencies({bool tests = false}) => {
    for (final key in ['dependencies', if (tests) 'dev_dependencies'])
      ...?(manifest[key] as YamlMap?)?.keys.cast<String>(),
  };
}

class Workspace {
  final packages = <String, Package>{};
  final files = <String>[];
  final violations = <String>[];

  Workspace() {
    for (final file in sources(Directory.current)) {
      final path = p.relative(file.path);
      if (path.endsWith('.dart') && !p.isWithin('tool', path)) files.add(path);
      if (p.basename(path) == 'pubspec.yaml') {
        final pkg = Package(
          p.dirname(path),
          loadYaml(file.readAsStringSync()) as YamlMap,
        );
        packages[pkg.name] = pkg;
      }
    }
    final members = (owner('.').manifest['workspace'] as YamlList)
        .cast<String>();
    for (final pkg in packages.values) {
      if (pkg.path == '.') continue;
      if (!members.contains(pkg.path))
        violations.add('Unregistered workspace member: ${pkg.path}');
      final deps = pkg.dependencies();
      if (pkg.path == design &&
          deps.difference({'flutter', 'material_ui'}).isNotEmpty) {
        violations.add('Design system must stay independent: $deps');
      }
      if (pkg.path != design &&
          deps.intersection({'material_ui', 'cupertino_ui'}).isNotEmpty) {
        violations.add(
          '${pkg.name}: visual dependencies belong in design_system',
        );
      }
      if (pkg.name.endsWith('_domain') || pkg.name.endsWith('_application')) {
        for (final dep in deps) {
          if (dep == 'flutter' ||
              dep == 'design_system' ||
              (packages.containsKey(dep) && !dep.endsWith('_domain'))) {
            violations.add('${pkg.name}: invalid inward dependency $dep');
          }
        }
      }
    }
    final visited = <String>{};
    void visit(String name, Set<String> ancestors) {
      if (ancestors.contains(name))
        violations.add('Package cycle: $ancestors -> $name');
      if (!visited.add(name)) return;
      for (final dep in packages[name]!.dependencies().where(
        packages.containsKey,
      )) {
        visit(dep, {...ancestors, name});
      }
    }

    for (final name in packages.keys) {
      visit(name, {});
    }
  }

  Package owner(String file) => packages.values
      .where((pkg) => pkg.path == '.' || p.isWithin(pkg.path, file))
      .reduce((a, b) => a.path.length > b.path.length ? a : b);
}
