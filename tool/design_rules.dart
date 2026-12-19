import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:path/path.dart' as p;

import 'infrastructure_rules.dart';
import 'workspace.dart';

const _plumbing = {
  'Widget',
  'BuildContext',
  'State',
  'StatefulWidget',
  'StatelessWidget',
  'Key',
  'ValueKey',
  'GlobalKey',
  'UniqueKey',
  'FocusNode',
  'FocusScopeNode',
  'FocusManager',
  'WidgetsBinding',
  'WidgetsBindingObserver',
  'AppLifecycleState',
  'runApp',
  'VoidCallback',
  'ValueChanged',
  'ValueListenable',
  'Listenable',
  'ChangeNotifier',
};
const _testSupport = {
  'Size',
  'FontLoader',
  'LogicalKeyboardKey',
  'Offset',
  'Rect',
  'FakeViewPadding',
  'PointerScrollEvent',
  'Scrollable',
};
const _toolkits = {'flutter', 'material_ui', 'cupertino_ui'};
final _style = RegExp(
  r'(padding|margin|insets?|spacing|gap|colou?r|width|height|radius|size|decoration|style|theme|opacity|elevation|border|shadow|gradient|duration|curve|font|alignment|breakpoint|aspectRatio)$',
  caseSensitive: false,
);
final _color = RegExp(
  r'(?:#|0x)(?:[0-9a-f]{3,4}|[0-9a-f]{6}|[0-9a-f]{8})\b|\b(?:rgb|hsl)a?\s*\(',
  caseSensitive: false,
);

class DesignRules extends GeneralizingAstVisitor<void> {
  DesignRules(this.workspace, this.result, this.path);
  final Workspace workspace;
  final ResolvedUnitResult result;
  final String path;
  late final package = workspace.owner(path);
  late final library = package.path == design;
  late final test = {
    'test',
    'integration_test',
  }.contains(p.split(p.relative(path, from: package.path)).first);
  late final foundation = path == '$design/lib/src/foundations.dart';
  late final visual =
      library ||
      p.isWithin('apps', path) ||
      p.isWithin('examples', path) ||
      package.name.endsWith('_presentation') ||
      result.unit.directives.whereType<ImportDirective>().any(
        (d) => {
          'flutter',
          'design_system',
          'material_ui',
          'cupertino_ui',
        }.contains(d.uri.stringValue?.split(':').last.split('/').first),
      );
  final errors = <String, String>{};

  void fail(String code, AstNode node, String reason) {
    final line = result.lineInfo.getLocation(node.offset).lineNumber;
    errors['$code:$line'] = '$path:$line [$code] $reason';
  }

