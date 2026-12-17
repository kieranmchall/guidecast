import 'dart:io';

import 'package:account_presentation/account_presentation.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/widgets.dart'
    show BuildContext, State, StatefulWidget, Widget, runApp;

import 'account.dart';

void main() {
  try {
    final home = Platform.environment['HOME'];
    if (home == null || home.isEmpty || !Platform.isMacOS) {
      throw UnsupportedError('Secure account storage requires macOS.');
    }
    final host = AccountHost(
      Directory('$home/Library/Application Support/Guidecast'),
    );
    runApp(GcApp(home: _Setup(host: host)));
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

class _Setup extends StatefulWidget {
  const _Setup({required this.host});
  final AccountHost host;
  @override
  State<_Setup> createState() => _SetupState();
}

class _SetupState extends State<_Setup> {
  late final AccountBloc _bloc;
  @override
  void initState() {
    super.initState();
    _bloc = AccountBloc(widget.host.signIn);
  }

  @override
  void dispose() {
    _bloc.close();
    widget.host.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SignInPage(bloc: _bloc);
}
