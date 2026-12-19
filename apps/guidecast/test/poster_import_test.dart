import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:catalogue_data/catalogue_data.dart';
import 'package:catalogue_domain/catalogue_domain.dart';
import 'package:catalogue_presentation/catalogue_presentation.dart';
import 'package:database_core/database_core.dart';
import 'package:database_sqlite/database_sqlite.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/widgets.dart' show FocusNode, Size, ValueKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:guidecast/local_poster.dart';
import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

import 'home_fixture.dart';

// Synthetic solid red JPEG and 24-bit BMP, a 4097x1 PNG, a two-frame
// GIF and a two-frame 16x16 MPEG-4 colour clip. No external assets.
final _jpeg = base64Decode(
  '/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAMCAgICAgMCAgIDAwMDBAYEBAQEBAgGBgUGCQgKCgkICQkKDA8MCgsOCwkJDRENDg8QEBEQCgwSExIQEw8QEBD/2wBDAQMDAwQDBAgEBAgQCwkLEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBD/wAARCAAMAAgDASIAAhEBAxEB/8QAFQABAQAAAAAAAAAAAAAAAAAAAAf/xAAUEAEAAAAAAAAAAAAAAAAAAAAA/8QAFQEBAQAAAAAAAAAAAAAAAAAABwj/xAAUEQEAAAAAAAAAAAAAAAAAAAAA/9oADAMBAAIRAxEAPwCVABxdr//Z',
);
final _bmp = base64Decode(
  'Qk1+AAAAAAAAADYAAAAoAAAABAAAAAYAAAABABgAAAAAAEgAAADEDgAAxA4AAAAAAAAAAAAAHy3cHy3cHy3cHy3cHy3cHy3cHy3cHy3cHy3cHy3cHy3cHy3cHy3cHy3cHy3cHy3cHy3cHy3cHy3cHy3cHy3cHy3cHy3cHy3c',
);
final _large = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAEAEAAAABCAIAAAA+gZcVAAAAKUlEQVR4nO3BwQAAAAgEsCKJ4Pxlgkmjx7beTAEAAAAAAAAAAAAAAO8d5k4BKu9iffEAAAAASUVORK5CYII=',
);
final _animated = base64Decode(
  'R0lGODlhCAAMAIEAANwtHwAAAAAAAAAAACH/C05FVFNDQVBFMi4wAwEAAAAh+QQACgAAACwAAAAACAAMAAAIEgABCBxIsKDBgwgTKlzIsGHBgAAh+QQBCgABACwAAAAACAAMAIEUHv8AAAAAAAAAAAAIEgABCBxIsKDBgwgTKlzIsGHBgAA7',
);
final _video = base64Decode(
  'AAAAIGZ0eXBpc29tAAACAGlzb21pc282aXNvMm1wNDEAAAL3bW9vdgAAAGxtdmhkAAAAAAAAAAAAAAAAAAAD6AAAAAAAAQAAAQAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAgAAAh50cmFrAAAAXHRraGQAAAADAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAABAAAAAABAAAAAQAAAAAAG6bWRpYQAAACBtZGhkAAAAAAAAAAAAAAAAAABAAAAAAABVxAAAAAAALWhkbHIAAAAAAAAAAHZpZGUAAAAAAAAAAAAAAABWaWRlb0hhbmRsZXIAAAABZW1pbmYAAAAUdm1oZAAAAAEAAAAAAAAAAAAAACRkaW5mAAAAHGRyZWYAAAAAAAAAAQAAAAx1cmwgAAAAAQAAASVzdGJsAAAA2XN0c2QAAAAAAAAAAQAAAMltcDR2AAAAAAAAAAEAAAAAAAAAAAAAAAAAAAAAABAAEABIAAAASAAAAAAAAAABCkxhdmMgbXBlZzQAAAAAAAAAAAAAAAAAAAAAAAAAAAAAGP//AAAAT2VzZHMAAAAAA4CAgD4AAQAEgICAMCARAAAAAAMNQAADDUAFgICAHgAAAbABAAABtYkTAAABAAAAASAAxI2IAA0AhAIUYwaAgIABAgAAABBwYXNwAAAAAQAAAAEAAAAUYnRydAAAAAAAAw1AAAMNQAAAABBzdHRzAAAAAAAAAAAAAAAQc3RzYwAAAAAAAAAAAAAAFHN0c3oAAAAAAAAAAAAAAAAAAAAQc3RjbwAAAAAAAAAAAAAAKG12ZXgAAAAgdHJleAAAAAAAAAABAAAAAQAAAAAAAAAAAAAAAAAAAD11ZHRhAAAANW1ldGEAAAAAAAAAIWhkbHIAAAAAAAAAAG1kaXJhcHBsAAAAAAAAAAAAAAAACGlsc3QAAAB4bW9vZgAAABBtZmhkAAAAAAAAAAEAAABgdHJhZgAAACR0ZmhkAAAAOQAAAAEAAAAAAAADFwAAQAAAAAAUAQEAAAAAABR0ZmR0AQAAAAAAAAAAAAAAAAAAIHRydW4AAAIFAAAAAgAAAIACAAAAAAAAFAAAAAcAAAAjbWRhdAAAAbMAEAcAAAG2FgUYUG2CyB4PAAABtmuBGwAAAENtZnJhAAAAK3RmcmEBAAAAAAAAAQAAAAAAAAABAAAAAAAAAAAAAAAAAAADFwEBAQAAABBtZnJvAAAAAAAAAEM=',
);

