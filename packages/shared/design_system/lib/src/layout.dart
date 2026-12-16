import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'foundations.dart';

class GcApp extends StatelessWidget {
  const GcApp({super.key, required this.home, this.tv});

  final Widget home;

  /// Android TV is the only Android target. Previews can choose either layout.
  final bool? tv;

  @override
  Widget build(BuildContext context) {
    final roles = Roles(
      tv: tv ?? defaultTargetPlatform == TargetPlatform.android,
    );
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: roles.theme(),
      shortcuts: {
        ...WidgetsApp.defaultShortcuts,
        const SingleActivator(LogicalKeyboardKey.select):
            const ActivateIntent(),
      },
      home: home,
    );
  }
}

class GcPage extends StatelessWidget {
  const GcPage({
    super.key,
    required this.title,
    required this.body,
    this.description,
  });
  final String title;
  final String? description;
  final Widget body;

  @override
  Widget build(BuildContext context) {
    final roles = Roles.of(context);
    final text = Theme.of(context).textTheme;
    return Scaffold(
      body: SafeArea(
        minimum: roles.pageInsets,
        child: SizedBox.expand(
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Semantics(
                  header: true,
                  child: Text(title, style: text.headlineLarge),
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
        if (roles.stackSections(context, constraints.maxWidth)) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: roles.sectionGap,
            children: [primary, secondary],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: roles.sectionGap,
          children: [
            Expanded(child: primary),
            Expanded(child: secondary),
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
  const GcForm({super.key, required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => FocusTraversalGroup(
    policy: WidgetOrderTraversalPolicy(),
    child: Form(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: Roles.of(context).controlGap,
        children: children,
      ),
    ),
  );
}
