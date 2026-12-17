import 'dart:async';

import 'package:catalogue_application/catalogue_application.dart';
import 'package:catalogue_domain/catalogue_domain.dart';
import 'package:catalogue_presentation/catalogue_presentation.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show FocusNode;
import 'package:flutter_test/flutter_test.dart';

class _Repository implements CatalogueRepository {
  final created = DateTime.now().toUtc();
  final events = StreamController<void>.broadcast();
  final gate = Completer<void>();
  final totals = <Shelf, int>{Shelf.live: 13};
  final runs = <Shelf>[];
  bool closed = false;
  @override
  void cancel() {
    closed = true;
    events.close();
    if (!gate.isCompleted) gate.complete();
  }

  @override
  Stream<void> get changes => events.stream;
  @override
  ListingPage read(Shelf shelf, int offset, int limit, {String? group}) {
    final total = totals[shelf];
    return ListingPage(
      shelf,
      offset,
      total,
      Iterable.generate(
        total ?? 0,
        (i) => Listing((
          shelf: shelf,
          providerId: (i + 1).toString(),
        ), 'Listing ${i + 1}'),
      ).skip(offset).take(limit),
      lastSuccess: total == null ? null : created,
    );
  }

  @override
  Stream<int> importSection(Shelf shelf) async* {
    runs.add(shelf);
    if (runs.length == 1) throw ImportFailure.unreachable;
    yield 4;
    await gate.future;
    if (closed) throw ImportFailure.cancelled;
    totals[shelf] = shelf == Shelf.movies ? 0 : 4;
    events.add(null);
  }
}

void main() {
  late _Repository repo;
  late CatalogueBloc bloc;
  late FocusNode back;
  Future<void> show(WidgetTester tester, Shelf shelf) async {
    repo = _Repository();
    bloc = CatalogueBloc(RefreshCatalogue(ImportCatalogue(repo)))
      ..add(OpenLibrary());
    back = FocusNode();

    await tester.pumpWidget(
      GcApp(
        home: GcPage(
          title: 'Library',
          body: GcSectionsList(
            children: [
              GcButton(
                label: 'Return',
                focusNode: back,
                autofocus: true,
                onPressed: () {},
              ),
              CatalogueList(bloc: bloc, shelf: shelf, back: back),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  test(
    'session disposal terminates an active import and its observation',
    () async {
      final source = _Repository();
      final observer = CatalogueBloc(RefreshCatalogue(ImportCatalogue(source)))
        ..add(OpenLibrary());
      await observer.stream.firstWhere((s) => s[Shelf.series]?.staged == 4);
      await observer.close().timeout(const Duration(seconds: 2));
      expect(source.closed, isTrue);
      expect(source.events.hasListener, isFalse);
      expect(observer.isClosed, isTrue);
    },
  );

  testWidgets(
    'queue retry once during another import and return focus for empty result',
    (tester) async {
      await show(tester, Shelf.movies);
      expect(find.textContaining('Provider unreachable'), findsOneWidget);
      expect(bloc.state[Shelf.series]!.staged, 4);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      bloc.add(RetrySection(Shelf.movies));
      await tester.pump();
      await tester.pump();
      expect(find.textContaining('Waiting'), findsOneWidget);
      repo.gate.complete();
      await tester.pumpAndSettle();
      expect(repo.runs, [Shelf.movies, Shelf.series, Shelf.movies]);
      expect(find.textContaining('No visible Movies listings'), findsOneWidget);
      expect(back.hasFocus, isTrue);
      expect(bloc.state[Shelf.series]!.page!.total, 4);
      await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
      unawaited(bloc.close());
      await tester.pumpAndSettle();
      expect(repo.closed, isTrue);
      back.dispose();
    },
  );
  testWidgets(
    'local paging and database observations remain usable while importing',
    (tester) async {
      await show(tester, Shelf.live);
      expect(find.text('1–12 of 13'), findsOneWidget);
      await tester.ensureVisible(find.text('Next page'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Next page'));
      await tester.pumpAndSettle();
      expect(find.text('Listing 13'), findsOneWidget);
      expect(back.hasFocus, isTrue);
      await tester.tap(find.text('Previous page'));
      await tester.pumpAndSettle();
      expect(find.text('Listing 1'), findsOneWidget);
      repo.totals[Shelf.live] = 2;
      repo.events.add(null);
      await tester.pumpAndSettle();
      expect(find.text('1–2 of 2'), findsOneWidget);
      await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
      unawaited(bloc.close());
      await tester.pumpAndSettle();
      expect(repo.closed, isTrue);
      back.dispose();
    },
  );
}
