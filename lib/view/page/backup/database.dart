part of '../backup.dart';

String get _databaseLabel => l10n.localeName.startsWith('zh') ? '数据库同步' : 'Database sync';

Future<bool> _configureDatabase(BuildContext context) async {
  return await Navigator.of(
        context,
        rootNavigator: true,
      ).push<bool>(AppPageRoute<bool>(builder: (_) => const _DatabaseSetup())) ??
      false;
}

class _DatabaseSetup extends StatefulWidget {
  const _DatabaseSetup();

  @override
  State<_DatabaseSetup> createState() => _DatabaseSetupState();
}

class _DatabaseSetupState extends State<_DatabaseSetup> {
  final url = TextEditingController();
  final password = TextEditingController();
  final scroll = ScrollController();
  final groups = <SyncCategory, bool>{};
  late final AppLifecycleListener lifecycle;
  Timer? timer;
  String? boundHost;
  String? note;
  bool busy = false, ready = false, failed = false, saved = false, dirty = false, saveFailed = false;
  int revision = 0;

  bool get zh => Localizations.localeOf(context).languageCode == 'zh';

  @override
  void initState() {
    super.initState();
    lifecycle = AppLifecycleListener(onInactive: flush);
    unawaited(load());
  }

  Future<void> load() async {
    try {
      final initial = await DatabaseDraft.load();
      if (!mounted) return;
      url.text = initial.url;
      password.text = initial.password;
      boundHost = password.text.isEmpty ? null : url.text.trim();
      groups.addAll(initial.groups);
      setState(() {
        ready = true;
        saved = initial.saved;
        saveFailed = false;
      });
    } catch (_) {
      if (mounted) setState(() => saveFailed = true);
    }
  }

  void flush() {
    timer?.cancel();
    if (dirty) unawaited(persist());
  }

  void changed({bool address = false}) {
    if (address && boundHost != null && boundHost != url.text.trim()) {
      password.clear();
      boundHost = null;
    }
    if (!address && password.text.isNotEmpty && url.text.trim().isNotEmpty) boundHost = url.text.trim();
    setState(() {
      revision++;
      dirty = true;
      failed = false;
      saved = false;
      saveFailed = false;
      note = null;
    });
    timer?.cancel();
    timer = Timer(const Duration(milliseconds: 300), flush);
  }

  Future<bool> persist() async {
    timer?.cancel();
    final edit = revision;
    try {
      await DatabaseDraft(url.text, password.text, groups).save();
      if (mounted && revision == edit) {
        setState(() {
          dirty = false;
          saved = true;
          saveFailed = false;
        });
      }
      return true;
    } catch (_) {
      if (mounted) setState(() => saveFailed = true);
      return false;
    }
  }

  Future<void> saveAndClose() async {
    setState(() => busy = true);
    final ok = await persist();
    if (!mounted) return;
    setState(() => busy = false);
    if (ok) Navigator.of(context).pop(false);
  }

  @override
  void dispose() {
    lifecycle.dispose();
    timer?.cancel();
    if (dirty) unawaited(DatabaseDraft(url.text, password.text, groups).save().catchError((Object _) {}));
    url.dispose();
    password.dispose();
    scroll.dispose();
    super.dispose();
  }