// A progressive JPEG with multiple scans and a nested JFXX thumbnail.
final _progressive = base64Decode(
  '/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAgGBgcGBQgHBwcJCQgKDBQNDAsLDBkSEw8UHRofHh0aHBwgJC4nICIsIxwcKDcpLDAxNDQ0Hyc5PTgyPC4zNDL/2wBDAQkJCQwLDBgNDRgyIRwhMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjL/wgARCAAMAAgDASIAAhEBAxEB/8QAFQABAQAAAAAAAAAAAAAAAAAAAAX/xAAVAQEBAAAAAAAAAAAAAAAAAAAFBv/aAAwDAQACEAMQAAABng6n/8QAFBABAAAAAAAAAAAAAAAAAAAAEP/aAAgBAQABBQI//8QAFBEBAAAAAAAAAAAAAAAAAAAAAP/aAAgBAwEBPwF//8QAFBEBAAAAAAAAAAAAAAAAAAAAAP/aAAgBAgEBPwF//8QAFBABAAAAAAAAAAAAAAAAAAAAEP/aAAgBAQAGPwI//8QAFBABAAAAAAAAAAAAAAAAAAAAEP/aAAgBAQABPyE//9oADAMBAAIAAwAAABAP/8QAFBEBAAAAAAAAAAAAAAAAAAAAAP/aAAgBAwEBPxB//8QAFBEBAAAAAAAAAAAAAAAAAAAAAP/aAAgBAgEBPxB//8QAFBABAAAAAAAAAAAAAAAAAAAAEP/aAAgBAQABPxA//9k=',
);
final _thumbnail = [
  ..._progressive.take(20), // SOI and JFIF APP0
  255, 224, (_jpeg.length + 8) >> 8, (_jpeg.length + 8) & 255,
  ...ascii.encode('JFXX'), 0, 16,
  ..._jpeg,
  ..._progressive.skip(20),
];

