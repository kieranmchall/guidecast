import 'dart:async';

import 'package:catalogue_application/catalogue_application.dart';
import 'package:catalogue_domain/catalogue_domain.dart';
import 'package:catalogue_presentation/catalogue_presentation.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/widgets.dart' show FocusNode, Offset;
import 'package:flutter_test/flutter_test.dart';

class _Repository implements CatalogueRepository {
  final created = DateTime.now().toUtc();
  final events = StreamController<void>.broadcast();
  final gate = Completer<void>();
  final totals = <Shelf, int>{Shelf.live: 13};
  final runs = <Shelf>[];
  bool closed = false;
  bool fault = false;
  int failures = 0;
  ImportFailure? readError;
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
    if (shelf == Shelf.movies && readError != null) throw readError!;
    if (fault && offset > 0) {
      failures++;
      throw ImportFailure.storage;
    }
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
        ), readError == null ? 'Listing ${i + 1}' : 'private-marker'),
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
        home: GcBrowseShell(
          memory: GcBrowseMemory(),
          section: GcSymbol.live,
          items: [
            (label: 'Return', icon: GcSymbol.home, focus: back, open: () {}),
          ],
          child: CatalogueList(bloc: bloc, shelf: shelf, back: back),
        ),
      ),
    );
    await tester.pumpAndSettle();
    back.requestFocus();
    await tester.pumpAndSettle();
  }

  for (final tv in [false, true]) {
    testWidgets('safe refresh guidance and stable codes on tv=$tv', (
      tester,
    ) async {
      const cases = <ImportFailure, (String, bool)>{
        ImportFailure.denied: (
          'Can’t use login. Check account access in Settings. (LI101)',
          false,
        ),
        ImportFailure.unreachable: (
          'Provider unreachable. Check your connection. (LI102)',
          true,
        ),
        ImportFailure.blocked: (
          'Connection blocked. Check the server in Edit login. (LI103)',
          false,
        ),
        ImportFailure.storage: (
          'Library unavailable. Check device storage. (LI104)',
          true,
        ),
        ImportFailure.unexpectedEmpty: (
          'Empty update. Check with your provider. (LI105)',
          true,
        ),
        ImportFailure.malformed: (
          'Couldn’t read update. Try again later. (LI106)',
          true,
        ),
        ImportFailure.cancelled: (
          'Update interrupted. Check the library later. (LI107)',
          false,
        ),
      };
      expect(cases.keys, unorderedEquals(ImportFailure.values));
      repo = _Repository();
      repo.totals.addAll({Shelf.movies: 1, Shelf.series: 1});
      bloc = CatalogueBloc(RefreshCatalogue(ImportCatalogue(repo)))
        ..add(OpenLibrary());
      await tester.pumpWidget(
        GcApp(
          tv: tv,
          home: GcPage(
            title: 'Settings',
            body: LibraryProgress(bloc: bloc),
          ),
        ),
      );
      await tester.pumpAndSettle();
      for (final entry in cases.entries) {
        repo.readError = entry.key;
        repo.events.add(null);
        await tester.pumpAndSettle();
        final (guidance, retry) = entry.value;
        expect(find.textContaining('Movies · $guidance'), findsOneWidget);
        expect(find.textContaining('private-marker'), findsNothing);
        expect(
          find.text('Retry Movies'),
          retry ? findsOneWidget : findsNothing,
        );
      }
      expect(repo.runs, isEmpty);
      await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
      unawaited(bloc.close());
      await tester.pumpAndSettle();
      expect(repo.closed, isTrue);
    });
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
      await tester.tap(find.text('Retry Movies'));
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
      expect(find.text('Next page'), findsNothing);
      await tester.drag(find.byType(GcCollection), const Offset(0, -600));
      await tester.pumpAndSettle();
      expect(find.text('Listing 13'), findsOneWidget);
      expect(back.hasFocus, isTrue);
      await tester.drag(find.byType(GcCollection), const Offset(0, 600));
      await tester.pumpAndSettle();
      expect(find.text('Listing 1'), findsOneWidget);
      repo.fault = true;
      repo.totals[Shelf.live] = 64;
      repo.events.add(null);
      await tester.pumpAndSettle();
      if (repo.failures == 0) {
        await tester.drag(find.byType(GcCollection), const Offset(0, -650));
        await tester.pumpAndSettle();
      }
      expect(repo.failures, 1);
      expect(find.text('Retry Live TV'), findsOneWidget);
      final imports = repo.runs.length;
      repo.fault = false;
      await tester.tap(find.text('Retry Live TV'));
      await tester.pumpAndSettle();
      expect(repo.runs, hasLength(imports));
      expect(find.text('Listing 1'), findsOneWidget);
      repo.totals[Shelf.live] = 2;
      repo.events.add(null);
      await tester.pumpAndSettle();
      expect(find.text('Listing 2'), findsOneWidget);
      expect(find.text('Listing 3'), findsNothing);
      await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
      unawaited(bloc.close());
      await tester.pumpAndSettle();
      expect(repo.closed, isTrue);
      back.dispose();
    },
  );
}
