part of 'playback_presentation.dart';

class _EpisodeEnd extends StatefulWidget {
  const _EpisodeEnd({
    super.key,
    required this.player,
    required this.episodes,
    required this.exit,
  });
  final _OnDemandPlayer player;
  final EpisodeSequence episodes;
  final void Function() exit;

  @override
  State<_EpisodeEnd> createState() => _EpisodeEndState();
}

class _EpisodeEndState extends State<_EpisodeEnd> {
  late final _countdown = widget.player.watch.episodes;
  late final int _session;
  late final _finished = widget.player.item;
  late final EpisodeOffer _offer;
  int _seconds = EpisodeCountdown.seconds;

  bool get _allowed {
    try {
      return mounted && widget.player.currentSession && widget.player.allowed();
    } catch (_) {
      return false;
    }
  }

  @override
  void initState() {
    super.initState();
    _session = _countdown.session;
    _offer = _allowed
        ? _countdown.resolve(_finished, widget.episodes)
        : const EpisodeOffer(EpisodeEnd.unavailable);
    if (_offer.next != null) {
      _countdown.begin(
        _session,
        tick: _tick,
        stopped: () {
          scheduleMicrotask(() {
            if (mounted) widget.exit();
          });
        },
      );
    }
  }

  void _tick(int seconds) {
    if (!_allowed) return _cancel();
    if (seconds == EpisodeCountdown.expired) return _play();
    setState(() => _seconds = seconds);
  }

  void _cancel() {
    _countdown.claim(_session);
    if (mounted) widget.exit();
  }

  void _play() {
    if (!_countdown.claim(_session)) return;
    if (!_allowed) return _cancel();
    // The list may have changed while the viewer was deciding.
    final next = _countdown.resolve(_finished, widget.episodes).next;
    if (next == null ||
        next.episode != _offer.next?.episode ||
        next.format != _offer.next?.format) {
      return _cancel();
    }
    widget.episodes.advanced(next.streamId);
    widget.player.advance(next);
  }

  @override
  void dispose() {
    _countdown.claim(_session);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final next = _offer.next;
    final message = switch (_offer.state) {
      EpisodeEnd.ready =>
        'Playing in $_seconds ${_seconds == EpisodeCountdown.lastSecond ? "second" : "seconds"}',
      EpisodeEnd.seriesComplete => 'Series complete.',
      EpisodeEnd.finished => 'Episode complete.',
      EpisodeEnd.unsaved =>
        'Couldn’t confirm saved progress (${_offer.checkpoint!.code}). Check watch history before continuing.',
      EpisodeEnd.unavailable =>
        'Episode unavailable (E102). Check the episode list.',
      EpisodeEnd.unsupported =>
        'Unsupported episode format (E103). Choose another episode.',
    };
    return GcBack(
      onBack: _cancel,
      child: GcPage(
        title: next == null ? 'Playback finished' : 'Up next',
        description: next?.identity,
        body: GcForm(
          children: [
            GcStatus(message: message),
            if (next != null)
              GcButton(label: 'Play now', autofocus: true, onPressed: _play),
            GcButton(
              label: next == null ? 'Back to episodes' : 'Cancel',
              kind: GcButtonKind.secondary,
              autofocus: next == null,
              onPressed: _cancel,
            ),
          ],
        ),
      ),
    );
  }
}