final _gif = base64Decode(
  'R0lGODdhCAAMAIEAANwtHwAAAAAAAAAAACwAAAAACAAMAAAIEgABCBxIsKDBgwgTKlzIsGHBgAA7',
);
final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAgAAAAMCAIAAADQ/GvKAAAAFElEQVR4nGO8oyvPgA0wYRUd0RIAaJgBQCtodjAAAAAASUVORK5CYII=',
);
final _webp = base64Decode(
  'UklGRjoAAABXRUJQVlA4IC4AAADQAQCdASoIAAwAAUAmJaACdLoB+AADsAD+71Ev/kF6t823b/76Ae9APegH9fAA',
);
final _avif = base64Decode(
  'AAAAIGZ0eXBhdmlmAAAAAGF2aWZtaWYxbWlhZk1BMUIAAADrbWV0YQAAAAAAAAAhaGRscgAAAAAAAAAAcGljdAAAAAAAAAAAAAAAAAAAAAAOcGl0bQAAAAAAAQAAAB5pbG9jAAAAAEQAAAEAAQAAAAEAAAETAAAAKwAAAChpaW5mAAAAAAABAAAAGmluZmUCAAAAAAEAAGF2MDFDb2xvcgAAAABqaXBycAAAAEtpcGNvAAAAFGlzcGUAAAAAAAAACAAAAAwAAAAQcGl4aQAAAAADCAgIAAAADGF2MUOBAAwAAAAAE2NvbHJuY2x4AAEADQAGgAAAABdpcG1hAAAAAAAAAAEAAQQBAoMEAAAAM21kYXQSAAoIGAj9tEBDQaEyHRTHh4ZlAgggnlAAAAC+s0J6iSNRjXgwpzr6ltEU',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadHomeFonts);
  for (final tv in [false, true]) {
    final platform = tv ? 'tv' : 'desktop';
    testWidgets(
      '$platform saved, rejected and refreshed artwork across restart',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = tv
            ? const Size(1280, 720)
            : const Size(1024, 768);
        addTearDown(tester.view.reset);
        final dir = Directory.systemTemp.createTempSync('posters_');
        addTearDown(() => dir.deleteSync(recursive: true));
        final path = dir.path + '/test.sqlite';
        final vault = FakeVaultStore().open(VaultAccount.generate());
        addTearDown(vault.close);
        await vault.replace(
          ProviderCredentials(
            'https://catalogue.invalid/base',
            'fixture user',
            'fixture-value',
          ),
        );
        final policy = OriginPolicy();
        final requests = <String>[];
        final cases = <(String?, List<int>?, String?)>[
          ('art/film%20card.jpgv', _jpeg, null),
          ('/sets%20one/show%20card.jpg', _jpeg, null),
          ('/a.bmp', _bmp, null),
          ('/b.jpe', _jpeg, null),
          ('/c.jfif', _jpeg, null),
          ('/movie.jpgv', _video, 'AR139'),
          ('/inert.jpgv', ascii.encode('MZ-inert'), 'AR139'),
          ('/truncated.jpgv', _jpeg.sublist(0, _jpeg.length - 3), 'AR105'),
          ('/bad.jpgv', [255, 216, 255, 217], 'AR105'),
          ('/wide.jpgv', _large, 'AR141'),
          ('/huge.jpgv', Uint8List(512 * 1024 + 1), 'AR102'),
          ('/two.jpgv', _animated, 'AR140'),
          ('https://127.0.0.1/bad.jpgv', null, 'AR130'),
          ('/private-marker.jpgv?token=hidden', null, 'AR137'),
          ('/fixture%20user.jpgv', null, 'AR138'),
          (null, null, null),
          ('/sequence.jpgv', [..._jpeg, ..._jpeg], 'AR140'),
          ('/trailing.jpgv', [..._jpeg, 1, 255, 217], 'AR105'),
          ('/progressive.jpgv', _progressive, null),
          ('/embedded.jpgv', _thumbnail, null),
          ('/static.jpgv', _gif, null),
          ('/double.jpgv', [..._gif, ..._gif], 'AR140'),
          ('/junk.jpgv', [..._gif, 1, 59], 'AR105'),
          ('/png.jpgv', [..._png, ..._png], 'AR105'),
          ('/bmp.jpgv', [..._bmp, ..._bmp], 'AR105'),
          ('/webp.jpgv', [..._webp, ..._webp], 'AR105'),
          ('/avif.jpgv', [..._avif, ..._avif], 'AR105'),
          // A single GIF frame on a 4000 by 2001 logical screen.
          (
            '/pixels.gif',
            [..._gif.take(6), 160, 15, 209, 7, ..._gif.skip(10)],
            'AR142',
          ),
          ('https://image.tmdb.org/t/p/w780/Card.JPG', _jpeg, null),
        ];
        NetworkResponse reply(List<int> bytes) => NetworkResponse(
          200,
          NetworkHeaders({
            'content-type': [
              identical(bytes, _jpeg) ? 'video/mp4' : 'image/jpeg',
            ],
          }),
          Stream.value(bytes),
        );
        final network = ScopedNetworkClient(
          FakeNetworkTransport((request, _) {
            final action = request.uri.queryParameters['action'];
            if (action != null) {
              final film = action == 'get_vod_streams';
              return reply(
                utf8.encode(
                  jsonEncode(
                    action.endsWith('_categories')
                        ? [
                            {'category_id': 1, 'category_name': 'Group'},
                          ]
                        : [
                            for (final (i, item) in cases.indexed)
                              {
                                (film ? 'stream_id' : 'series_id'): i + 1,
                                'name': 'Card $i',
                                'category_id': 1,
                                (film ? 'stream_icon' : 'cover'): item.$1,
                              },
                          ],
                  ),
                ),
              );
            }
            requests.add(request.uri.path);
            expect(request.headers, isEmpty);
            expect(request.allowRedirects, isFalse);
            expect(request.publicArtwork, isTrue);
            if (request.uri.path == '/base/art/film%20card.jpgv') {
              return NetworkResponse(
                302,
                NetworkHeaders({
                  'location': ['/new%20art/moved%20card.jpgv'],
                }),
                const Stream.empty(),
              );
            }
            if (request.uri.path == '/new%20art/moved%20card.jpgv')
              return reply(_jpeg);
            if (request.uri.path == '/t/p/w500/Card.JPG') return reply(_large);
            if (request.uri.path == '/t/p/w342/Card.JPG') return reply(_jpeg);
            final item = cases.singleWhere(
              (item) => item.$1 == request.uri.path,
            );
            return reply(item.$2!);
          }),
          policy,
          NetworkLimits(maxRetries: 0),
        );
        addTearDown(network.close);
        await tester.runAsync(() async {
          final db = openLocalDatabase(path);
          try {
            final repo = XtreamCatalogue(db, network, vault);
            for (final shelf in [Shelf.movies, Shelf.series]) {
              db.beginSection(
                  shelf == Shelf.movies
                      ? LibraryKind.movies
                      : LibraryKind.series,
                )
                ..stage([ListingRow('1', 'Card 0'), ListingRow('2', 'Card 1')])
                ..commit();
              await repo.importSection(shelf).drain<void>();
            }
          } finally {
            db.close();
          }
        });
        expect(requests, isEmpty);
        expect(
          latin1.decode(File(path).readAsBytesSync()),
          isNot(contains('private-marker')),
        );
        final db = openLocalDatabase(path);
        addTearDown(db.close);
        final titles = XtreamTitles(
          db,
          network,
          vault,
          policy,
          checkPoster: posterSizeFailure,
        );
        addTearDown(titles.dispose);
        final repo = XtreamCatalogue(db, network, vault, titles: titles);
        for (final shelf in [Shelf.movies, Shelf.series]) {
          final kind = shelf == Shelf.movies
              ? LibraryKind.movies
              : LibraryKind.series;
          final rows = db.listings(
            LibraryPage(kind, offset: 0, limit: cases.length),
          );
          final items = repo.read(shelf, 0, cases.length).items;
          expect(items, hasLength(cases.length));
          for (final (i, (input, payload, code)) in cases.indexed) {
            final node = FocusNode();
            addTearDown(node.dispose);
            final row = rows[i];
            final saved = i == 0
                ? '/base/$input'
                : code == 'AR137' || code == 'AR138'
                ? null
                : input;
            final shortcut = db.search.listing(LibraryKey(kind, row.id))!;
            for (final current in [row, shortcut]) {
              expect(current.artwork, saved);
              expect(current.artworkRejection, switch (code) {
                'AR137' => ArtworkRejection.invalid,
                'AR138' => ArtworkRejection.private,
                _ => null,
              });
            }
            final item = shelf == Shelf.movies
                ? items[i]
                : repo.resolvePoster(items[i].id, items[i].title)!;
            requests.clear();
            await tester.pumpWidget(
              GcApp(
                tv: tv,
                home: GcPage(
                  title: 'Library',
                  body: GcShelf(
                    title: shelf == Shelf.movies ? 'Movies' : 'Series',
                    fallback: node,
                    children: [
                      GcPosterCard(
                        label: row.title,
                        artworkKey: ValueKey((shelf, i)),
                        focusNode: node,
                        poster: LocalPoster(
                          null,
                          (released) =>
                              titles.loadPoster(item, released: released),
                        ),
                        onPressed: () {},
                      ),
                    ],
                  ),
                ),
              ),
            );
            node.requestFocus();
            var rendered = false;
            for (var attempt = 0; attempt < 30; attempt++) {
              await tester.pumpAndSettle();
              final point = tester.getCenter(find.text(row.title));
              final offset =
                  ((point.dy.round() - 60) *
                          tester.view.physicalSize.width.toInt() +
                      point.dx.round()) *
                  4;
              final shot = captureImage(tester.element(find.byType(GcApp)));
              final pixels = (await tester.runAsync(() async {
                final image = await shot;
                final bytes = (await image.toByteData())!.buffer.asUint8List();
                image.dispose();
                return bytes;
              }))!;
              final red = pixels[offset] - pixels[offset + 2] > 120;
              final ready = code != null
                  ? find.textContaining('($code)').evaluate().isNotEmpty
                  : red == (payload != null);
              if (!ready) continue;
              expect(red, code == null && payload != null);
              final out = Platform.environment['GUIDECAST_EVIDENCE'];
              if (out != null &&
                  (i <= 2 ||
                      i >= 16 ||
                      code != null && shelf == Shelf.movies)) {
                final family = shelf.name;
                await tester.runAsync(
                  () =>
                      File('$out/$platform-import-$family-$i.rgba.gz')
                          .writeAsBytes(gzip.encode(pixels)),
                );
              }
              rendered = true;
              break;
            }
            expect(rendered, isTrue, reason: 'Case $i $code');
            expect(node.hasPrimaryFocus, isTrue);
            expect(
              find.textContaining(RegExp(r'AR[123][0-9]{2}')),
              code == null ? findsNothing : findsOneWidget,
            );
            expect(
              find.textContaining(RegExp('private-marker|fixture|[.]jpgv|://')),
              findsNothing,
            );
            expect(requests, [
              if (input?.startsWith('https://image.tmdb.org/') ?? false) ...[
                '/t/p/w500/Card.JPG',
                '/t/p/w342/Card.JPG',
              ] else if (payload != null)
                saved,
              if (i == 0) '/new%20art/moved%20card.jpgv',
            ]);
          }
        }
      },
    );
  }
}
