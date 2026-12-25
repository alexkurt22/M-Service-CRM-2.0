import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart' show debugPrint, kIsWeb;
import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';

class MediaUploadResult {
  final String fileId;
  final String fileName;
  final String mimeType;
  final int fileSize;
  final String? imageUrl;
  final String? thumbUrl;

  const MediaUploadResult({
    required this.fileId,
    required this.fileName,
    required this.mimeType,
    required this.fileSize,
    this.imageUrl,
    this.thumbUrl,
  });

  bool get isImage => mimeType.toLowerCase().startsWith('image/');
}

class MediaSizeLimitException implements Exception {
  final int actualBytes;
  final int maxBytes;

  MediaSizeLimitException(this.actualBytes, this.maxBytes);

  @override
  String toString() =>
      'Файл слишком большой (${MediaService.formatFileSize(actualBytes)}). Максимальный размер — ${MediaService.formatFileSize(maxBytes)}.';
}

/// Единый сервис загрузки, кэширования и открытия медиафайлов через Google Drive
/// (работает без VPN через firestore.googleapis.com, lh3.googleusercontent.com и www.googleapis.com).
class MediaService {
  MediaService._();

  static const int maxFileSizeBytes = 15 * 1024 * 1024; // 15 МБ
  static const int _inlineLimitBytes = 450 * 1024; // 450 КБ (~600 КБ base64)
  static const int _chunkSizeBytes = 450 * 1024;

  static String? _cachedDriveApiKey;
  static DateTime? _cachedKeyFetchedAt;
  static final Map<String, Future<File?>> _inFlightImages = {};
  static final Map<String, Future<File>> _inFlightDocs = {};

