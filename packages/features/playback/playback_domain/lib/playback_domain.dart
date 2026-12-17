/// Local provider identity only. No address or account data crosses this API.
final class LiveChannel {
  LiveChannel(this.id) {
    if (!RegExp(r'^[a-zA-Z0-9_][a-zA-Z0-9_.-]{0,127}$').hasMatch(id)) {
      throw const FormatException('Invalid channel identity');
    }
  }
  final String id;
}

enum LiveFormat { hls, transportStream }

enum LiveEvent {
  playing,
  buffering,
  interrupted,
  incompatible,
  rejected,
  blocked,
  failed,
}

/// One attempt at a time. Stop invalidates pending resolution synchronously.
abstract interface class LiveTransport {
  Stream<LiveEvent> start(LiveChannel channel, LiveFormat format);
  void stop();
}
