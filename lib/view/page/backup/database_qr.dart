part of '../backup.dart';

bool get _qrZh => l10n.localeName.startsWith('zh');

Future<void> _activateDatabase(DatabaseAccount account, Map<SyncCategory, bool> groups) async {
  if (bakSync.running.value || fileLog.running.value || lkcLog.running.value) {
    throw DatabaseSyncError(_qrZh ? '原渠道正在同步，请稍后再试。' : 'Wait for the current channel to finish syncing.');
  }
  await databaseSync.connect(account, groups: groups);
  await SyncCoordinator.activate(SyncDestination.database);
  await DatabaseDraft.clear();
}

extension _DatabaseCodes on _BackupPageState {
  String _syncQrLabel(SyncDestination dest) {
    if (dest == SyncDestination.database) return _qrZh ? '给新设备扫码' : 'Show sync QR code';
    if (isMobile) return _qrZh ? '扫码配置同步' : 'Scan sync QR code';
    return _qrZh ? '从二维码图片配置同步' : 'Import sync QR image';
  }

  Widget _syncQrRow(SyncDestination dest) {
    final share = dest == SyncDestination.database;
    return ListTile(
      leading: Icon(share ? Icons.qr_code_rounded : Icons.qr_code_scanner_rounded),
      title: Text(_syncQrLabel(dest)),
      trailing: !share && isMobile
          ? IconButton(
              icon: const Icon(Icons.photo_library_outlined),
              tooltip: _qrZh ? '从图片读取' : 'Read from image',
              onPressed: () => _openSyncQr(image: true),
            )
          : const Icon(Icons.keyboard_arrow_right),
      onTap: () => _openSyncQr(share: share, image: !isMobile),
    );
  }

  Future<void> _openSyncQr({bool share = false, bool image = false}) async {
    if (_selectingDest) return;
    _selectingDest = true;
    try {
      if (!await AppAuth.confirm() || !mounted) return;
      String? text;
      if (!share) {
        if (image) {
          final file = await Pfs.pickFile();
          if (file == null) return;
          if ((await file.length() ?? 0) > 16 * 1024 * 1024) throw const FormatException();
          text = await DatabaseQr.fromImage(await file.readAsBytes());
        } else {
          text = await scanServerCode(context, qrOnly: true);
          if (text == null) return;
        }
        if (text == null || !DatabaseQr.recognizes(text)) throw const FormatException();
      }
      if (!mounted) return;
      await Navigator.of(
        context,
        rootNavigator: true,
      ).push<void>(AppPageRoute<void>(builder: (_) => _DatabaseQrPage(incoming: text)));
      if (!share && mounted) _reloadBakPwd();
    } catch (_) {
      if (mounted) Toast.error(_qrZh ? '未识别到 ServerBox 同步二维码' : 'Could not read a ServerBox sync QR code');
    } finally {
      _selectingDest = false;
    }
  }
}

/// A scanned code stays in memory until the user confirms the destination.
/// The regular connection editor and its draft never receive scanned secrets.
class _DatabaseQrPage extends StatefulWidget {
  const _DatabaseQrPage({this.incoming});
  final String? incoming;

  @override
  State<_DatabaseQrPage> createState() => _DatabaseQrPageState();
}

class _DatabaseQrPageState extends State<_DatabaseQrPage> {
  final password = TextEditingController();
  final groups = {for (final c in SyncCategory.values) c: DatabaseSync.scope(c).get()};
  late final AppLifecycleListener lifecycle;
  DatabaseAccount? account;
  String? code;
  String? error;
  bool initial = true;
  bool busy = false;
  bool needsPassword = false;
  bool covered = false;
  bool get sharing => widget.incoming == null;

  @override
  void initState() {
    super.initState();
    lifecycle = AppLifecycleListener(
      onInactive: () {
        if (sharing && mounted) setState(() => covered = true);
      },
    );
    unawaited(prepare());
  }

  @override
  void dispose() {
    lifecycle.dispose();
    password.dispose();
    super.dispose();
  }

