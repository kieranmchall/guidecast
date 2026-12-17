import 'dart:io';

import 'package:account_application/account_application.dart';
import 'package:account_presentation/account_presentation.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/widgets.dart'
    show
        StatelessWidget,
        BuildContext,
        State,
        StatefulWidget,
        Widget,
        VoidCallback,
        runApp;
import 'package:navigation_presentation/navigation_presentation.dart';
import 'package:player_mpv/player_mpv.dart';

import 'account.dart';
import 'guidecast.dart';
import 'library.dart';

void main() {
  try {
    final home = Platform.environment['HOME'];
    if (home == null || home.isEmpty || !Platform.isMacOS) {
      throw UnsupportedError('Secure account storage requires macOS.');
    }
    final folder = Directory('$home/Library/Application Support/Guidecast');
    final host = AccountHost(folder);
    runApp(GcApp(home: _MacHost(host, folder)));
  } catch (_) {
    runApp(
      const GcApp(
        home: GcPage(
          title: 'Guidecast',
          body: GcStatus(
            kind: GcStatusKind.error,
            message: 'Cannot open your account. Check access to Application Support on your Mac and reopen Guidecast.',
          ),
        ),
      ),
    );
  }
}

class GuidecastRoot extends StatefulWidget {
  const GuidecastRoot({
    super.key,
    required this.signIn,
    required this.onClose,
    this.openSession,
    this.continuous = false,
    this.now = DateTime.now,
  });
  final GuidecastSession Function()? openSession;
  final bool continuous;
  final SignIn signIn;
  final DateTime Function() now;
  final VoidCallback onClose;
  @override
  State<GuidecastRoot> createState() => _SetupState();
}

class _SetupState extends State<GuidecastRoot> {
  late final AccountBloc _bloc;
  @override
  void initState() {
    super.initState();
    _bloc = AccountBloc(widget.signIn);
  }

  @override
  void dispose() {
    _bloc.close();
    widget.onClose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SignInPage(
    bloc: _bloc,
    signedIn: widget.openSession == null
        ? const GuidecastNavigation()
        : SignedInLibrary(
            openSession: widget.openSession!,
            continuous: widget.continuous,
            now: widget.now,
            onReset: () => _bloc.add(LocalResetCompleted()),
          ),
  );
}

class _MacHost extends StatelessWidget {
  const _MacHost(this.host, this.folder);
  final AccountHost host;
  final Directory folder;
  @override
  Widget build(BuildContext context) => GuidecastRoot(
    signIn: host.signIn,
    continuous: true,
    onClose: host.close,
    openSession: () => GuidecastSession(
      host.activePolicy,
      createPlayer: (policy) => createMpvPlayer(
        policy,
        approveMediaOrigin: (origin) async {
          if (!context.mounted) return false;
          return GcConfirmation.ask(
            context,
            title: 'Allow this media server?',
            message:
                'Your provider sent playback to $origin. '
                '${origin.startsWith("http://") ? "HTTP exposes the stream and its access link in transit. " : ""}'
                'Only allow a server you trust. Permission lasts until you leave this account or quit.',
            cancel: 'Cancel',
            confirm: 'Allow playback',
          );
        },
      ),
      account: host.account,
      databasePath: '${folder.path}/${host.libraryId}.sqlite',
    ),
  );
}