  static String formatFileSize(int bytes) {
    if (bytes < 1024) return '$bytes Б';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} КБ';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} МБ';
  }

  static String extractFileName(String path) {
    final normalized = path.replaceAll('\\', '/');
    final parts = normalized.split('/');
    final name = parts.isNotEmpty ? parts.last.trim() : '';
    return name.isNotEmpty ? name : 'file_${DateTime.now().millisecondsSinceEpoch}';
  }

  static String sanitizeFileName(String fileName) {
    final cleaned = fileName.replaceAll(RegExp(r'[/\\:*?"<>|]+'), '_').trim();
    if (cleaned.isEmpty) return 'file_${DateTime.now().millisecondsSinceEpoch}';
    return cleaned.length > 120 ? cleaned.substring(cleaned.length - 120) : cleaned;
  }

  static String guessMimeType(String fileName) {
    final lower = fileName.toLowerCase();
    if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) return 'image/jpeg';
    if (lower.endsWith('.png')) return 'image/png';
    if (lower.endsWith('.webp')) return 'image/webp';
    if (lower.endsWith('.gif')) return 'image/gif';
    if (lower.endsWith('.bmp')) return 'image/bmp';
    if (lower.endsWith('.heic')) return 'image/heic';
    if (lower.endsWith('.pdf')) return 'application/pdf';
    if (lower.endsWith('.doc')) return 'application/msword';
    if (lower.endsWith('.docx')) {
      return 'application/vnd.openxmlformats-officedocument.wordprocessingml.document';
    }
    if (lower.endsWith('.xls')) return 'application/vnd.ms-excel';
    if (lower.endsWith('.xlsx')) {
      return 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
    }
    if (lower.endsWith('.ppt')) return 'application/vnd.ms-powerpoint';
    if (lower.endsWith('.pptx')) {
      return 'application/vnd.openxmlformats-officedocument.presentationml.presentation';
    }
    if (lower.endsWith('.txt')) return 'text/plain';
    if (lower.endsWith('.csv')) return 'text/csv';
    if (lower.endsWith('.zip')) return 'application/zip';
    if (lower.endsWith('.rar')) return 'application/vnd.rar';
    if (lower.endsWith('.7z')) return 'application/x-7z-compressed';
    return 'application/octet-stream';
  }

  static bool isImageMimeOrName(String? mimeType, String? fileName) {
    if (mimeType != null && mimeType.toLowerCase().startsWith('image/')) {
      return true;
    }
    if (fileName != null) {
      return guessMimeType(fileName).startsWith('image/');
    }
    return false;
  }

  /// Проверяет размер файла ДО начала загрузки (лимит 15 МБ).
  static Future<int> validateFileSize(File file) async {
    final length = await file.length();
    if (length <= 0) {
      throw Exception('Выбран пустой файл');
    }
    if (length > maxFileSizeBytes) {
      throw MediaSizeLimitException(length, maxFileSizeBytes);
    }
    return length;
  }

  /// Загружает файл на Google Drive через Render-воркер (Firestore media_uploads).
  /// Если указан [targetDocPath], воркер сам допишет drive_file_id / image_url / thumb_url
  /// в целевой документ Firestore.
  static Future<MediaUploadResult?> uploadFileToDrive({
    required File file,
    required String folder,
    String? customFileName,
    String? targetDocPath,
    bool waitForResult = true,
    void Function(double progress)? onProgress,
  }) async {
    final fileSize = await validateFileSize(file);
    final fileName = sanitizeFileName(customFileName ?? extractFileName(file.path));
    final mimeType = guessMimeType(fileName);

    final Uint8List bytes = await file.readAsBytes();
    if (bytes.length > maxFileSizeBytes) {
      throw MediaSizeLimitException(bytes.length, maxFileSizeBytes);
    }

    final uploadRef = FirebaseFirestore.instance.collection('media_uploads').doc();

    if (bytes.length <= _inlineLimitBytes) {
      onProgress?.call(0.3);
      await uploadRef.set({
        'status': 'ready',
        'folder': folder,
        'file_name': fileName,
        'mime_type': mimeType,
        'file_size': fileSize,
        'chunks_count': 0,
        'inline_base64': base64Encode(bytes),
        if (targetDocPath != null && targetDocPath.isNotEmpty)
          'target_doc_path': targetDocPath,
        'created_at': FieldValue.serverTimestamp(),
      });
      onProgress?.call(0.7);
    } else {
      final int totalChunks = (bytes.length / _chunkSizeBytes).ceil();
      await uploadRef.set({
        'status': 'uploading',
        'folder': folder,
        'file_name': fileName,
        'mime_type': mimeType,
        'file_size': fileSize,
        'chunks_count': totalChunks,
        if (targetDocPath != null && targetDocPath.isNotEmpty)
          'target_doc_path': targetDocPath,
        'created_at': FieldValue.serverTimestamp(),
      });

      for (int i = 0; i < totalChunks; i++) {
        final start = i * _chunkSizeBytes;
        final end = (start + _chunkSizeBytes > bytes.length)
            ? bytes.length
            : start + _chunkSizeBytes;
        final chunkBytes = bytes.sublist(start, end);
        final chunkId = i.toString().padLeft(4, '0');
        await uploadRef.collection('chunks').doc(chunkId).set({
          'index': i,
          'data': base64Encode(chunkBytes),
        });
        onProgress?.call(0.1 + 0.65 * ((i + 1) / totalChunks));
      }

      await uploadRef.update({'status': 'ready'});
      onProgress?.call(0.8);
    }

    if (!waitForResult) return null;

    final timeoutDuration =
        bytes.length > 2 * 1024 * 1024 ? const Duration(seconds: 120) : const Duration(seconds: 60);

    final doneSnap = await uploadRef
        .snapshots()
        .firstWhere((snap) {
          final status = snap.data()?['status']?.toString();
          return status == 'done' || status == 'error';
        })
        .timeout(timeoutDuration);

    final data = doneSnap.data() ?? {};
    if (data['status'] == 'error') {
      throw Exception(data['error']?.toString() ?? 'Ошибка загрузки файла на сервер');
    }

    final fileId = (data['drive_file_id'] ?? '').toString();
    if (fileId.isEmpty) {
      throw Exception('Сервер не вернул ID файла Google Drive');
    }

    onProgress?.call(1.0);
    return MediaUploadResult(
      fileId: fileId,
      fileName: (data['file_name'] ?? fileName).toString(),
      mimeType: (data['mime_type'] ?? mimeType).toString(),
      fileSize: (data['file_size'] as num?)?.toInt() ?? fileSize,
      imageUrl: data['image_url']?.toString(),
      thumbUrl: data['thumb_url']?.toString(),
    );
  }

  /// Читает ограниченный API-ключ для чтения публичных файлов Google Drive
  /// из Firestore: settings/media_storage -> drive_api_key.
  static Future<String?> getDriveApiKey({bool forceRefresh = false}) async {
    final now = DateTime.now();
    if (!forceRefresh &&
        _cachedDriveApiKey != null &&
        _cachedDriveApiKey!.isNotEmpty &&
        _cachedKeyFetchedAt != null &&
        now.difference(_cachedKeyFetchedAt!).inMinutes < 30) {
      return _cachedDriveApiKey;
    }

    try {
      final doc = await FirebaseFirestore.instance
          .collection('settings')
          .doc('media_storage')
          .get();
      final key = (doc.data()?['drive_api_key'] ?? '').toString().trim();
      if (key.isNotEmpty) {
        _cachedDriveApiKey = key;
        _cachedKeyFetchedAt = now;
        return key;
      }
    } catch (e) {
      debugPrint('Не удалось прочитать settings/media_storage: $e');
    }
    return _cachedDriveApiKey;
  }

  static Future<Directory> _getCacheSubdir(String folderName) async {
    final tempDir = await getTemporaryDirectory();
    final dir = Directory('${tempDir.path}${Platform.pathSeparator}$folderName');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  static Future<Uint8List?> _downloadBytes(String url, {Duration timeout = const Duration(seconds: 20)}) async {
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final request = await client.getUrl(Uri.parse(url)).timeout(timeout);
      request.followRedirects = true;
      request.maxRedirects = 5;
      final response = await request.close().timeout(timeout);
      if (response.statusCode != 200) {
        await response.drain<void>();
        return null;
      }
      final contentType = response.headers.contentType?.mimeType.toLowerCase() ?? '';
      if (contentType.contains('text/html')) {
        await response.drain<void>();
        return null;
      }
      final builder = BytesBuilder(copy: false);
      await for (final chunk in response.timeout(timeout)) {
        builder.add(chunk);
      }
      final bytes = builder.takeBytes();
      return bytes.isNotEmpty ? bytes : null;
    } catch (e) {
      debugPrint('Ошибка скачивания $url: $e');
      return null;
    } finally {
      client.close(force: true);
    }
  }

  /// Возвращает локально кэшированный файл картинки с Google Drive.
  /// Сначала пробует быстрый lh3.googleusercontent.com, при сбое — запасной www.googleapis.com.
  static Future<File?> getCachedImageFile(
    String fileId, {
    bool thumbnail = true,
  }) async {
    if (kIsWeb || fileId.isEmpty) return null;

    final sizeTag = thumbnail ? 'w400' : 'w1600';
    final cacheKey = '${fileId}_$sizeTag';

    final cacheDir = await _getCacheSubdir('mservice_media_cache');
    final targetFile = File('${cacheDir.path}${Platform.pathSeparator}$cacheKey.img');
    if (await targetFile.exists() && await targetFile.length() > 0) {
      return targetFile;
    }

    if (_inFlightImages.containsKey(cacheKey)) {
      return _inFlightImages[cacheKey];
    }

    final future = _fetchAndCacheImage(fileId, sizeTag, targetFile);
    _inFlightImages[cacheKey] = future;
    try {
      return await future;
    } finally {
      _inFlightImages.remove(cacheKey);
    }
  }

  static Future<File?> _fetchAndCacheImage(
    String fileId,
    String sizeTag,
    File targetFile,
  ) async {
    // 1. Основной быстрый канал (с ресайзом превью на стороне Google)
    final lh3Url = 'https://lh3.googleusercontent.com/d/$fileId=$sizeTag';
    Uint8List? bytes = await _downloadBytes(lh3Url);

    // 2. Запасной официальный канал Google Drive API v3 (www.googleapis.com)
    if (bytes == null) {
      final apiKey = await getDriveApiKey();
      if (apiKey != null && apiKey.isNotEmpty) {
        final apiUrl =
            'https://www.googleapis.com/drive/v3/files/${Uri.encodeComponent(fileId)}?alt=media&key=${Uri.encodeComponent(apiKey)}';
        bytes = await _downloadBytes(apiUrl, timeout: const Duration(seconds: 30));
      }
    }

    if (bytes == null || bytes.isEmpty) return null;

    final tmpFile = File('${targetFile.path}.tmp_${DateTime.now().microsecondsSinceEpoch}');
    await tmpFile.writeAsBytes(bytes, flush: true);
    if (await targetFile.exists()) {
      await targetFile.delete().catchError((_) => targetFile);
    }
    return tmpFile.rename(targetFile.path);
  }

  /// Скачивает документ (PDF/Word/Excel и др.) с Google Drive через www.googleapis.com
  /// (работает без VPN) и открывает его системным приложением (Android и Windows).
  static Future<File> downloadDocument({
    required String fileId,
    required String fileName,
  }) async {
    final safeName = sanitizeFileName(fileName);
    final cacheKey = '${fileId}_$safeName';
    final docsDir = await _getCacheSubdir('mservice_docs');
    final targetFile = File('${docsDir.path}${Platform.pathSeparator}$cacheKey');

    if (await targetFile.exists() && await targetFile.length() > 0) {
      return targetFile;
    }

    if (_inFlightDocs.containsKey(cacheKey)) {
      return _inFlightDocs[cacheKey]!;
    }

    final future = _fetchAndSaveDocument(fileId, targetFile);
    _inFlightDocs[cacheKey] = future;
    try {
      return await future;
    } finally {
      _inFlightDocs.remove(cacheKey);
    }
  }

  static Future<File> _fetchAndSaveDocument(String fileId, File targetFile) async {
    final apiKey = await getDriveApiKey();
    if (apiKey == null || apiKey.isEmpty) {
      throw Exception(
        'Не задан drive_api_key в Firestore (settings/media_storage). Добавьте ограниченный Google Drive API Key.',
      );
    }

    final apiUrl =
        'https://www.googleapis.com/drive/v3/files/${Uri.encodeComponent(fileId)}?alt=media&key=${Uri.encodeComponent(apiKey)}';
    final bytes = await _downloadBytes(apiUrl, timeout: const Duration(seconds: 60));
    if (bytes == null || bytes.isEmpty) {
      throw Exception('Не удалось скачать документ с Google Drive. Проверьте подключение.');
    }

    final tmpFile = File('${targetFile.path}.tmp_${DateTime.now().microsecondsSinceEpoch}');
    await tmpFile.writeAsBytes(bytes, flush: true);
    if (await targetFile.exists()) {
      await targetFile.delete().catchError((_) => targetFile);
    }
    return tmpFile.rename(targetFile.path);
  }

  static Future<void> openDocument({
    required String fileId,
    required String fileName,
  }) async {
    final file = await downloadDocument(fileId: fileId, fileName: fileName);
    final result = await OpenFilex.open(file.path);
    if (result.type != ResultType.done) {
      if (!kIsWeb && Platform.isWindows) {
        await Process.run('cmd', ['/c', 'start', '', file.path]);
        return;
      }
      throw Exception(result.message.isNotEmpty
          ? 'Не удалось открыть файл: ${result.message}'
          : 'На устройстве нет приложения для открытия этого файла');
    }
  }

  /// Извлекает все известные ID файлов Google Drive из документа Firestore.
  static Set<String> extractDriveFileIds(Map<String, dynamic>? data) {
    final result = <String>{};
    if (data == null || data.isEmpty) return result;

    void addCandidate(dynamic raw) {
      if (raw == null) return;
      final value = raw.toString().trim();
      if (value.isNotEmpty && value != 'null') {
        result.add(value);
      }
    }

    addCandidate(data['drive_file_id']);
    addCandidate(data['image_drive_id']);
    addCandidate(data['photo_drive_id']);
    addCandidate(data['attachment_drive_id']);

    final listFields = [data['drive_file_ids'], data['image_drive_ids']];
    for (final rawList in listFields) {
      if (rawList is Iterable) {
        for (final item in rawList) {
          addCandidate(item);
        }
      }
    }

    return result;
  }

  /// Ставит файлы Google Drive в очередь на безопасное удаление серверным воркером
  /// (коллекция `media_deletes`, пачками по 400 документов).
  static Future<int> enqueueDriveDeletes(
    Iterable<String?> fileIds, {
    String source = 'crm',
  }) async {
    final uniqueIds = <String>{};
    for (final raw in fileIds) {
      if (raw == null) continue;
      final trimmed = raw.trim();
      if (trimmed.isNotEmpty && trimmed != 'null') {
        uniqueIds.add(trimmed);
      }
    }
    if (uniqueIds.isEmpty) return 0;

    final db = FirebaseFirestore.instance;
    final list = uniqueIds.toList();
    const int chunkSize = 400;

    for (int i = 0; i < list.length; i += chunkSize) {
      final end = (i + chunkSize < list.length) ? i + chunkSize : list.length;
      final batch = db.batch();
      for (int j = i; j < end; j++) {
        final ref = db.collection('media_deletes').doc();
        batch.set(ref, {
          'drive_file_id': list[j],
          'source': source,
          'status': 'pending',
          'created_at': FieldValue.serverTimestamp(),
        });
      }
      await batch.commit();
    }

    return list.length;
  }
}