  Future<void> prepare() async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final existing = await SecureStoreProps.bakPwd.read();
      if (!mounted) return;
      needsPassword = existing == null || existing.isEmpty;
      if (sharing) {
        if (needsPassword) throw const SyncPasswordMissing();
        final active = await databaseSync.accountForSharing();
        code = await DatabaseQr.encode(active, existing!);
        account = active;
      } else {
        if (needsPassword && password.text.isEmpty) return;
        account = await DatabaseQr.decode(widget.incoming!, needsPassword ? password.text : existing!);
        if (mounted) FocusScope.of(context).unfocus();
      }
    } on WrongPasswordException {
      error = needsPassword
          ? (_qrZh ? '无法解开二维码，请核对备份密码。' : 'Check the backup password and try again.')
          : (_qrZh ? '本机备份密码无法解开此码，请在同步设置中核对。' : 'Check the saved backup password in Sync settings.');
    } on DatabaseQrTooLarge {
      error = _qrZh ? '连接信息超出单张二维码的容量，请手动配置。' : 'This connection is too large for a single QR code.';
    } catch (_) {
      error = sharing
          ? (_qrZh ? '请确认此设备已成功同步并设置了备份密码。' : 'Set a backup password and sync this device first.')
          : (_qrZh ? '无法读取此同步二维码，请在原设备重新生成。' : 'Cannot read this code. Generate a new one.');
    } finally {
      if (mounted) {
        setState(() {
          initial = false;
          busy = false;
        });
      }
    }
  }

  Future<void> connect() async {
    if (busy || account == null) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      if (needsPassword) {
        final existing = await SecureStoreProps.bakPwd.read();
        if (existing != null && existing.isNotEmpty && existing != password.text) {
          throw const SyncPasswordMismatch('database');
        }
        await SecureStoreProps.bakPwd.write(password.text);
        needsPassword = false;
        password.clear();
      }
      await _activateDatabase(account!, groups);
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      error =
          syncFailureText(e) ??
          (e is DatabaseSyncError
              ? e.message
              : (_qrZh ? '同步失败，请检查网络后重试。' : 'Sync failed. Check the network and retry.'));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> reveal() async {
    if (await AppAuth.confirm() && mounted) setState(() => covered = false);
  }

  @override
  Widget build(BuildContext context) {
    final zh = _qrZh;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final current = SyncDestination.current;
    return PopScope(
      canPop: !busy,
      child: Scaffold(
        appBar: AppBar(title: Text(sharing ? (zh ? '添加新设备' : 'Add a device') : (zh ? '扫码配置同步' : 'Set up sync'))),
        body: SafeArea(
          child: initial
              ? const Center(child: CircularProgressIndicator())
              : SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(24, 16, 24, 32),
                  keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 420),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (sharing && code != null) ...[
                            Text(
                              zh
                                  ? '在新设备上打开「设置 → 备份 → 同步」，选择「扫码配置同步」。'
                                  : 'On your new device, open Settings → Backup → Sync and choose Scan sync QR code.',
                              style: theme.textTheme.bodyLarge,
                            ),
                            const SizedBox(height: 22),
                            Center(
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(maxWidth: 340),
                                child: covered
                                    ? AspectRatio(
                                        aspectRatio: 1,
                                        child: Center(
                                          child: OutlinedButton(
                                            onPressed: reveal,
                                            child: Text(zh ? '重新显示二维码' : 'Reveal QR code'),
                                          ),
                                        ),
                                      )
                                    : ExcludeSemantics(child: QrView(data: code!)),
                              ),
                            ),
                            const SizedBox(height: 18),
                            Text(
                              account!.origin.origin,
                              textAlign: TextAlign.center,
                              style: theme.textTheme.titleSmall,
                            ),
                            const SizedBox(height: 12),
                            Text(
                              zh
                                  ? '二维码由备份密码加密。只给自己的设备扫描，照片也能用于配置。'
                                  : 'Protected with your backup password. Keep the code and any screenshots private.',
                              textAlign: TextAlign.center,
                              style: theme.textTheme.bodyMedium?.copyWith(color: colors.onSurfaceVariant),
                            ),
                          ] else if (!sharing && account == null && needsPassword) ...[
                            Text(zh ? '输入原设备的备份密码' : 'Enter your backup password', style: theme.textTheme.titleLarge),
                            const SizedBox(height: 10),
                            Text(
                              zh
                                  ? '在这台设备上解开二维码后，先核对同步地址。'
                                  : 'Unlock the code on this device and review the destination.',
                            ),
                            const SizedBox(height: 20),
                            TextField(
                              controller: password,
                              enabled: !busy,
                              obscureText: true,
                              autocorrect: false,
                              enableSuggestions: false,
                              enableIMEPersonalizedLearning: false,
                              autofillHints: const [AutofillHints.password],
                              decoration: InputDecoration(
                                labelText: l10n.backupPassword,
                                border: const OutlineInputBorder(),
                              ),
                              onChanged: (_) => setState(() => error = null),
                              onSubmitted: (_) {
                                if (password.text.isNotEmpty) unawaited(prepare());
                              },
                            ),
                            const SizedBox(height: 16),
                            FilledButton(
                              onPressed: busy || password.text.isEmpty ? null : prepare,
                              child: Text(zh ? '继续' : 'Continue'),
                            ),
                          ] else if (!sharing && account != null) ...[
                            Icon(Icons.dns_outlined, color: colors.primary, size: 42),
                            const SizedBox(height: 16),
                            Text(
                              zh ? '确认同步地址' : 'Confirm sync destination',
                              textAlign: TextAlign.center,
                              style: theme.textTheme.titleLarge,
                            ),
                            const SizedBox(height: 12),
                            Text(
                              account!.origin.origin,
                              textAlign: TextAlign.center,
                              style: theme.textTheme.titleMedium,
                              textDirection: TextDirection.ltr,
                            ),
                            const SizedBox(height: 20),
                            Text(
                              zh ? '将合并本机和数据库的服务器、SSH 密钥及路由。请只连接你认识的服务。' : 'Servers, SSH keys and routes will merge with this database. Only connect to a service you recognize.',
                            ),
                            if (current != SyncDestination.off && current != SyncDestination.database) ...[
                              const SizedBox(height: 12),
                              Text(l10n.syncSwitchBody(current.name)),
                            ],
                            const SizedBox(height: 16),
                            _DatabaseCategories(
                              groups: groups,
                              busy: busy,
                              onChanged: (c, value) => setState(() => groups[c] = value),
                            ),
                            const SizedBox(height: 20),
                            FilledButton(
                              onPressed: busy ? null : connect,
                              child: Text(zh ? '启用并同步' : 'Enable and sync'),
                            ),
                          ],
                          if (busy) const Padding(padding: EdgeInsets.only(top: 16), child: LinearProgressIndicator()),
                          if (error != null)
                            Padding(
                              padding: const EdgeInsets.only(top: 12),
                              child: Semantics(
                                liveRegion: true,
                                child: Text(error!, style: TextStyle(color: colors.error)),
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
