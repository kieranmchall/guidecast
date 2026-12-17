import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:design_system/design_system.dart';
import 'package:flutter/widgets.dart'
    show BuildContext, FocusNode, State, StatefulWidget, Widget;
import 'package:flutter_bloc/flutter_bloc.dart' show BlocBuilder, BlocConsumer;
import 'package:playback_application/playback_application.dart';
import 'package:playback_domain/playback_domain.dart';

part 'overlay.dart';

enum _Control { play, toggle, rewind, forward }

const _opening = (
  phase: OnDemandPhase.loading,
  position: Duration.zero,
  seek: false,
  information: null,
);

final class _OnDemandPlayer extends Bloc<Object, OnDemandProgress> {
  _OnDemandPlayer(this.watch, this.item, this.allowed) : super(_opening) {
    on<OnDemandProgress>((progress, emit) {
      emit(progress);
    });
    on<_Control>((event, emit) {
      final current = state;
      try {
        switch (event) {
          case _Control.play:
            _subscription?.cancel();
            emit(_opening);
            _subscription = watch.start(item, allowed).listen((value) {
              if (!isClosed) add(value);
            });
          case _Control.toggle:
            watch.toggle(current);
          case _Control.rewind:
          case _Control.forward:
            watch.jump(current, event == _Control.forward);
        }
      } catch (_) {
        watch.stop();
        emit((
          phase: OnDemandPhase.failed,
          position: Duration.zero,
          seek: false,
          information: null,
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
  try {
    player.add(_Control.play);
    await GcTheatre.open(
      context,
      (close) => BlocBuilder<_OnDemandPlayer, OnDemandProgress>(
        bloc: player,
        builder: (_, progress) {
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
          return PlaybackOverlay(
            surface: surface,
            exit: close,
            message: message,
            information: progress.information,
            announceEveryTune: false,
            terminal:
                phase == OnDemandPhase.failed ||
                phase == OnDemandPhase.ended ||
                phase == OnDemandPhase.denied,
            controls: (primary) => [
              if (phase == OnDemandPhase.failed || phase == OnDemandPhase.ended)
                GcButton(
                  label: phase == OnDemandPhase.failed ? 'Retry' : 'Replay',
                  focusNode: primary,
                  onPressed: () => player.add(_Control.play),
                ),
              if (message == null) ...[
                GcButton(
                  label: phase == OnDemandPhase.paused ? 'Resume' : 'Pause',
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
            ],
          );
        },
      ),
    );
  } finally {
    // Stop synchronously and restore the opener independently of Bloc cleanup.
    unawaited(player.close());
  }
}
