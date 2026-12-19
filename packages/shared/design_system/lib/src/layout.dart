import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'focus.dart';
import 'foundations.dart';

class GcApp extends StatelessWidget {
  const GcApp({super.key, required this.home, this.tv});

  final Widget home;

  /// Use the viewer's first system language even when the app's own UI
  /// falls back to English. Keep script, territory and other locales private.
  static String? deviceLanguage() => WidgetsBinding
      .instance
      .platformDispatcher
      .locales
      .firstOrNull
      ?.languageCode;

  /// Android TV is the only Android target. Previews can choose either layout.
  final bool? tv;

  @override
  Widget build(BuildContext context) {
    final roles = Roles.forViewport(
      context,
      tv: tv ?? defaultTargetPlatform == TargetPlatform.android,
    );
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: roles.theme(),
      shortcuts: {
        ...WidgetsApp.defaultShortcuts,
        const SingleActivator(LogicalKeyboardKey.goBack, includeRepeats: false):
            const DismissIntent(),
        const SingleActivator(
          LogicalKeyboardKey.browserBack,
          includeRepeats: false,
        ): const DismissIntent(),
        const SingleActivator(LogicalKeyboardKey.select):
            const ActivateIntent(),
      },
      home: home,
    );
  }
}

/// The scroll view gives its children unbounded height. Preserve its actual
/// visible extent so a focused preview can always fit inside the safe area.
class _PageViewport extends InheritedWidget {
  const _PageViewport({required this.extent, required super.child});
  final double extent;

  @override
  bool updateShouldNotify(_PageViewport oldWidget) =>
      extent != oldWidget.extent;
}

double? pageViewportExtent(BuildContext context) =>
    context.dependOnInheritedWidgetOfExactType<_PageViewport>()?.extent;

class GcPage extends StatelessWidget {
  const GcPage({
    super.key,
    required this.title,
    required this.body,
    this.description,
    this.navigation,
  });
  final String title;
  final String? description;
  final Widget? navigation;
  final Widget body;

  @override
  Widget build(BuildContext context) {
    final roles = Roles.of(context);
    final text = Theme.of(context).textTheme;
    return Scaffold(
      body: SafeArea(
        minimum: roles.contentInsets,
        child: SizedBox.expand(
          child: LayoutBuilder(
            builder: (context, constraints) => _PageViewport(
              extent: constraints.maxHeight,
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (navigation case final bar?) ...[
                      bar,
                      SizedBox(height: roles.sectionGap),
                    ],
                    Semantics(
                      header: true,
                      child: Text(title, style: roles.pageTitle(text)),
                    ),
                    if (description case final description?) ...[
                      SizedBox(height: roles.metadataGap),
                      Text(
                        description,
                        style: text.bodyLarge?.copyWith(color: roles.muted),
                      ),
                    ],
                    SizedBox(height: roles.sectionGap),
                    body,
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Two related sections share a row when both have room for scaled text.
class GcSections extends StatelessWidget {
  const GcSections({super.key, required this.primary, required this.secondary});
  final Widget primary;
  final Widget secondary;

  @override
  Widget build(BuildContext context) {
    final roles = Roles.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        // Retain the same element tree across a resize, including field state.
        final sections = [primary, secondary];
        final available = constraints.maxWidth;
        final width = roles.stackSections(context, available)
            ? available
            : (available - roles.sectionGap) / sections.length;
        return Wrap(
          spacing: roles.sectionGap,
          runSpacing: roles.sectionGap,
          children: [
            for (final section in sections)
              SizedBox(width: width, child: section),
          ],
        );
      },
    );
  }
}

class GcPanel extends StatelessWidget {
  const GcPanel({super.key, required this.title, required this.child});
  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final roles = Roles.of(context);
    return Material(
      color: scheme.surfaceContainer,
      borderRadius: BorderRadius.all(roles.corner),
      child: Padding(
        padding: EdgeInsets.all(roles.panelInset),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: roles.panelInset,
          children: [
            Semantics(
              header: true,
              child: Text(title, style: Theme.of(context).textTheme.titleLarge),
            ),
            child,
          ],
        ),
      ),
    );
  }
}

class GcForm extends StatelessWidget {
  const GcForm({super.key, required this.children, this.menu = false});
  final List<Widget> children;
  final bool menu;

  @override
  Widget build(BuildContext context) {
    final form = FocusTraversalGroup(
      policy: WidgetOrderTraversalPolicy(),
      child: Form(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: Roles.of(context).controlGap,
          children: children,
        ),
      ),
    );
    if (!menu) return form;
    return ListFocus.column(
      formActions: context.findAncestorWidgetOfExactType<GcForm>() != null,
      child: form,
    );
  }
}

/// The installation has a single library. Flutter's shared cache holds
/// MemoryImage keys (encoded bytes) and decoded poster and logo frames even
/// after their views go away. Drop pending listeners and live entries too.
abstract final class GcArtwork {
  /// Observe cache lifetime without exposing artwork keys or image data.
  static ({int entries, int bytes, int live, int pending}) get retained {
    final cache = PaintingBinding.instance.imageCache;
    return (
      entries: cache.currentSize,
      bytes: cache.currentSizeBytes,
      live: cache.liveImageCount,
      pending: cache.pendingImageCount,
    );
  }

  static void evictAll() {
    PaintingBinding.instance.imageCache
      ..clear()
      ..clearLiveImages();
  }
}
