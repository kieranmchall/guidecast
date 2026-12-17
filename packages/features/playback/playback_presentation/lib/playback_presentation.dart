import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/widgets.dart' show BuildContext, FocusNode;
import 'package:flutter_bloc/flutter_bloc.dart' show BlocBuilder;
import 'package:playback_application/playback_application.dart';
import 'package:playback_domain/playback_domain.dart';

enum _Control { play, reveal, hide, toggle, rewind, forward }

typedef _View = ({OnDemandProgress progress, bool visible});
const _opening = (
  phase: OnDemandPhase.loading,
  position: Duration.zero,
  seek: false,
);

final class _OnDemandPlayer extends Bloc<Object, _View> {
  _OnDemandPlayer(this.watch, this.item, this.allowed)
    : super((progress: _opening, visible: false)) {
    on<OnDemandProgress>((progress, emit) {
      emit((progress: progress, visible: state.visible));
    });
    on<_Control>((event, emit) {
      final current = state.progress;
      try {
        switch (event) {
          case _Control.play:
            _subscription?.cancel();
            emit((progress: _opening, visible: false));
            _subscription = watch.start(item, allowed).listen((value) {
              if (!isClosed) add(value);
            });
          case _Control.reveal:
            emit((progress: current, visible: true));
          case _Control.hide:
            emit((progress: current, visible: false));
          case _Control.toggle:
            watch.toggle(current);
          case _Control.rewind:
          case _Control.forward:
            watch.jump(current, event == _Control.forward);
        }
      } catch (_) {
        watch.stop();
        emit((
          progress: (
            phase: OnDemandPhase.failed,
            position: Duration.zero,
            seek: false,
          ),
          visible: false,
        ));
      }
    });
  }
  final WatchOnDemand watch;
  final OnDemandTarget item;
  final bool Function() allowed;
  StreamSubscription<OnDemandProgress>? _subscription;
  @override
  Future<void> close() async {
    _subscription?.cancel();
    watch.stop();
    await super.close();
  }
}

Future<void> showOnDemand(
  BuildContext context,
  WatchOnDemand watch,
  OnDemandTarget item,
  GcVideoSurface surface,
  bool Function() allowed,
) async {
  final player = _OnDemandPlayer(watch, item, allowed);
  final picture = FocusNode();
  final primary = FocusNode();
  try {
    player.add(_Control.play);
    await GcTheatre.open(
      context,
      (close) => BlocBuilder<_OnDemandPlayer, _View>(
        bloc: player,
        builder: (_, view) {
          final progress = view.progress;
          final phase = progress.phase;
          final kind = item.episode == null ? 'movie' : 'episode';
          final message = switch (phase) {
            OnDemandPhase.loading => 'Opening $kind…',
            OnDemandPhase.buffering => 'Buffering…',
            OnDemandPhase.failed => 'Couldn’t play this $kind.',
            OnDemandPhase.denied => 'Playback unavailable.',
            OnDemandPhase.ended =>
              item.episode == null ? 'Movie ended.' : 'Episode ended.',
            _ => null,
          };
          final terminal =
              phase == OnDemandPhase.failed ||
              phase == OnDemandPhase.denied ||
              phase == OnDemandPhase.ended;
          void back() {
            if (view.visible && !terminal) {
              player.add(_Control.hide);
              GcFocus.afterLayout(picture);
            } else {
              close();
            }
          }

          return GcBack(
            onBack: back,
            child: GcVideoSlot(
              surface: surface,
              label: 'Show playback controls',
              fullScreen: true,
              focusNode: picture,
              onPressed: () {
                if (!view.visible && message == null) {
                  player.add(_Control.reveal);
                  GcFocus.afterLayout(primary);
                }
              },
              controls: view.visible || message != null
                  ? GcTransportBar(
                      message: message,
                      actions: [
                        if (phase == OnDemandPhase.failed ||
                            phase == OnDemandPhase.ended)
                          GcButton(
                            label: phase == OnDemandPhase.failed
                                ? 'Retry'
                                : 'Replay',
                            autofocus: true,
                            onPressed: () => player.add(_Control.play),
                          ),
                        if (view.visible && !terminal && message == null) ...[
                          GcButton(
                            label: phase == OnDemandPhase.paused
                                ? 'Resume'
                                : 'Pause',
                            focusNode: primary,
                            onPressed: () => player.add(_Control.toggle),
                          ),
                          if (progress.seek) ...[
                            GcButton(
                              label: 'Back 10 seconds',
                              onPressed: () => player.add(_Control.rewind),
                            ),
                            GcButton(
                              label: 'Forward 10 seconds',
                              onPressed: () => player.add(_Control.forward),
                            ),
                          ],
                        ],
                        GcButton(
                          label: 'Exit playback',
                          kind: GcButtonKind.secondary,
                          onPressed: close,
                        ),
                      ],
                    )
                  : null,
            ),
          );
        },
      ),
    );
  } finally {
    // Stop synchronously and restore the opener independently of Bloc cleanup.
    unawaited(player.close());
    picture.dispose();
    primary.dispose();
  }
}
