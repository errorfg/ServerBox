"""Deduplicate the OHOS keyboard's text echo of a handled Enter key."""


def adapt_terminal(path, replace):
    replace(path, '  bool _sendingTextInput = false;', '''  bool _sendingTextInput = false;

  // A physical Enter is delivered twice on Flutter OH. The key event
  // sends CR, then the editing client inserts LF. Only consume that
  // second event. Real key repeats and IME actions remain independent.
  Stopwatch? _enterEcho;''')
    replace(path, '  void _onInsert(String text) {', r'''  void _onInsert(String text) {
    final echo = _enterEcho;
    _enterEcho = null;
    if (text == '\n' && echo != null && echo.elapsedMilliseconds < 100) return;''')
    replace(path, '    final handled = _sendTerminalKey(key) || _sendAltCharacter(event);',
            '''    final handled = _sendTerminalKey(key) || _sendAltCharacter(event);
    _enterEcho = handled && key == TerminalKey.enter && hasInputConnection
        ? (Stopwatch()..start())
        : null;''')
