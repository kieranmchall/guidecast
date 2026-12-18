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
    runApp(WindowsInstallation(windowsProfile(arguments)).app());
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
    'Your Windows profile folder is missing. Sign in to the original Windows profile and reopen Guidecast.',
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
  ),
  invalid(
    'W108',
    'The Guidecast data folder is invalid. Restore the original local folder and reopen Guidecast.',
  ),
  full('W109', 'Your drive is full. Free up space and reopen Guidecast.'),
  io(
    'W110',
    'Windows could not read or write the local data folder. Check the drive and reopen Guidecast.',
  );

  const WindowsStartup(this.code, this.guidance);
  final String code;
  final String guidance;
}

enum WindowsStep {
  account(''),
  profile('P'),
  directory('D'),
  inspect('I'),
  lock('L');

  const WindowsStep(this.suffix);
  final String suffix;
}

final class WindowsStartupIssue implements Exception {
  const WindowsStartupIssue(this.cause, [this.step = WindowsStep.account]);
  final WindowsStartup cause;
  final WindowsStep step;
  String get code => '${cause.code}${step.suffix}';
  String get guidance => cause.guidance;
}

WindowsStartupIssue windowsStartupFailure(Object error) => switch (error) {
  WindowsStartupIssue() => error,
  WindowsStartup() => WindowsStartupIssue(error),
  VaultFailure.invalid => const WindowsStartupIssue(WindowsStartup.handle),
  PathAccessException() => const WindowsStartupIssue(WindowsStartup.denied),
  FileSystemException() => const WindowsStartupIssue(WindowsStartup.storage),
  _ => const WindowsStartupIssue(WindowsStartup.unknown),
};

Directory windowsProfile(List<String> arguments) {
  if (arguments case ['profile', final path]) {
    if (path.isNotEmpty &&
        !path.contains('\u0000') &&
        Directory(path).isAbsolute) {
      return Directory(path);
    }
    throw const WindowsStartupIssue(
      WindowsStartup.invalid,
      WindowsStep.profile,
    );
  }
  if (arguments case ['failure', final stage, final reason]) {
    final step = switch (stage) {
      'profile' => WindowsStep.profile,
      'directory' => WindowsStep.directory,
      'inspect' => WindowsStep.inspect,
      'lock' => WindowsStep.lock,
      _ => throw const WindowsStartupIssue(WindowsStartup.unknown),
    };
    final cause = switch (reason) {
      'missing' => WindowsStartup.profile,
      'invalid' => WindowsStartup.invalid,
      'busy' => WindowsStartup.busy,
      'denied' => WindowsStartup.denied,
      'full' => WindowsStartup.full,
      'io' => WindowsStartup.io,
      _ => WindowsStartup.unknown,
    };
    throw WindowsStartupIssue(cause, step);
  }
  throw const WindowsStartupIssue(WindowsStartup.unknown);
}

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
