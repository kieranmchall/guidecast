import 'dart:io';

import 'package:design_system/design_system.dart';
import 'package:flutter/widgets.dart' show runApp;
import 'package:vault_core/vault_core.dart';

import 'account.dart';
import 'android_storage.dart';
import 'guidecast.dart';
import 'main.dart' show GuidecastRoot;

Future<void> main() async => runApp(await androidTvApp());

Future<GcApp> androidTvApp() async {
  try {
    final home = await androidApplicationDirectory();
    final host = AccountHost(home, openVault: openAndroidVault);
    return GcApp(
      tv: true,
      home: GuidecastRoot(
        signIn: host.signIn,
        editor: host.editor,
        onClose: host.close,
        openSession: () => GuidecastSession(
          host.activePolicy,
          account: host.account,
          databasePath: '${home.path}/${host.libraryId}.sqlite',
          openVault: openAndroidVault,
        ),
      ),
    );
  } catch (failure) {
    final message = switch (failure) {
      VaultFailure.denied => 'Guidecast was denied access to private storage. Unlock this TV profile and reopen Guidecast. (TV101)',
      VaultFailure.inaccessible => 'Private storage is unavailable. Restart your TV and try again. (TV102)',
      VaultFailure.invalid => 'The saved account record is damaged. Keep the app installed and request help with this code. (TV103)',
      FileSystemException() => 'Guidecast couldn’t open its account file. Check available TV storage and reopen Guidecast. (TV104)',
      _ => 'Guidecast couldn’t open the local account. Reopen the app and quote this code if it happens again. (TV105)',
    };
    return GcApp(
      tv: true,
      home: GcPage(
        title: 'Guidecast',
        body: GcStatus(kind: GcStatusKind.error, message: message),
      ),
    );
  }
}
