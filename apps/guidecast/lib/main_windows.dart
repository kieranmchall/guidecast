import 'dart:io';

import 'package:design_system/design_system.dart';
import 'package:flutter/widgets.dart' show Widget, runApp;
import 'package:vault_core/vault_core.dart';
import 'package:vault_platform/windows_vault.dart';

import 'account.dart';
import 'guidecast.dart';
import 'main.dart' show GuidecastRoot;
import 'windows_search.dart';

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
  ),
  componentMissing(
    'W111',
    'A required Windows component is missing. Reinstall the complete Guidecast package.',
  ),
  componentInvalid(
    'W112',
    'A Windows component is invalid. Reinstall the complete Guidecast x64 package.',
  ),
  componentDenied(
    'W113',
    'Windows denied access to a required component. Check installation permissions and reopen Guidecast.',
  ),
  componentLoad(
    'W114',
    'A required Windows component could not load. Repair the Guidecast installation and reopen it.',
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
  lock('L'),
  vault('V'),
  database('B');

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
      'vault' => WindowsStep.vault,
      'database' => WindowsStep.database,
      _ => throw const WindowsStartupIssue(WindowsStartup.unknown),
    };
    if (step == WindowsStep.vault || step == WindowsStep.database) {
      throw WindowsStartupIssue(switch (reason) {
        'missing' => WindowsStartup.componentMissing,
        'invalid' => WindowsStartup.componentInvalid,
        'denied' => WindowsStartup.componentDenied,
        _ => WindowsStartup.componentLoad,
      }, step);
    }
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
    openSearch: windowsSearch,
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
