import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show FontLoader, LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:guide_application/guide_application.dart';
import 'package:guide_domain/guide_domain.dart';
import 'package:guide_presentation/guide_presentation.dart';

class _Store implements ExtraGuideRepository {
  @override
  DateTime? saved;
  bool failed = false, disposed = false;
  int writes = 0;
  final gate = Completer<void>();
  @override
  Future<void> replace(String address) async {
    writes++;
    if (address != 'https://guide.invalid/test-key') throw GuideFailure.invalid;
    await gate.future;
    saved = DateTime(2026, 12, 17, 9, 30).toUtc();
  }

  @override
  Future<void> refresh() async {
    if (failed) throw GuideFailure.denied;
  }

  @override
  Future<void> remove() async {
    saved = null;
  }

  @override
  void cancel() {
    disposed = true;
  }
}

Future<ByteData> font(String name) async {
  final file = File(
    '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/$name',
  );
  return ByteData.sublistView(await file.readAsBytes());
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await (FontLoader('Roboto')
          ..addFont(font('Roboto-Regular.ttf'))
          ..addFont(font('Roboto-Medium.ttf')))
        .load();
    await (FontLoader(
      'MaterialIcons',
    )..addFont(font('MaterialIcons-Regular.otf'))).load();
  });

  for (final tv in [false, true]) {
    final platform = tv ? 'tv' : 'desktop';

    testWidgets(
      '$platform protected settings, refresh failure, confirmation and removal',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = tv
            ? const Size(1280, 720)
            : const Size(1024, 768);
        addTearDown(tester.view.reset);
        final store = _Store();
        var changes = 0;
        final bloc = ExtraGuideBloc(ManageExtraGuide(store), () => changes++);
        final states = <ExtraState>[];
        final subscription = bloc.stream.listen(states.add);
        await tester.pumpWidget(
          GcApp(
            tv: tv,
            home: GcPage(
              title: 'Settings',
              body: ExtraGuideSettings(bloc: bloc),
            ),
          ),
        );
        await tester.pumpAndSettle();
        Future<void> tap(String label) async {
          final item = find.text(label);
          await tester.ensureVisible(item);
          await tester.pumpAndSettle();
          await tester.tap(item);
          await tester.pumpAndSettle();
        }

        Future<void> capture(String name) async {
          if (Platform.isLinux)
            await expectLater(
              find.byType(GcApp),
              matchesGoldenFile('goldens/${platform}_extra_$name.png'),
            );
        }

        await tester.enterText(
          find.byType(GcPasswordField),
          'https://guide.invalid/test-key',
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(
          tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter,
        );
        await tester.pump();
        await tester.pump();
        expect(bloc.state.busy, isTrue);
        expect(find.byType(GcPasswordField), findsNothing);
        bloc.add(ChangeExtra(ExtraAction.refresh));
        await tester.pump();
        store.gate.complete();
        await tester.pumpAndSettle();
        expect(store.writes, 1);
        expect(changes, 1);
        expect(states.map((s) => s.busy), [true, false]);
        expect(states.toString(), isNot(contains('test-key')));
        expect(find.textContaining('test-key'), findsNothing);
        expect(
          tester
              .widget<GcPasswordField>(find.byType(GcPasswordField))
              .focusNode!
              .hasFocus,
          isTrue,
        );
        await capture('saved');
        store.failed = true;
        await tap('Refresh extra guide');
        expect(find.textContaining('refused access'), findsOneWidget);
        expect(changes, 1);
        await capture('error');
        final before = tester
            .widget<GcPasswordField>(find.byType(GcPasswordField))
            .key;
        await tester.enterText(
          find.byType(GcPasswordField),
          'invalid-candidate',
        );
        await tap('Replace guide');
        expect(find.textContaining('Check the HTTPS'), findsOneWidget);
        expect(
          tester.widget<GcPasswordField>(find.byType(GcPasswordField)).key,
          isNot(before),
        );
        expect(find.textContaining('invalid-candidate'), findsNothing);
        expect(
          tester
              .widget<GcPasswordField>(find.byType(GcPasswordField))
              .focusNode!
              .hasFocus,
          isTrue,
        );
        expect(changes, 1);
        await tap('Remove extra guide');
        await tap('Cancel');
        expect(store.saved, isNotNull);
        await tap('Remove extra guide');
        await tap('Remove guide');
        expect(find.textContaining('provider matches only'), findsOneWidget);
        expect(store.saved, isNull);
        expect(changes, 2);
        await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
        unawaited(subscription.cancel());
        unawaited(bloc.close());
        expect(store.disposed, isTrue);
      },
    );
  }
}
