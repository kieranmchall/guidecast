import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:account_application/account_application.dart';
import 'package:account_data/account_data.dart';
import 'package:account_data/subtitles.dart';
import 'package:account_domain/subtitles.dart';
import 'package:account_presentation/account_presentation.dart';
import 'package:database_core/database_core.dart';
import 'package:database_testing/database_testing.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show FontLoader, LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:guidecast/guidecast.dart';
import 'package:guidecast/library.dart';
import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';
import 'package:playback_data/playback_data.dart';
import 'package:playback_domain/subtitle_matching.dart';
import 'package:player_testing/player_testing.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

final class _Service implements SubtitleAuthenticator {
  _Service(this.grant);
  final OpenSubtitlesSession grant;
  final queries = <SubtitleMetadata>[];
  Completer<List<SubtitleFile>>? pending;

  int cancellations = 0, aborted = 0;
  late SubtitleFile match;
  final chosen = <SubtitleFile>[];
  late StreamController<List<int>> chunks;

  Stream<List<int>> deliver(
    OpenSubtitlesSession session,
    SubtitleFile file, {
    required Future<void> cancelled,
  }) {
    if (session.token != grant.token || session.expiresAt != grant.expiresAt) {
      throw StateError('wrong grant');
    }
    chosen.add(file);
    cancelled.then((_) => aborted++);
    chunks = StreamController<List<int>>();
    return chunks.stream;
  }

  @override
  Future<OpenSubtitlesSession> authenticate(SubtitleLogin login) async {
    if (login.username != 'synthetic-viewer' ||
        login.password != 'synthetic-input') {
      throw SubtitleCause.rejected;
    }
    return grant;
  }

  @override
  void cancel() {}