  void checkUri(UriBasedDirective node, StringLiteral source) {
    final raw = source.stringValue;
    if (raw == null) return;
    final uri = Uri.parse(raw).normalizePath();
    if (library &&
        node is ExportDirective &&
        uri.pathSegments.last == 'foundations.dart') {
      fail('private', node, 'Foundations cannot be exported');
    }
    if (uri.scheme == 'dart') {
      if (!test &&
          package.path == navigationPath &&
          !{'core', 'async', 'collection'}.contains(uri.path))
        fail('navigation-layer', node, raw);
      if (!test &&
          package.path.startsWith('$playbackRoot/') &&
          !{'async', 'collection', 'core'}.contains(uri.path)) {
        fail('playback-layer', node, raw);
      }
      if (!test &&
          package.path.startsWith('$accountRoot/') &&
          !{
            'async',
            'collection',
            'core',
            'math',
            'typed_data',
            if (package.name == 'account_data') 'convert',
          }.contains(uri.path)) {
        fail('account-layer', node, raw);
      }
      if (!test &&
          package.path.startsWith('$catalogueRoot/') &&
          !{
            'async',
            'collection',
            'core',
            'math',
            'typed_data',
            if (package.name == 'catalogue_data') ...['convert', 'isolate'],
          }.contains(uri.path)) {
        fail('catalogue-layer', node, raw);
      }
      if (!test &&
          package.path.startsWith('$guideRoot/') &&
          !{
            'core',
            'async',
            'collection',
            'typed_data',
            if (package.name == 'guide_data') ...['convert', 'isolate'],
          }.contains(uri.path) &&
          !(package.name == 'guide_data' &&
              node.toSource() == "import 'dart:io' show gzip;")) {
        fail('guide-layer', node, raw);
      }
      if (!test &&
          package.path.startsWith('$libraryRoot/') &&
          !{'core', 'async', 'collection'}.contains(uri.path)) {
        fail('library-layer', node, raw);
      }
      if (!test &&
          package.path.startsWith('$protectionRoot/') &&
          !{
            'core',
            'async',
            'collection',
            if (package.name == 'protection_data') ...[
              'convert',
              'math',
              'isolate',
            ],
          }.contains(uri.path)) {
        fail('protection-layer', node, raw);
      }
      if (uri.path == 'ffi') {
        if (!nativeAdapters.contains(package.path)) fail('vendor', node, raw);
        if (node is ExportDirective) fail('vendor-api', node, raw);
      }
      if (!test &&
          {
            corePath,
            vaultCore,
            databaseCore,
            playerCore,
          }.contains(package.path) &&
          !{
            'async',
            'collection',
            'convert',
            'core',
            'math',
            'typed_data',
          }.contains(uri.path)) {
        fail('pure-core', node, raw);
      }
      if (!library && uri.path == 'ui') fail('toolkit', node, raw);
      return;
    }
    if (uri.scheme != 'package') {
      final target = p.normalize(
        p.join(p.dirname(path), Uri.decodeComponent(uri.path)),
      );
      if (uri.hasScheme ||
          uri.hasAuthority ||
          p.isAbsolute(target) ||
          target.startsWith('../') ||
          workspace.owner(target) != package) {
        fail('boundary', node, raw);
      }
      return;
    }
    final name = uri.pathSegments.first;
    final violation = infrastructureBoundary(package.path, name, test: test);
    if (violation != null) fail(violation, node, raw);
    if (node is ExportDirective &&
        (name == 'dio' ||
            name == 'ffi' ||
            playerVendors.contains(name) ||
            vaultVendors.contains(name) ||
            databaseVendors.contains(name)))
      fail('vendor-api', node, raw);
    if (name != package.name &&
        !package.dependencies(tests: test).contains(name)) {
      fail('dependency', node, 'Undeclared dependency $name');
    }
    if (name != package.name && uri.pathSegments.contains('src') ||
        !library &&
            name == 'design_system' &&
            uri.path != 'design_system/design_system.dart') {
      fail('private', node, raw);
    }
    if (node is ExportDirective &&
        (_toolkits.contains(name) || name == 'flutter_test')) {
      fail('export', node, raw);
    }
    if (!library &&
        (_toolkits.contains(name) &&
                !{
                  'flutter/widgets.dart',
                  'flutter/foundation.dart',
                  'flutter/services.dart',
                  if (test) 'flutter/gestures.dart',
                }.contains(uri.path) ||
            name == 'flutter_test' && !test)) {
      fail('toolkit', node, raw);
    }
    if (visual &&
        !workspace.packages.containsKey(name) &&
        !_toolkits.contains(name) &&
        !{
          'bloc',
          'flutter_bloc',
          'meta',
          'collection',
          'intl',
          if (test) 'flutter_test',
          if (path == '$hostPath/integration_test/android_contracts_test.dart')
            'integration_test',
          if (test) 'test',
        }.contains(name)) {
      fail('dependency', node, 'Unapproved UI dependency $name');
    }
  }

