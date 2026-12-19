import 'dart:async';

import 'package:design_system/design_system.dart';
import 'package:flutter/widgets.dart'
    show BuildContext, State, StatefulWidget, Widget;
import 'package:player_mpv/playback_activity.dart';

import 'guidecast.dart';

/// The signed-in Settings page is shared by live and on-demand playback.
/// Show only the bounded problem and remedy, never the current media.
class PlaybackSettings extends StatefulWidget {
  const PlaybackSettings({
    super.key,
    required this.session,
    required this.child,
  });

  final GuidecastSession session;
  final Widget child;

  @override
  State<PlaybackSettings> createState() => _PlaybackSettingsState();
}

class _PlaybackSettingsState extends State<PlaybackSettings> {
  late StreamSubscription<void> _changes;

  void _listen() {
    _changes = widget.session.activityChanges.listen((_) => setState(() {}));
  }

  @override
  void initState() {
    super.initState();
    _listen();
  }

  @override
  void didUpdateWidget(PlaybackSettings oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.session != oldWidget.session) {
      unawaited(_changes.cancel());
      _listen();
    }
  }

  @override
  void dispose() {
    unawaited(_changes.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => GcForm(
    children: [
      if (widget.session.activityFailure case final failure?)
        GcStatus(
          kind: GcStatusKind.error,
          message: '${_guidance(failure)} (${failure.code})',
        ),
      widget.child,
    ],
  );

  String _guidance(IdleActivityFailure failure) => switch (failure) {
    IdleActivityFailure.linkage => 'Guidecast couldn’t load Mac sleep controls. Update Guidecast to keep the screen awake during playback.',
    IdleActivityFailure.refused => 'Your Mac declined the request to stay awake. Switch back to Guidecast while video plays to try again.',
    IdleActivityFailure.acquisition => 'Guidecast couldn’t keep the screen awake. Pause and resume the video to try again.',
    IdleActivityFailure.release => 'Your Mac may stay awake after playback. Quit and reopen Guidecast to restore normal sleep.',
  };
}
