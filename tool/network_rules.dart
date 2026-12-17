import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';

import 'workspace.dart';

const networkRoot = 'packages/shared/network';
const adapterPath = '$networkRoot/network_dio';
const corePath = '$networkRoot/network_core';
const testingPath = '$networkRoot/network_testing';
const hostPath = 'apps/guidecast';

/// Used for manifest edges, imports (including conditional ones) and exports.
String? networkBoundary(String path, String dependency, {required bool test}) {
  if (dependency == 'dio' && path != adapterPath) return 'vendor';
  if (dependency == 'network_dio' && path != adapterPath && path != hostPath)
    return 'adapter';
  if (!test && dependency == 'network_testing' && path != testingPath)
    return 'test-only';
  if (path == corePath && !test && dependency != 'network_core')
    return 'pure-core';
  return null;
}

void checkNetworkManifest(Package package, List<String> failures) {
  final regular = package.dependencies();
  for (final name in package.dependencies(tests: true)) {
    final rule = networkBoundary(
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

/// Inspect the resolved public surface, including inferred returns, typedefs,
/// nested generics and barrels. A private implementation may freely use Dio.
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
    if (isDio(type.element) || isDio(type.alias?.element)) return true;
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
    if (isDio(element)) return true;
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
