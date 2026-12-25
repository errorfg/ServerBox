// Run against the staged OHOS xterm_plus, never the upstream package.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:xterm_plus/src/ui/custom_text_edit.dart' show CustomTextEdit;
import 'package:xterm_plus/xterm_plus.dart';

void main() {
  testWidgets('OHOS delivers a key and an editing update for one Enter', (
    tester,
  ) async {
    final output = <String>[];
    final terminal = Terminal(platform: TerminalTargetPlatform.android)
      ..onOutput = output.add;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TerminalView(terminal, autofocus: true, deleteDetection: true),
        ),
      ),
    );
    await tester.pump();
    final editor = tester.allWidgets.whereType<CustomTextEdit>().single;

    // Replay the two input paths observed on device. No general throttling:
    // each press reaches the remote terminal, including a quick second one.
    for (var i = 0; i < 2; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      editor.onInsert('\n');
    }
    expect(output, ['\r', '\r']);
    editor.onAction(TextInputAction.done);
    editor.onInsert('\n');
    expect(output, ['\r', '\r', '\r', '\n']);
  });
}
