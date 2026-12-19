import 'dart:io';
import 'dart:typed_data';

import 'package:database_core/database_core.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/services.dart' show FontLoader;
import 'package:flutter_test/flutter_test.dart';
import 'package:guidecast/guidecast.dart';
import 'package:guidecast/library.dart';
import 'package:library_data/search.dart';
import 'package:network_core/network_core.dart';
import 'package:network_testing/network_testing.dart';
import 'package:player_testing/player_testing.dart';
import 'package:vault_core/vault_core.dart';
import 'package:vault_testing/vault_testing.dart';

final homeDate = DateTime.utc(2027, 2, 5, 18);

Future<void> loadHomeFonts() async {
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
}

Future<ScriptedPlayer> mountHome(
  WidgetTester tester,
  bool tv,
  LocalDatabase db,
  FakeNetworkTransport network, {
  DateTime Function()? now,
  StoredSearch Function(LocalDatabase) openSearch = StoredSearch.new,
}) async {
  db.beginGuide(GuideSource.provider)
    ..stage([
      GuideStation('a'),
      GuideInterval(
        'a',
        homeDate,
        homeDate.add(const Duration(hours: 1)),
        'Coastal news',
      ),
    ])
    ..commit(homeDate);
  final vault = FakeVaultStore(), account = VaultAccount.generate();
  final handle = vault.open(account);
  await handle.replace(
    ProviderCredentials('https://fixture.invalid', 'test', 'synthetic'),
  );
  handle.close();
  final player = ScriptedPlayer();
  await tester.pumpWidget(
    GcApp(
      tv: tv,
      home: SignedInLibrary(
        now: now ?? () => homeDate,
        video: (_) => const GcStatus(message: 'Synthetic picture'),
        openSession: () => GuidecastSession(
          OriginPolicy(),
          account: account,
          databasePath: 'unused',
          openDatabase: (_) => db,
          openSearch: openSearch,
          createPlayer: (_) => player,
          openVault: vault.open,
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

  return player;
}
