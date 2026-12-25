import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fl_lib/fl_lib.dart';

/// Bootstrap credentials belong to this installation. The server never gets
/// the backup password. The same password unlocks the workspace on a new device.
final class DatabaseAccount {
  DatabaseAccount(String url, this.token, {this.expectedWorkspace}) : origin = _validate(url.trim()) {
    if (token.isEmpty) {
      throw const FormatException('Enter the access password');
    }
  }

  final Uri origin;
  final String token;
  final String? expectedWorkspace;

  // Existing installations use a bearer value. Encode other passwords as
  // UTF-8 for HTTP, preserving spaces and non-ASCII characters exactly.
  String get authorization => RegExp(r'^[!-~]+$').hasMatch(token)
      ? 'Bearer $token'
      : 'Basic ${base64Encode(utf8.encode('serverbox:$token'))}';

  static Uri _validate(String url) {
    final value = Uri.tryParse(url);
    if (value == null ||
        value.host.isEmpty ||
        value.userInfo.isNotEmpty ||
        value.hasFragment ||
        value.hasQuery ||
        value.port < 1 ||
        value.port > 65535 ||
        (value.path.isNotEmpty && value.path != '/') ||
        !(value.scheme == 'https' || (value.scheme == 'http' && (value.host == '127.0.0.1' || value.host == '::1')))) {
      throw const FormatException('Enter an HTTPS origin without a path');
    }
    return Uri.parse(value.origin);
  }
}

/// Messages are safe to show. Never interpolate a URL, response or credential.
final class DatabaseSyncError implements Exception {
  const DatabaseSyncError(this.message);
  final String message;
  @override
  String toString() => message;
}

const _invalid = DatabaseSyncError('Invalid sync server response');

final class DatabaseRemote implements SyncKeyFile {
  DatabaseRemote(this.account);
  final DatabaseAccount account;
  final _client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  static final _idPattern = RegExp(r'^[0-9a-f]{32}$');
  static final recordPattern = RegExp(r'^[0-9a-f]{64}$');
  static const chunkSize = 512 * 1024;
  static const maxChunks = 128;
  String? _workspace;
  int _version = 0;
  int _head = 0;
  int get head => _head;
  String get workspace => _workspace!;
  @override
  String get id => 'serverbox-db-$workspace';

  void close() => _client.close(force: true);

  Future<Map<String, dynamic>> _request(String path, {String method = 'GET', Object? data, bool cas = false}) async {
    Future<Map<String, dynamic>> run() async {
      final uri = account.origin.resolve('/v1/$path');
      final req = await _client.openUrl(method, uri);
      req.followRedirects = false;
      req.headers.set(HttpHeaders.authorizationHeader, account.authorization);
      if (_workspace case final String db) req.headers.set('X-Workspace', db);
      if (_version > 0) req.headers.set('X-Key-Version', _version);
      if (data != null) {
        req.headers.contentType = data is String ? ContentType.text : ContentType.json;
        final bytes = utf8.encode(data is String ? data : jsonEncode(data));
        req.contentLength = bytes.length;
        req.add(bytes);
      }
      final response = await req.close();
      final bytes = BytesBuilder(copy: false);
      await for (final part in response) {
        if (bytes.length + part.length > 2 * 1024 * 1024) throw _invalid;
        bytes.add(part);
      }
      if (response.statusCode == 409 && cas) return const {'conflict': true};
      if (response.statusCode != 200) {
        throw DatabaseSyncError(switch (response.statusCode) {
          401 || 403 => 'Access denied. Check the access password.',
          409 => 'Database or key changed. Reconnect before continuing.',
          413 => 'Encrypted record exceeds server limits.',
          _ => 'Database sync HTTP ${response.statusCode}',
        });
      }
      final obj = jsonDecode(utf8.decode(bytes.takeBytes()));
      if (obj is! Map<String, dynamic>) throw _invalid;
      return obj;
    }

    try {
      return await run().timeout(const Duration(seconds: 35));
    } on FormatException {
      throw _invalid;
    } on TimeoutException {
      close();
      throw const DatabaseSyncError('Database timed out');
    } on IOException {
      throw const DatabaseSyncError('Check the database connection and TLS certificate');
    }
  }

  Future<void> connect({String? expected}) async {
    final meta = await _request('info');
    final db = meta['id'], seq = meta['seq'], version = meta['version'];
    if (meta['protocol'] != 1 ||
        db is! String ||
        !_idPattern.hasMatch(db) ||
        seq is! int ||
        seq < 0 ||
        version is! int ||
        version < 0) {
      throw _invalid;
    }
    if ((expected != null && db != expected) ||
        (account.expectedWorkspace != null && (account.expectedWorkspace != db || version == 0))) {
      throw const DatabaseSyncError('Database replaced. Review the destination and reconnect.');
    }
    _workspace = db;
    _head = seq;
    _version = version;
  }

  @override
  Future<bool> canCreate() async => _head == 0 && _version == 0;
  @override
  Future<({Uint8List body, String version})?> read() async {
    final m = await _request('key');
    final data = m['envelope'], v = m['version'];
    if (v is! int || v < 0) throw _invalid;
    if (data == null && v == 0 && _head == 0 && _version == 0) return null;
    if (data is! String || data.isEmpty || v < 1) throw _invalid;
    _version = v;
    return (body: base64Decode(data), version: '$v');
  }

  @override
  Future<String?> write(Uint8List body, {required String? ifVersion}) async {
    final result = await _request(
      'key',
      method: 'PUT',
      cas: true,
      data: {'expected': ifVersion == null ? 0 : int.parse(ifVersion), 'envelope': base64Encode(body)},
    );
    if (result['conflict'] == true) return null;
    final v = result['version'];
    if (v is! int || v <= 0) throw _invalid;
    _version = v;
    return '$v';
  }

  Future<Map<String, dynamic>> page(int since) => _request('pull?since=$since&through=$_head');
  Future<void> push(List<Map<String, Object>> rows) async {
    final r = await _request('push', method: 'POST', data: rows);
    if (r['written'] is! int || r['seq'] is! int) throw _invalid;
  }

  Future<void> putChunk(String blob, int part, String body) async {
    final r = await _request('chunks/$blob/$part', method: 'PUT', data: body);
    if (r['ok'] != true) throw _invalid;
  }

  Future<String> body(String value, int parts) async {
    if (parts == 0 && value.length <= 24576) return value;
    if (parts <= 0 || parts > maxChunks || !recordPattern.hasMatch(value)) throw _invalid;
    final result = StringBuffer();
    for (int i = 0; i < parts; i++) {
      final m = await _request('chunks/$value/$i');
      final s = m['data'];
      if (s is! String || s.isEmpty || s.length > chunkSize || (i + 1 < parts && s.length != chunkSize)) throw _invalid;
      result.write(s);
    }
    return result.toString();
  }
}
