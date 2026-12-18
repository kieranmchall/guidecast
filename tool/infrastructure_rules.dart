import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';

import 'workspace.dart';

const playerAdapter = 'packages/shared/player/player_mpv';
const playerCore = 'packages/shared/player/player_core';
const playerTesting = 'packages/shared/player/player_testing';
const playerVendors = {'media_kit', 'media_kit_video', 'libmpv', 'mpv_dart'};
const nativeAdapters = {vaultAdapter, playerAdapter};
const databaseAdapter = 'packages/shared/database/database_sqlite';
const databaseCore = 'packages/shared/database/database_core';
const databaseTesting = 'packages/shared/database/database_testing';
const databaseVendors = {'sqlite3', 'sqflite', 'sqflite_common', 'drift'};
const vaultAdapter = 'packages/shared/vault/vault_platform';
const vaultCore = 'packages/shared/vault/vault_core';
const vaultTesting = 'packages/shared/vault/vault_testing';
const vaultVendors = {
  'flutter_secure_storage',
  'flutter_secure_storage_macos',
  'flutter_keychain',
};
const networkRoot = 'packages/shared/network';
const adapterPath = '$networkRoot/network_dio';
const corePath = '$networkRoot/network_core';
const testingPath = '$networkRoot/network_testing';
const hostPath = 'apps/guidecast';

const navigationPath = 'packages/features/navigation/navigation_presentation';
const playbackRoot = 'packages/features/playback';
const _playbackDependencies = {
  'playback_domain': <String>{},
  'playback_application': {'playback_domain'},
  'playback_presentation': {
    'playback_application',
    'playback_domain',
    'bloc',
    'flutter_bloc',
    'design_system',
    'flutter',
  },
  'playback_data': {
    'crypto',
    'database_core',
    'playback_domain',
    'network_core',
    'player_core',
    'vault_core',
  },
};
const libraryRoot = 'packages/features/library';
const _libraryDependencies = {
  'library_domain': <String>{},
  'library_application': {'library_domain'},
  'library_data': {'library_domain', 'database_core'},
  'library_presentation': {
    'library_application',
    'library_domain',
    'design_system',
    'flutter',
    'bloc',
    'flutter_bloc',
  },
};
const protectionRoot = 'packages/features/protection';
const _protectionDependencies = {
  'protection_domain': <String>{},
  'protection_application': {'protection_domain'},
  'protection_data': {
    'protection_domain',
    'database_core',
    'vault_core',
    'crypto',
  },
  'protection_presentation': {
    'protection_application',
    'protection_domain',
    'design_system',
    'flutter',
    'bloc',
    'flutter_bloc',
  },
};
const guideRoot = 'packages/features/guide';
const _guideDependencies = {
  'guide_domain': <String>{},
  'guide_application': {'guide_domain'},
  'guide_data': {
    'guide_domain',
    'network_core',
    'vault_core',
    'database_core',
    'xml',
  },
  'guide_presentation': {
    'guide_application',
    'guide_domain',
    'design_system',
    'flutter',
    'bloc',
    'flutter_bloc',
  },
};
const catalogueRoot = 'packages/features/catalogue';
const _catalogueDependencies = {
  'catalogue_domain': <String>{},
  'catalogue_application': {'catalogue_domain'},
  'catalogue_data': {
    'catalogue_domain',
    'database_core',
    'network_core',
    'vault_core',
  },
  'catalogue_presentation': {
    'catalogue_domain',
    'catalogue_application',
    'design_system',
    'flutter',
    'bloc',
    'flutter_bloc',
  },
};
const accountRoot = 'packages/features/account';
const _accountDependencies = {
  'account_domain': <String>{},
  'account_application': {'account_domain'},
  'account_data': {'account_domain', 'network_core', 'vault_core'},
  'account_presentation': {
    'account_domain',
    'account_application',
    'design_system',
    'flutter',
    'bloc',
    'flutter_bloc',
  },
};