  Future<void> check(bool activate) async {
    if (busy) return;
    FocusScope.of(context).unfocus();
    setState(() {
      busy = true;
      failed = false;
      note = null;
    });
    try {
      if (!await persist()) return;
      if (password.text.isEmpty) throw DatabaseSyncError(zh ? '请输入访问密码' : 'Enter the access password');
      final account = DatabaseAccount(url.text, password.text);
      if (activate) {
        await _activateDatabase(account, groups);
        if (mounted) Navigator.of(context).pop(true);
        return;
      }
      final db = DatabaseRemote(account);
      try {
        await db.connect();
        if (mounted) note = zh ? '连接成功' : 'Connected';
      } finally {
        db.close();
      }
    } catch (e) {
      if (!mounted) return;
      failed = true;
      note = e is FormatException
          ? (zh ? '请输入不带路径的 HTTPS 服务地址' : 'Enter the HTTPS origin without a path')
          : syncFailureText(e) ??
                (e is DatabaseSyncError
                    ? e.message
                    : (zh ? '无法同步，请检查连接和备份密码' : 'Check your connection and backup password'));
    } finally {
      if (mounted) {
        setState(() => busy = false);
        if (note != null && scroll.hasClients) scroll.jumpTo(0);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final enabled = ready && !busy;
    final current = SyncDestination.current == SyncDestination.database;
    return PopScope(
      canPop: !busy,
      child: Scaffold(
        appBar: AppBar(
          title: Text(_databaseLabel),
          actions: [
            TextButton(onPressed: enabled ? saveAndClose : null, child: Text(zh ? '保存' : 'Save')),
            const SizedBox(width: 8),
          ],
        ),
        body: SafeArea(
          child: !ready
              ? Center(
                  child: saveFailed
                      ? TextButton(
                          onPressed: load,
                          child: Text(zh ? '无法读取本机凭据，点此重试' : 'Cannot read local credentials. Retry'),
                        )
                      : const CircularProgressIndicator(),
                )
              : SingleChildScrollView(
                  controller: scroll,
                  keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 36),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 560),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (saveFailed)
                            Text(
                              zh ? '未能保存到本机，请重试。' : 'Could not save on this device. Retry.',
                              style: TextStyle(color: colors.error),
                            ),
                          Text(zh ? '连接设置' : 'Connection', style: theme.textTheme.titleMedium),
                          const SizedBox(height: 12),
                          AutofillGroup(
                            child: Column(
                              children: [
                                TextField(
                                  controller: url,
                                  onChanged: (_) => changed(address: true),
                                  textInputAction: TextInputAction.next,
                                  enabled: enabled,
                                  autocorrect: false,
                                  enableSuggestions: false,
                                  keyboardType: TextInputType.url,
                                  decoration: InputDecoration(
                                    labelText: zh ? '服务地址' : 'Service URL',
                                    hintText: 'https://sync.example.com',
                                    prefixIcon: const Icon(Icons.dns_outlined),
                                    border: const OutlineInputBorder(),
                                  ),
                                ),
                                const SizedBox(height: 16),
                                _SyncPasswordField(
                                  controller: password,
                                  label: zh ? '访问密码' : 'Access password',
                                  enabled: enabled,
                                  onChanged: (_) => changed(),
                                  onSubmitted: (_) => check(false),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 4),
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  dirty
                                      ? (zh ? '正在保存…' : 'Saving…')
                                      : saved
                                      ? (zh ? '草稿已保存在本机' : 'Draft saved on this device')
                                      : current
                                      ? (zh ? '正在使用已保存的配置' : 'Using saved settings')
                                      : (zh ? '填写后自动保存到本机' : 'Saved locally as you type'),
                                  style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant),
                                ),
                              ),
                              TextButton(
                                onPressed: enabled ? () => check(false) : null,
                                child: Text(zh ? '测试连接' : 'Test connection'),
                              ),
                            ],
                          ),
                          if (busy) const LinearProgressIndicator(),
                          if (note != null)
                            Semantics(
                              liveRegion: true,
                              child: Text(note!, style: TextStyle(color: failed ? colors.error : colors.primary)),
                            ),
                          const SizedBox(height: 14),
                          _DatabaseCategories(
                            groups: groups,
                            busy: busy,
                            onChanged: (c, v) {
                              groups[c] = v;
                              changed();
                            },
                          ),
                          const SizedBox(height: 16),
                          Text(
                            zh ? '首次同步会合并服务器、SSH 密钥和路由。各设备需使用同一个备份密码。' : 'The first sync merges servers, SSH keys and routes. Use the same backup password on each device.',
                            style: theme.textTheme.bodySmall,
                          ),
                          const SizedBox(height: 16),
                          FilledButton(
                            onPressed: enabled ? () => check(true) : null,
                            style: FilledButton.styleFrom(minimumSize: const Size(0, 48)),
                            child: Text(
                              current ? (zh ? '应用并同步' : 'Apply and sync') : (zh ? '启用并同步' : 'Enable and sync'),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
        ),
      ),
    );
  }
}

class _DatabaseCategories extends StatelessWidget {
  const _DatabaseCategories({required this.groups, required this.busy, required this.onChanged});
  final Map<SyncCategory, bool> groups;
  final bool busy;
  final void Function(SyncCategory, bool) onChanged;
  bool get zh => _qrZh;
  String label(SyncCategory c) => switch (c) {
    SyncCategory.settings => zh ? '配色、主题、图标和集中监控地址' : 'Settings, themes, icons and hub address',
    SyncCategory.files => zh ? '字体、背景图和技能' : 'Fonts, backgrounds and skills',
    SyncCategory.secrets => zh ? '监控、sudo、WebDAV 和 API 凭据' : 'Hub, sudo, WebDAV and API credentials',
    SyncCategory.ai => zh ? 'AI 设置和记忆' : 'AI settings and memory',
    SyncCategory.passphrases => l10n.keyPassphrases,
    SyncCategory.plugins => zh ? '插件设置和布局' : 'Plugin preferences and layout',
  };

