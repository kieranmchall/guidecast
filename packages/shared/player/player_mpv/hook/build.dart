import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';
import 'package:native_toolchain_c/native_toolchain_c.dart';

Future<void> main(List<String> args) => build(args, (input, output) async {
  if (!input.config.buildCodeAssets) return;
  final os = input.config.code.targetOS;
  if (os == OS.windows) {
    // The x64 installer builds the same C bridge with MinGW-w64 and ships
    // it next to the runner. Its DLL search excludes PATH and the working
    // directory. Contract tests that do not play media need no decoder.
    output.assets.code.add(
      CodeAsset(
        package: input.packageName,
        name: 'src/engine.dart',
        linkMode: DynamicLoadingSystem(Uri.file('guidecast_mpv.dll')),
      ),
    );
    return;
  }
  if (os != OS.macOS && os != OS.linux) return;
  await CBuilder.library(
    name: 'guidecast_mpv',
    assetName: 'src/engine.dart',
    sources: [
      'src/bridge.c',
      if (os == OS.macOS) ...[
        'src/presentation.m',
        'src/media_controls.m',
        'src/playback_activity.m',
      ],
    ],
    includes: ['src'],
    frameworks: [
      if (os == OS.macOS) ...[
        'AppKit',
        'CoreVideo',
        'OpenGL',
        'IOSurface',
        'MediaPlayer',
      ],
    ],
    flags: [
      if (os == OS.macOS) ...[
        '-fobjc-arc',
        '-I/opt/homebrew/include',
        '-I/usr/local/include',
        '-L/opt/homebrew/lib',
        '-L/usr/local/lib',
      ],
    ],
    libraries: ['mpv'],
  ).run(input: input, output: output);
});