/// Used for manifest edges, imports (including conditional ones) and exports.
String? infrastructureBoundary(
  String path,
  String dependency, {
  required bool test,
}) {
  if (dependency == 'ffi' && !nativeAdapters.contains(path)) return 'vendor';
  if (playerVendors.contains(dependency) && path != playerAdapter)
    return 'vendor';
  if (dependency == 'player_mpv' && path != playerAdapter && path != hostPath)
    return 'adapter';
  if (!test && dependency == 'player_testing' && path != playerTesting)
    return 'test-only';
  if (path == playerCore && !test && dependency != 'player_core')
    return 'pure-core';
  if (databaseVendors.contains(dependency) && path != databaseAdapter)
    return 'vendor';
  if (dependency == 'database_sqlite' &&
      path != databaseAdapter &&
      path != hostPath)
    return 'adapter';
  if (!test && dependency == 'database_testing' && path != databaseTesting)
    return 'test-only';
  if (path == databaseCore && !test && dependency != 'database_core')
    return 'pure-core';
  if (vaultVendors.contains(dependency) && path != vaultAdapter)
    return 'vendor';
  if (dependency == 'vault_platform' &&
      path != vaultAdapter &&
      path != hostPath)
    return 'adapter';
  if (!test && dependency == 'vault_testing' && path != vaultTesting)
    return 'test-only';
  if (path == vaultCore && !test && dependency != 'vault_core')
    return 'pure-core';
  if (dependency == 'dio' && path != adapterPath) return 'vendor';
  if (dependency == 'network_dio' && path != adapterPath && path != hostPath)
    return 'adapter';
  if (!test && dependency == 'network_testing' && path != testingPath)
    return 'test-only';
  if (path == corePath && !test && dependency != 'network_core')
    return 'pure-core';
  if (!test) {
    if (path == navigationPath &&
        !{
          'navigation_presentation',
          'flutter',
          'design_system',
          'bloc',
          'flutter_bloc',
        }.contains(dependency))
      return 'navigation-layer';
    for (final entry in _playbackDependencies.entries) {
      if (path == '$playbackRoot/${entry.key}' &&
          dependency != entry.key &&
          !entry.value.contains(dependency)) {
        return 'playback-layer';
      }
    }
    for (final entry in _catalogueDependencies.entries) {
      if (path == '$catalogueRoot/${entry.key}' &&
          dependency != entry.key &&
          !entry.value.contains(dependency)) {
        return 'catalogue-layer';
      }
    }
    for (final entry in _libraryDependencies.entries) {
      if (path == '$libraryRoot/${entry.key}' &&
          dependency != entry.key &&
          !entry.value.contains(dependency)) {
        return 'library-layer';
      }
    }
    for (final entry in _protectionDependencies.entries) {
      if (path == '$protectionRoot/${entry.key}' &&
          dependency != entry.key &&
          !entry.value.contains(dependency)) {
        return 'protection-layer';
      }
    }
    for (final entry in _guideDependencies.entries) {
      if (path == '$guideRoot/${entry.key}' &&
          dependency != entry.key &&
          !entry.value.contains(dependency)) {
        return 'guide-layer';
      }
    }
    for (final entry in _accountDependencies.entries) {
      if (path == '$accountRoot/${entry.key}' &&
          dependency != entry.key &&
          !entry.value.contains(dependency)) {
        return 'account-layer';
      }
    }
  }
  return null;
}

void checkInfrastructureManifest(Package package, List<String> failures) {
  final regular = package.dependencies();
  for (final name in package.dependencies(tests: true)) {
    final rule = infrastructureBoundary(
      package.path,
      name,
      test: !regular.contains(name),
    );
    if (rule != null)
      failures.add('${package.path}/pubspec.yaml [$rule] $name');
  }
}

bool isDio(Element? element) {
  final uri = element?.library?.uri;
  return uri?.scheme == 'package' && uri!.pathSegments.first == 'dio';
}

bool isPlayerVendor(Element? element) {
  final uri = element?.library?.uri;
  return uri?.scheme == 'package' &&
      playerVendors.contains(uri!.pathSegments.first);
}

bool isFfi(Element? element) {
  final uri = element?.library?.uri;
  return uri?.toString() == 'dart:ffi' ||
      (uri?.scheme == 'package' && uri!.pathSegments.first == 'ffi');
}

bool isVaultVendor(Element? element) {
  final uri = element?.library?.uri;
  return uri?.scheme == 'package' &&
      vaultVendors.contains(uri!.pathSegments.first);
}

bool isDatabaseVendor(Element? element) {
  final uri = element?.library?.uri;
  return uri?.scheme == 'package' &&
      databaseVendors.contains(uri!.pathSegments.first);
}

bool _vendor(Element? element) =>
    isDio(element) ||
    isPlayerVendor(element) ||
    isFfi(element) ||
    isVaultVendor(element) ||
    isDatabaseVendor(element);

/// Inspect the resolved public surface, including inferred returns, typedefs,
/// nested generics and barrels. A private implementation may use its vendor.
bool exposesVendor(LibraryElement library, {required bool adapter}) {
  final seen = <DartType>{};
  bool contains(DartType type) {
    // An untyped public getter implicitly returns dynamic, which would let a
    // vendor handle escape even though its declaring type is hidden.
    if (adapter &&
        (type is DynamicType ||
            (type is InterfaceType && type.element.isPrivate)))
      return true;
    if (!seen.add(type)) return false;
    if (_vendor(type.element) || _vendor(type.alias?.element)) return true;
    if (type is FunctionType) {
      return contains(type.returnType) ||
          type.formalParameters.any((p) => contains(p.type)) ||
          type.typeParameters.any((p) => p.bound != null && contains(p.bound!));
    }
    if (type is RecordType)
      return [
        ...type.namedFields,
        ...type.positionalFields,
      ].any((field) => contains(field.type));
    return type is InterfaceType && type.typeArguments.any(contains);
  }

  bool exposed(Element element) {
    if (element.isPrivate) return false;
    if (_vendor(element)) return true;
    if (element is TypeParameterizedElement &&
        element.typeParameters.any(
          (p) => p.bound != null && contains(p.bound!),
        ))
      return true;
    if (element is ExecutableElement) return contains(element.type);
    if (element is VariableElement) return contains(element.type);
    if (element is TypeAliasElement) return contains(element.aliasedType);
    if (element is ExtensionElement && contains(element.extendedType))
      return true;
    if (element is InterfaceElement &&
        (element.allSupertypes.any(contains) ||
            element.constructors.any(exposed) ||
            element.interfaceMembers.values.any(
              (member) =>
                  member.library.uri.scheme != 'dart' && exposed(member),
            ))) {
      return true;
    }
    if (element is InstanceElement) {
      return element.fields.any(exposed) ||
          element.methods.any(exposed) ||
          element.getters.any(exposed) ||
          element.setters.any(exposed);
    }
    return false;
  }

  return library.exportNamespace.definedNames2.values.any(exposed);
}
