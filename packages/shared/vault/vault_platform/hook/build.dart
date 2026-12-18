import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';
import 'package:native_toolchain_c/native_toolchain_c.dart';

Future<void> main(List<String> args) => build(args, (input, output) async {
  if (!input.config.buildCodeAssets) return;
  if (input.config.code.targetOS == OS.windows) {
    await CBuilder.library(
      name: 'guidecast_credentials',
      assetName: 'src/windows_records.dart',
      sources: ['src/windows_credentials.c'],
      libraries: ['advapi32', 'crypt32'],
    ).run(input: input, output: output);
    return;
  }
  if (input.config.code.targetOS != OS.macOS) return;
  await CBuilder.library(
    name: 'guidecast_keychain',
    assetName: 'vault_platform.dart',
    sources: ['src/keychain.m'],
    frameworks: ['Foundation', 'Security'],
    flags: ['-fobjc-arc'],
    language: Language.objectiveC,
  ).run(input: input, output: output);
});
