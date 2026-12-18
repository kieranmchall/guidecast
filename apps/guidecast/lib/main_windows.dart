import 'dart:io';

import 'package:design_system/design_system.dart';
import 'package:flutter/widgets.dart' show Widget, runApp;
import 'package:vault_core/vault_core.dart';
import 'package:vault_platform/windows_vault.dart';

import 'account.dart';
import 'guidecast.dart';
import 'main.dart' show GuidecastRoot;

/// The runner supplies the locked profile directory from FOLDERID_LocalAppData.
/// It never forwards command-line arguments or takes a path from the environment.
void main(List<String> arguments) {
  try {
    if (!Platform.isWindows) throw WindowsStartup.unsupported;
    if (arguments case ['busy']) throw WindowsStartup.busy;
    if (arguments case ['denied']) throw WindowsStartup.denied;
    if (arguments case ['profile', final path]
        when Directory(path).isAbsolute) {
      runApp(WindowsInstallation(Directory(path)).app());
      return;
    }
    throw WindowsStartup.profile;
  } catch (error) {
    final failure = windowsStartupFailure(error);
    runApp(
      GcApp(
        home: GcPage(
          title: 'Guidecast',
          body: GcStatus(
            kind: GcStatusKind.error,
            message: '${failure.guidance} (${failure.code})',
          ),
        ),
      ),
    );
  }
}

enum WindowsStartup implements Exception {
  unsupported('W101', 'Open this build on a Windows 10 or 11 x64 PC.'),
  profile(
    'W102',
    'Sign in to your local Windows profile and reopen Guidecast.',
  ),
  busy('W103', 'Close the other Guidecast window and reopen the app.'),
  denied(
    'W104',
    'Check access to your local Guidecast folder and reopen the app.',
  ),
  handle(
    'W105',
    'Your account record is damaged. Keep the original data and restore access to your Windows profile.',
  ),
  storage(
    'W106',
    'Check free space and local storage access, then reopen Guidecast.',
  ),
  unknown(
    'W107',
    'Guidecast could not open your local account. Restart the app.',
  );

  const WindowsStartup(this.code, this.guidance);
  final String code;
  final String guidance;
}

WindowsStartup windowsStartupFailure(Object error) => switch (error) {
  WindowsStartup() => error,
  VaultFailure.invalid => WindowsStartup.handle,
  PathAccessException() => WindowsStartup.denied,
  FileSystemException() => WindowsStartup.storage,
  _ => WindowsStartup.unknown,
};

final class WindowsInstallation {
  WindowsInstallation(
    this.folder, {
    CredentialVault Function(VaultAccount) openVault =
        createWindowsCredentialVault,
  }) : _openVault = openVault,
       host = AccountHost(folder, openVault: openVault);

  final Directory folder;
  final AccountHost host;
  final CredentialVault Function(VaultAccount) _openVault;

  GuidecastSession openSession() => GuidecastSession(
    host.activePolicy,
    account: host.account,
    databasePath: '${folder.path}/${host.libraryId}.sqlite',
    openVault: _openVault,
  );

  Widget app() => GcApp(
    home: GuidecastRoot(
      signIn: host.signIn,
      editor: host.editor,
      onClose: host.close,
      openSession: openSession,
    ),
  );
}
