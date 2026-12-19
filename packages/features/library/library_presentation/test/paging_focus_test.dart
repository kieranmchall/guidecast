import 'package:design_system/design_system.dart';
import 'package:flutter/gestures.dart' show PointerScrollEvent, Offset;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show FocusNode, FocusManager, Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:library_domain/search.dart';
import 'package:library_presentation/search.dart';

class _Channels implements SearchSource {
  @override
  Stream<void> get changes => const Stream.empty();

  @override
  bool allows(SearchHit hit) => true;

  @override
  Stream<SearchPage> read(SearchQuery query) {
    const kind = SearchKind.channel;
    final first = query.offsets?[kind] ?? 0;
    final limit = first + query.size;
    return Stream.value(
      SearchPage(
        true,
        hits: [
          for (var i = first; i < limit && i < 100; i++)
            (
              kind: kind,
              id: '$i',
              title: 'Station $i',
              channel: null,
              start: null,
              slot: null,
            ),
        ],
        continued: [if (limit < 100) kind],
      ),
    );
  }
}

void main() {
  for (final tv in [false, true]) {
    testWidgets(
      'Wheel beyond a full search window keeps the original action TV=$tv',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = tv
            ? const Size(1280, 720)
            : const Size(1024, 768);
        addTearDown(tester.view.reset);
        final field = FocusNode();
        addTearDown(field.dispose);
        String? opened;
        await tester.pumpWidget(
          GcApp(
            tv: tv,
            home: GcPage(
              title: 'Search',
              body: LibrarySearch(
                source: _Channels(),
                field: field,
                back: () {},
                loadPoster: (_) => throw StateError('Unexpected poster'),
                open: (_, hit) async {
                  opened = hit.title;
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(GcTextField), 'Station');
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        final focus = FocusManager.instance.primaryFocus!;
        final title = tester
            .widget<GcChannelCard>(
              find.ancestor(
                of: find.byWidget(focus.context!.widget),
                matching: find.byType(GcChannelCard),
              ),
            )
            .label;
        final point = tester.getCenter(find.text(title));
        for (var i = 0; i < 8; i++) {
          await tester.sendEventToBinding(
            PointerScrollEvent(
              position: point,
              scrollDelta: const Offset(100000, 0),
            ),
          );
          await tester.pumpAndSettle();
          expect(FocusManager.instance.primaryFocus, same(focus));
        }
        expect(find.text('Station 99').hitTestable(), findsOneWidget);
        await tester.sendKeyEvent(
          tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter,
        );
        await tester.pumpAndSettle();
        expect(opened, title);
      },
    );
  }
}