  Future<List<SubtitleFile>> search(
    OpenSubtitlesSession session,
    SubtitleMetadata query, {
    required Future<void> cancelled,
  }) async {
    queries.add(query);
    if (session.token != grant.token) throw StateError('wrong grant');
    if (pending case final reply?) {
      cancelled.then((_) => cancellations++);
      return reply.future;
    }
    return [
      match = SubtitleFile(
        SubtitleMetadata(
          query.media,
          query.title,
          number: query.number,
          episodeTitle: query.episodeTitle,
          language: query.language,
          release: 'Festival cut',
          framesPerSecond: 24,
          hearingImpaired: true,
        ),
      ),
    ];
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    Future<ByteData> font(String name) => File(
      '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/$name',
    ).readAsBytes().then(ByteData.sublistView);
    await (FontLoader('Roboto')
          ..addFont(font('Roboto-Regular.ttf'))
          ..addFont(font('Roboto-Medium.ttf')))
        .load();
    await (FontLoader(
      'MaterialIcons',
    )..addFont(font('MaterialIcons-Regular.otf'))).load();
  });

  for (final tv in [false, true]) {
    final mode = tv ? 'tv' : 'desktop';
    testWidgets('$mode Settings grant authorizes the active subtitle search', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = tv
          ? const Size(1280, 720)
          : const Size(1024, 768);
      addTearDown(tester.view.reset);
      var now = DateTime.utc(2030);
      final service = _Service(
        OpenSubtitlesSession(
          'synthetic-grant',
          now.add(const Duration(hours: 1)),
        ),
      );
      final store = FakeVaultStore(), account = VaultAccount.generate();
      final handle = store.open(account);
      addTearDown(handle.close);
      final provider = ProviderCredentials(
        'https://fixture.invalid',
        'provider-name',
        'provider-input',
      );
      await handle.replace(provider);
      final db = MemoryDatabase();
      for (final kind in LibraryKind.values) {
        db.beginSection(kind)
          ..stage([
            GroupRow('g', 'Group'),
            ListingRow(
              '1',
              'Orbit',
              groups: ['g'],
              format: kind == LibraryKind.movies ? 'mp4' : null,
            ),
          ])
          ..commit(success: now);
      }
      db.cacheMovie('1', 'Orbit', TitleExtras(summary: 'Summary'));
      db.cacheEpisodes('1', 'Orbit', [
        EpisodeRow('2', 'Eclipse', season: 1, number: 2, format: 'mkv'),
      ]);
      db.beginGuide(GuideSource.provider)
        ..stage([
          GuideStation('a'),
          GuideInterval(
            'a',
            now,
            now.add(const Duration(hours: 1)),
            'Bulletin',
          ),
        ])
        ..commit(now);
      final network = FakeNetworkTransport(
        (_, _) => throw NetworkFailure.offline,
      );
      final player = ScriptedPlayer();
      await tester.pumpWidget(
        GcApp(
          tv: tv,
          home: SignedInLibrary(
            video: (_) => const GcStatus(message: 'Synthetic picture'),
            now: () => now,
            deviceLanguage: () => 'it',
            editor: EditAccount(
              XtreamAccounts(
                handle,
                (_) => throw NetworkFailure.offline,
                now: () => now,
              ),
            ),
            openSession: () => GuidecastSession(
              OriginPolicy(),
              account: account,
              databasePath: 'unused',
              openDatabase: (_) => db,
              openVault: store.open,
              subtitleAuthenticator: service,
              subtitleSearch: service.search,
              subtitleDelivery: service.deliver,
              createPlayer: (_) => player,
              connect: (policy) => ScopedNetworkClient(
                network,
                policy,
                NetworkLimits(maxRetries: 0),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> tap(String label) async {
        final target = find.byTooltip(label).evaluate().isNotEmpty
            ? find.byTooltip(label).first
            : find.text(label).last;
        await tester.ensureVisible(target);
        await tester.pumpAndSettle();
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      Future<void> activate() async {
        await tester.sendKeyEvent(
          tv ? LogicalKeyboardKey.select : LogicalKeyboardKey.enter,
        );
        await tester.pumpAndSettle();
      }

      Future<void> capture(String stage, String focused) async {
        final button = find.widgetWithText(GcButton, focused);
        expect(tester.widget<GcButton>(button).focusNode!.hasFocus, isTrue);
        for (final marker in [
          'provider-name',
          'provider-input',
          'fixture.invalid',
          'synthetic-input',
          'synthetic-viewer',
          'synthetic-grant',
        ]) {
          expect(find.textContaining(marker), findsNothing);
          expect(find.bySemanticsLabel(RegExp(marker)), findsNothing);
        }
        final folder = Platform.environment['GUIDECAST_EVIDENCE'];
        if (folder == null) return;
        final shot = captureImage(tester.element(find.byType(GcApp)));
        await tester.runAsync(() async {
          final image = await shot;
          final data = await image.toByteData();
          image.dispose();
          await File('$folder/$mode-binding-$stage.rgba.gz')
              .writeAsBytes(gzip.encode(data!.buffer.asUint8List()));
        });
      }

      await tap('Settings');
      final settings = tester.widget<SubtitleSettings>(
        find.byType(SubtitleSettings),
      );
      await tap('OpenSubtitles account');
      await tap('Connect OpenSubtitles');
      await tester.enterText(
        find
            .descendant(
              of: find.byType(GcPage).last,
              matching: find.byType(GcTextField),
            )
            .first,
        'synthetic-viewer',
      );
      await tester.enterText(
        find
            .descendant(
              of: find.byType(GcPage).last,
              matching: find.byType(GcPasswordField),
            )
            .first,
        'synthetic-input',
      );
      await tester.pump();
      await tap('Connect');
      expect(find.text('Session saved on this device.'), findsOneWidget);
      await tap('Close');
      await tap(tv ? 'Series' : 'Movies');
      await tap('Orbit');
      if (tv) {
        await tap('Season 1');
        await tap('Episode 2 · Eclipse');
      }
      await tap(tv ? 'Play episode' : 'Play');
      await activate();
      await tap('Audio and subtitles');
      await tap('Search OpenSubtitles');
      expect(service.queries, isEmpty);
      store.failure = VaultFailure.denied;
      await activate();
      expect(
        find
            .textContaining(
              'Allow secure storage access and search again. (OS622)',
            )
            .hitTestable(),
        findsOneWidget,
      );
      expect(service.queries, isEmpty);
      await capture('denied', 'Search');

      store.failure = VaultFailure.invalid;
      await activate();
      expect(
        find
            .textContaining(
              'Reconnect or disconnect OpenSubtitles in Settings. (OS624)',
            )
            .hitTestable(),
        findsOneWidget,
      );
      expect(service.queries, isEmpty);
      await capture('invalid', 'Search');

      store.failure = null;
      await activate();
      final query = service.queries.single;
      expect(query.title, 'Orbit');
      expect(query.language, 'it');
      expect(query.media, tv ? SubtitleMedia.episode : SubtitleMedia.movie);
      expect(query.number, tv ? (1, 2) : null);
      expect(query.episodeTitle, tv ? 'Eclipse' : null);
      expect(query.feedLabel, isNull);
      expect(query.movieId, isNull);
      expect(query.seriesId, isNull);
      expect(query.episodeId, isNull);
      expect(find.textContaining('Festival cut').hitTestable(), findsOneWidget);
      await capture('match', 'Choose file 1');

      expect(service.chosen, isEmpty);
      if (tv) {
        await activate();
      } else {
        await tap('Choose file 1');
      }
      expect(service.chosen.single, same(service.match));
      expect(find.text('Downloading subtitles…').hitTestable(), findsOneWidget);
      await capture('download', 'Cancel download');
      final first = service.chunks;
      await activate();
      expect(service.aborted, 1);
      first.addError(StateError('synthetic-grant'));
      unawaited(first.close());

      await activate();
      await activate();
      service.chunks.addError(SubtitleFetchFailure.quota);
      unawaited(service.chunks.close());
      await tester.pumpAndSettle();
      expect(
        find
            .textContaining('Download limit reached. Try again later. (OS711)')
            .hitTestable(),
        findsOneWidget,
      );
      await capture('quota', 'Search');
      await activate();
      await activate();
      expect(service.chosen, hasLength(3));
      expect(service.chosen.last, same(service.match));
      player.advance(const Duration(seconds: 4));
      service.chunks.add(
        '1\n00:00:01,000 --> 00:00:09,000\nFestival\n'.codeUnits,
      );
      unawaited(service.chunks.close());
      await tester.pumpAndSettle();
      expect(find.text('Cancel download'), findsNothing);
      expect(player.commands, ['open']);
      expect(player.seeks, isEmpty);
      await activate();
      await tap('Audio and subtitles');
      final selection = find.widgetWithText(GcButton, 'Subtitle 2');
      expect(tester.widget<GcButton>(selection).selected, isTrue);
      await capture('attached', 'Audio 1');
      await tap('Search OpenSubtitles');
      expect(service.queries, hasLength(3));

      Future<Completer<List<SubtitleFile>>> begin() async {
        final reply = service.pending = Completer<List<SubtitleFile>>();
        await tester.tap(find.widgetWithText(GcButton, 'Search'));
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.text('Cancel search'), findsOneWidget);
        return reply;
      }

      // The search deadline is longer than the remaining grant lifetime.
      // Expiry must release the view even if the adapter never replies.
      now = service.grant.expiresAt.subtract(const Duration(seconds: 2));
      final expired = await begin();
      now = service.grant.expiresAt;
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(service.cancellations, 1);
      expired.complete([SubtitleFile(query)]);
      await tester.pumpAndSettle();
      expect(
        find
            .textContaining('Reconnect OpenSubtitles in Settings. (OS608)')
            .hitTestable(),
        findsOneWidget,
      );
      expect(find.text('Choose file 1'), findsNothing);
      await capture('expired', 'Search');
      await activate();
      expect(service.queries, hasLength(4));

      Future<void> renew() => handle.replace(
        OpenSubtitlesSession(
          service.grant.token,
          now.add(const Duration(hours: 1)),
        ),
      );
      // An offer can outlive sign-in without ever starting a download.
      await renew();
      service.pending = null;
      await activate();
      expect(find.text('Choose file 1').hitTestable(), findsOneWidget);
      now = now.add(const Duration(hours: 1));
      await activate();
      expect(service.chosen, hasLength(3));
      expect(
        find
            .text(
              'Sign-in expired. Reconnect OpenSubtitles in Settings, then search again and choose a file. (OS710)',
            )
            .hitTestable(),
        findsOneWidget,
      );
      await capture('choice-expired', 'Search');

      await renew();
      final removed = await begin();
      // Simulate a concurrent Settings change through the host's own account
      // and PIN guard while a request is waiting for a service response.
      await settings.account.change(
        login: null,
        authorize: () => settings.authorize(''),
        current: settings.guard(),
        committing: () {},
      );
      await tester.pumpAndSettle();
      expect(service.cancellations, 2);
      removed.completeError(StateError('synthetic-grant'));
      await tester.pumpAndSettle();
      expect(
        find
            .textContaining('Check Settings and search again. (OS614)')
            .hitTestable(),
        findsOneWidget,
      );
      await capture('changed', 'Search');
      await activate();
      expect(
        find
            .textContaining(
              'Connect OpenSubtitles in Settings, then search again. (OS613)',
            )
            .hitTestable(),
        findsOneWidget,
      );
      expect(service.queries, hasLength(6));
      await capture('missing', 'Search');

      await renew();
      final late = await begin();
      expect(service.queries, hasLength(7));
      expect(player.commands, ['open']);
      expect(await handle.read(VaultKey.login), same(provider));
      expect(network.requests, 0);
      await tester.pumpWidget(const GcApp(home: GcStatus(message: 'Closed')));
      await tester.pumpAndSettle();
      expect(service.cancellations, 3);
      late.completeError(StateError('synthetic-grant'));
      await tester.pumpAndSettle();
      expect(player.commands, ['open', 'stop']);
      expect(tester.takeException(), isNull);
    });
  }
}