  // A prefix or barrel changes the spelling but not the declaring library.
  void checkElement(AstNode node, Element? element) {
    if (element == null) return;
    if (!nativeAdapters.contains(package.path) && isFfi(element)) {
      fail(
        'vendor-symbol',
        node,
        'Native handles belong inside native adapters',
      );
    }
    if (package.path != playerAdapter && isPlayerVendor(element)) {
      fail('vendor-symbol', node, 'Player plugins belong to player_mpv');
    }
    if (package.path != databaseAdapter && isDatabaseVendor(element)) {
      fail('vendor-symbol', node, 'SQLite belongs to database_sqlite');
    }
    if (package.path != vaultAdapter && isVaultVendor(element)) {
      fail('vendor-symbol', node, 'Keychain belongs to vault_platform');
    }
    if (package.path != adapterPath && isDio(element)) {
      fail('vendor-symbol', node, 'Dio belongs to network_dio');
    }
    final uri = element.library?.uri;
    if (uri == null) return;
    final owner = uri.scheme == 'package'
        ? uri.pathSegments.first
        : uri.toString();
    if (!_toolkits.contains(owner) && owner != 'dart:ui') return;
    var root = element;
    while (root.enclosingElement != null &&
        root.enclosingElement is! LibraryElement) {
      root = root.enclosingElement!;
    }
    final name = root.name;
    if (name == null) return;
    // Tests may read and dispose captures, never construct images.
    if (test &&
        owner == 'dart:ui' &&
        name == 'Image' &&
        element is MethodElement &&
        {'toByteData', 'dispose'}.contains(element.name))
      return;
    if (const {
          'Color',
          'HSLColor',
          'HSVColor',
          'MaterialColor',
          'ColorSwatch',
          'ColorFilter',
        }.contains(name) &&
        (node.parent is ConstructorName ||
            node.parent is PrefixedIdentifier ||
            node.parent is MethodInvocation)) {
      fail('colour', node, 'Use scheme roles instead of $name');
    }
    // A restored TV session needs the current state before the first
    // observer callback. Flutter declares this WidgetsBinding getter on
    // SchedulerBinding. Keep the rest of the scheduler private to Flutter.
    if (path == '$hostPath/lib/android_playback.dart' &&
        uri.toString() == 'package:flutter/src/scheduler/binding.dart' &&
        name == 'SchedulerBinding' &&
        element is GetterElement &&
        element.name == 'lifecycleState') {
      return;
    }
    // Only the two Android bridges and their corresponding tests own
    // platform channels. Playback needs no access to vault exceptions.
    if (owner == 'flutter' &&
        (path == '$hostPath/lib/android_playback.dart' &&
                const {'MethodChannel', 'MethodCall'}.contains(name) ||
            path == '$hostPath/test/android_playback_test.dart' &&
                const {
                  'MethodChannel',
                  'MethodCall',
                  'MethodCodec',
                }.contains(name))) {
      return;
    }
    if (owner == 'flutter' &&
        (path == '$hostPath/lib/android_storage.dart' &&
                const {
                  'MethodChannel',
                  'PlatformException',
                  'WidgetsFlutterBinding',
                }.contains(name) ||
            path == '$hostPath/test/android_storage_test.dart' &&
                const {
                  'MethodChannel',
                  'MethodCall',
                  'PlatformException',
                }.contains(name))) {
      return;
    }
    if (library) {
      if (!foundation &&
          !test &&
          (element is ClassElement || element is ConstructorElement) &&
          {
            'Colors',
            'CupertinoColors',
            'ThemeData',
            'ColorScheme',
            'TextStyle',
            'ThemeExtension',
          }.contains(name)) {
        fail('style', node, 'Move $name into foundations');
      }
    } else if (!_plumbing.contains(name) &&
        !(test && _testSupport.contains(name))) {
      fail('symbol', node, '$name belongs to $uri');
    }
  }

  @override
  void visitNode(AstNode node) {
    if (node is UriBasedDirective) {
      checkUri(node, node.uri);
      if (node is NamespaceDirective) {
        for (final config in node.configurations) {
          checkUri(node, config.uri);
        }
      }
    }
    if (node is NamedType) {
      checkElement(node, node.element);
      // Resolve aliases before checking constructor calls and tear-offs.
      if (node.element is TypeAliasElement)
        checkElement(node, node.type?.element);
    }
    if (node is InstanceCreationExpression) {
      final target = node.staticType?.element;
      if (target != null &&
          {
            'Color',
            'HSLColor',
            'HSVColor',
            'ColorSwatch',
            'MaterialColor',
          }.contains(target.name)) {
        fail('colour', node, 'Construct colours through named scheme roles');
      }
    }
    if (node is SimpleIdentifier) checkElement(node, node.element);
    if (node is SimpleStringLiteral && _color.hasMatch(node.value))
      fail('colour', node, 'Hard-coded colour');
    if (node is IntegerLiteral || node is DoubleLiteral) {
      final variable = node.thisOrAncestorOfType<VariableDeclaration>();
      final primitive =
          foundation &&
          variable != null &&
          variable.isConst &&
          variable.parent?.parent is TopLevelVariableDeclaration;
      final style = variable != null && _style.hasMatch(variable.name.lexeme);
      if (!test && !primitive && (visual || style))
        fail('literal', node, 'Use a named foundation or domain data');
      if (node.toSource().toLowerCase().startsWith('0x'))
        fail('colour', node, 'Hex literal');
    }
    if (node is FormalParameter &&
        !test &&
        visual &&
        !foundation &&
        isPublicApi(node)) {
      final element = node.declaredFragment?.element;
      final name = node.name?.lexeme ?? '';
      if (_style.hasMatch(name) ||
          library && !semanticType(element?.type) && !_seekTime(element)) {
        fail('override', node, 'Arbitrary styling parameter $name');
      }
    }
    super.visitNode(node);
  }

