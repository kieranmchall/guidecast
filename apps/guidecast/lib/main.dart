import 'dart:io';

import 'package:account_application/account_application.dart';
import 'package:account_presentation/account_presentation.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/widgets.dart'
    show
        BuildContext,
        State,
        StatefulWidget,
        Widget,
        UniqueKey,
        VoidCallback,
        runApp;
import 'package:navigation_presentation/navigation_presentation.dart';
import 'package:playback_presentation/playback_presentation.dart'
    show PlaybackMediaScope;

import 'account.dart';
import 'guidecast.dart';
import 'library.dart';
import 'media_controls.dart';
import 'playback_activity.dart';

void main() {
  try {
    final home = Platform.environment['HOME'];
    if (home == null || home.isEmpty || !Platform.isMacOS) {
      throw UnsupportedError('Secure account storage requires macOS.');
    }
    final folder = Directory('$home/Library/Application Support/Guidecast');
    final host = AccountHost(folder);
    runApp(
      PlaybackMediaScope(
        connect: connectMediaControls,
        child: GcApp(
          home: GuidecastRoot(
            signIn: host.signIn,
            editor: host.editor,
            onClose: host.close,
            openSession: () => GuidecastSession(
              host.activePolicy,
              account: host.account,
              beginFocusedPlayback: beginFocusedPlayback,
              databasePath: '${folder.path}/${host.libraryId}.sqlite',
            ),
          ),
        ),
      ),
    );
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
    this.video,
    this.editor,
    this.now = DateTime.now,
  });
  final GuidecastSession Function()? openSession;
  final GcVideoSurface? video;
  final SignIn signIn;
  final EditAccount? editor;
  final DateTime Function() now;
  final VoidCallback onClose;
  @override
  State<GuidecastRoot> createState() => _SetupState();
}

class _SetupState extends State<GuidecastRoot> {
  late final AccountBloc _bloc;
  UniqueKey _generation = UniqueKey();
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
    usesKeychain: Platform.isMacOS,
    signedIn: widget.openSession == null
        ? const GuidecastNavigation()
        : SignedInLibrary(
            key: _generation,
            keepPlayingWhenHidden: Platform.isMacOS,
            editor: widget.editor,
            onReplaced: () => setState(() => _generation = UniqueKey()),
            openSession: widget.openSession!,
            video: widget.video,
            now: widget.now,
            onReset: () => _bloc.add(LocalResetCompleted()),
          ),
  );
}
