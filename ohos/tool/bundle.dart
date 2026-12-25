// Installed only in the HAP staging tree, after cross-compilation. The OHOS
// Flutter tool passes Linux to package:code_assets, even for HarmonyOS.
import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';

void main(List<String> args) async {
  await build(args, (input, output) async {
    if (!input.config.buildCodeAssets) return;
    // Flutter widget tests run on the Mac. Never feed ARM64 ELF libraries
    // to its Mach-O bundler. Tests exercising Rust need a host build.
    if (input.config.code.targetOS == OS.macOS) return;
    final (library, asset) = switch (input.packageName) {
      'server_box' => ('sbm_ffi', 'src/rust/frb_generated.io.dart'),
      'fl_lib' => ('fl_lib_ffi', 'src/rust/frb_generated.io.dart'),
      'fl_pi_llm' => ('fl_pi_llm', 'src/rust/frb_generated.io.dart'),
      'fl_tty' => ('fl_tty', 'fl_tty'),
      'sqlite3' => ('sqlite3', 'src/ffi/libsqlite3.g.dart'),
      'rage' => ('rage_ffi', 'src/ffi.dart'),
      // Desktop window APIs and the optional Hive CRC accelerator.
      'cnativeapi' || 'hive_ce_flutter' => ('', ''),
      _ => throw UnsupportedError(input.packageName),
    };
    if (library.isEmpty) return;
    if (input.config.code.targetArchitecture != Architecture.arm64) {
      throw UnsupportedError('ServerBox for HarmonyOS requires arm64');
    }
    final libraries = {
      library: asset,
      if (input.packageName == 'server_box')
        'serverbox_tsnet': 'core/tailscale/bindings.dart',
    };
    for (final MapEntry(key: name, value: id) in libraries.entries) {
      final file = input.packageRoot.resolve('hook/lib$name.so');
      if (!File.fromUri(file).existsSync()) throw StateError('Missing $file');
      output.dependencies.add(file);
      output.assets.code.add(
        CodeAsset(
          package: input.packageName,
          name: id,
          linkMode: DynamicLoadingBundled(),
          file: file,
        ),
      );
    }
  });
}
