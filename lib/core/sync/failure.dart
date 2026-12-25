import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:fl_lib/fl_lib.dart';
import 'package:server_box/core/extension/context/locale.dart';
import 'package:server_box/data/model/app/error.dart';
import 'package:server_box/data/store/schema.dart';
import 'package:server_box/data/store/sync_skills.dart';
import 'package:webdav_client_plus/webdav_client_plus.dart' show WebdavException;

final _httpStatusPrefix = RegExp(r'^[45]\d\d\b');

/// [e], a reason a sync stopped (`SyncIface.lastFailure`), in the user's
/// words; null for one this does not know, which is shown as it is.
String? syncFailureText(Object e) => switch (e) {
  MissingBuiltinSkillAssets() => l10n.localeName.startsWith('zh')
      ? '安装包缺少内置帮助文件。请覆盖安装修复版后重试同步，无需清除数据。'
      : 'Built-in help files are missing. Update the app in place and retry sync. Keep your local data.',
  WrongPasswordException() || SyncPasswordMismatch() => l10n.syncPasswordMismatch,
  SchemaTooNewException() || SyncLogTooNew() => l10n.syncRemoteTooNew,
  RemoteBackupPasswordMissing() => e.toString(),
  SyncPasswordMissing() => const RemoteBackupPasswordMissing().toString(),
  SyncError(kind: SyncEngineErrorKind.remote, :final detail) =>
    _httpStatusPrefix.hasMatch(detail) ? detail : l10n.syncUnreachable,
  SyncError(kind: SyncEngineErrorKind.signedOut) => libL10n.lkcNotSignedIn,
  SyncRefused(:final reason) => l10n.syncRefused(reason),
  WebdavException() => Webdav.formatError(e),
  LkcSyncError() => switch (e.exception) {
    final LkcException x => x.text(libL10n),
    _ => null,
  },
  LkcException() => e.text(libL10n),
  SocketException() || HttpException() || TimeoutException() => l10n.syncUnreachable,
  DioException(
    type: DioExceptionType.connectionError ||
        DioExceptionType.connectionTimeout ||
        DioExceptionType.sendTimeout ||
        DioExceptionType.receiveTimeout,
  ) =>
    l10n.syncUnreachable,
  _ => null,
};