  @override
  Widget build(BuildContext context) {
    final visible = SyncCategory.values
        .where((c) => c != SyncCategory.passphrases || Stores.setting.rememberKeyPassphrase.fetch())
        .toList();
    return Card(
      margin: EdgeInsets.zero,
      child: ExpansionTile(
        title: Text(zh ? '同步内容' : 'Sync categories'),
        subtitle: Text(
          zh
              ? '已选 ${visible.where((c) => groups[c]!).length} 项'
              : '${visible.where((c) => groups[c]!).length} selected',
        ),
        children: [
          for (final c in visible)
            SwitchListTile(title: Text(label(c)), value: groups[c]!, onChanged: busy ? null : (v) => onChanged(c, v)),
        ],
      ),
    );
  }
}

class _SyncPasswordField extends StatefulWidget {
  const _SyncPasswordField({
    required this.controller,
    required this.label,
    required this.enabled,
    required this.onChanged,
    required this.onSubmitted,
  });

  final TextEditingController controller;
  final String label;
  final bool enabled;
  final ValueChanged<String> onChanged;
  final ValueChanged<String> onSubmitted;

  @override
  State<_SyncPasswordField> createState() => _SyncPasswordFieldState();
}

class _SyncPasswordFieldState extends State<_SyncPasswordField> {
  bool visible = false;
  late final AppLifecycleListener lifecycle;

  @override
  void initState() {
    super.initState();
    lifecycle = AppLifecycleListener(onInactive: () {
      if (visible) setState(() => visible = false);
    });
  }

  @override
  void dispose() {
    lifecycle.dispose();
    super.dispose();
  }

  Future<void> toggle() async {
    if (!visible && widget.controller.text.isNotEmpty && !await AppAuth.confirm()) return;
    if (mounted && widget.enabled) setState(() => visible = !visible);
  }

  @override
  Widget build(BuildContext context) {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    return TextField(
      controller: widget.controller,
      enabled: widget.enabled,
      onChanged: widget.onChanged,
      onSubmitted: widget.onSubmitted,
      autofillHints: const [AutofillHints.password],
      autocorrect: false,
      obscureText: !visible,
      enableSuggestions: false,
      enableIMEPersonalizedLearning: false,
      decoration: InputDecoration(
        labelText: widget.label,
        prefixIcon: const Icon(Icons.lock_outline),
        border: const OutlineInputBorder(),
        suffixIcon: IconButton(
          tooltip: visible ? (zh ? '隐藏密码' : 'Hide password') : (zh ? '显示密码' : 'Show password'),
          onPressed: widget.enabled ? toggle : null,
          icon: Icon(visible ? Icons.visibility_off : Icons.visibility),
        ),
      ),
    );
  }
}