  // Playback time is media data. Keep animation timing and other Duration
  // overrides out of the design library's public component APIs.
  bool _seekTime(FormalParameterElement? parameter) {
    final owner = parameter?.enclosingElement;
    if (path != '$design/lib/src/seek_bar.dart' ||
        owner?.enclosingElement?.name != 'GcSeekController') {
      return false;
    }
    bool mediaTime(DartType type) =>
        type is InterfaceType &&
        type.element.library.uri.toString() == 'dart:core' &&
        type.element.name == 'Duration';

    final type = parameter!.type;
    return switch (parameter.name) {
      'position' || 'total' =>
        owner is MethodElement && owner.name == 'report' && mediaTime(type),
      'step' => owner is ConstructorElement && mediaTime(type),
      'onSeek' =>
        owner is ConstructorElement &&
            type is FunctionType &&
            type.returnType is VoidType &&
            type.formalParameters.length == 1 &&
            type.formalParameters.single.isRequiredPositional &&
            mediaTime(type.formalParameters.single.type),
      _ => false,
    };
  }

  // Accept content, slots, semantic choices and callbacks. Inspect the actual
  // type so renaming a parameter or using a typedef cannot smuggle in a style.
  bool semanticType(DartType? type) {
    if (type is VoidType) return true;
    if (type is FunctionType) {
      return semanticType(type.returnType) &&
          type.formalParameters.every((p) => semanticType(p.type));
    }
    if (type is RecordType) {
      return type.namedFields.every((f) => semanticType(f.type)) &&
          type.positionalFields.every((f) => semanticType(f.type));
    }
    if (type is! InterfaceType) return false;
    final element = type.element;
    final uri = element.library.uri;
    if (uri.toString() == 'package:design_system/src/seek_bar.dart' &&
        element.name == 'GcSeekController')
      return true;
    if (path == '$design/lib/src/timeline.dart') {
      if (uri.toString() == 'dart:core' && element.name == 'DateTime')
        return true;
      if (uri.toString() == 'dart:typed_data' && element.name == 'Uint8List')
        return true;
      if (uri.toString() == 'package:design_system/src/timeline.dart' &&
          {'GcTimeCell', 'GcTimeRow'}.contains(element.name))
        return true;
    }
    if (uri.toString() == 'package:design_system/src/navigation.dart' &&
        {
          'GcGroupFeed',
          'GcListingFeed',
          'GcPosterLoader',
          'GcBrowseMemory',
          'GcResultFeed',
          'GcResultMemory',
        }.contains(element.name))
      return true;
    if (uri.toString() == 'dart:core') {
      return {'String', 'bool', 'List'}.contains(element.name) &&
          type.typeArguments.every(semanticType);
    }
    if (uri.scheme == 'package' && uri.pathSegments.first == 'flutter') {
      return {
        'Widget',
        'BuildContext',
        'Key',
        'FocusNode',
      }.contains(element.name);
    }
    if (uri.toString() == 'package:design_system/src/video.dart' &&
        element.name == 'GcVideoFeed')
      return true;
    return element is EnumElement &&
        element.isPublic &&
        uri.pathSegments.first == 'design_system';
  }

  bool isPublicApi(FormalParameter parameter) {
    final callable = parameter.declaredFragment?.element.enclosingElement;
    if (callable == null || callable.isPrivate) return false;
    final owner = callable.enclosingElement;
    return owner is LibraryElement ||
        owner is InterfaceElement && owner.isPublic;
  }

  void run() {
    if (RegExp(r'//[/\s]*ignore(?:_for_file)?\s*:|/\*\s*ignore|//\s*@dart\s*=')
        .hasMatch(result.content)) {
      fail('suppression', result.unit, 'Rule bypass');
    }
    if (path == '$design/lib/design_system.dart') {
      final exports = result.libraryElement.exportNamespace.definedNames2;
      for (final entry in exports.entries) {
        final origin = entry.value.library?.uri;
        if (origin == null ||
            origin.scheme != 'package' ||
            origin.pathSegments.first != 'design_system' ||
            origin.path.endsWith('/foundations.dart') ||
            !entry.key.startsWith('Gc')) {
          fail(
            'export',
            result.unit,
            'Internal or toolkit export: ${entry.key}',
          );
        }
      }
    }
    if (!test &&
        exposesVendor(
          result.libraryElement,
          adapter: {
            adapterPath,
            vaultAdapter,
            databaseAdapter,
            playerAdapter,
          }.contains(package.path),
        )) {
      fail(
        'vendor-api',
        result.unit,
        'Vendor or an untyped adapter handle leaked through a public declaration',
      );
    }
    result.unit.accept(this);
  }
}
