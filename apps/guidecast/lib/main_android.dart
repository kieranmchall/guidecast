import 'dart:io';

import 'package:design_system/design_system.dart';
import 'package:flutter/widgets.dart' show runApp;
import 'package:network_core/network_core.dart';
import 'package:network_dio/network_dio.dart';
import 'package:player_core/player_core.dart';
import 'package:vault_core/vault_core.dart';

import 'account.dart';
import 'android_playback.dart';
import 'android_storage.dart';
import 'guidecast.dart';
import 'main.dart' show GuidecastRoot;

Future<void> main() async => runApp(await androidTvApp());

Future<GcApp> androidTvApp({
  Future<Directory> Function() applicationDirectory =
      androidApplicationDirectory,
  CredentialVault Function(VaultAccount) openVault = openAndroidVault,
  NetworkClient Function(OriginPolicy) connect = createNetworkClient,
  DateTime Function() now = DateTime.now,
}) async {
  try {
    final home = await applicationDirectory();
    final host = AccountHost(
      home,
      openVault: openVault,
      connect: connect,
      now: now,
    );
    return GcApp(
      tv: true,
      home: GuidecastRoot(
        signIn: host.signIn,
        now: now,
        editor: host.editor,
        onClose: host.close,
        video: (_) => GcVideoPicture.placeholder(
          'Video is unavailable in this TV setup build. Press Back to browse.',
        ),
        openSession: () {
          late final GuidecastSession session;
          return session = GuidecastSession(
            host.activePolicy,
            account: host.account,
            databasePath: '${home.path}/${host.libraryId}.sqlite',
            openVault: openVault,
            connect: connect,
            createPlayer: (_) => AndroidPlayback(
              _SetupPlayer(),
              onLiveInterruption: () => session.playback.stop(),
            ),
          );
        },
      ),
    );
  } catch (failure) {
    final message = switch (failure) {
      VaultFailure.denied => 'Guidecast was denied access to private storage. Unlock this TV profile and reopen Guidecast. (TV101)',
      VaultFailure.inaccessible => 'Private storage is unavailable. Restart your TV and try again. (TV102)',
      VaultFailure.invalid => 'The saved account record is damaged. Keep the app installed and request help with this code. (TV103)',
      FileSystemException() => 'Guidecast couldn’t open its account file. Check available TV storage and reopen Guidecast. (TV104)',
      _ => 'Guidecast couldn’t open the local account. Reopen the app and quote this code if it happens again. (TV105)',
    };
    return GcApp(
      tv: true,
      home: GcPage(
        title: 'Guidecast',
        body: GcStatus(kind: GcStatusKind.error, message: message),
      ),
    );
  }
}

/// The desktop native bridge has no Android build. Keep the normal player
/// events and VIDEO-OUTPUT recovery path, but never request a media source.
final class _SetupPlayer extends SessionPlayer {
  @override
  Future<int> open(MediaKind kind, ResolveSource resolve) =>
      super.open(kind, (_) async => throw PlayerFailure.videoOutput);

  @override
  void load(Tune tune, MediaSource source) => throw PlayerFailure.videoOutput;
  @override
  void release() {}
  @override
  void setPaused(bool paused) => throw PlayerFailure.unavailable;
  @override
  void setPosition(Duration position) => throw PlayerFailure.unavailable;
  @override
  void setTrack(TrackKind kind, int? id) => throw PlayerFailure.unavailable;
}
