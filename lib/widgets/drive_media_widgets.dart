import 'dart:io';
import 'package:flutter/material.dart';
import '../services/media_service.dart';

/// Отображает фотографию с Google Drive с локальным кэшированием,
/// авто-фолбэком на www.googleapis.com и полноэкранным просмотром с зумом.
class DriveImageWidget extends StatefulWidget {
  final String fileId;
  final double? width;
  final double? height;
  final BoxFit fit;
  final bool thumbnail;
  final BorderRadius borderRadius;
  final bool enableFullScreenTap;

  const DriveImageWidget({
    super.key,
    required this.fileId,
    this.width,
    this.height,
    this.fit = BoxFit.cover,
    this.thumbnail = true,
    this.borderRadius = const BorderRadius.all(Radius.circular(10)),
    this.enableFullScreenTap = true,
  });

  @override
  State<DriveImageWidget> createState() => _DriveImageWidgetState();
}

class _DriveImageWidgetState extends State<DriveImageWidget> {
  Future<File?>? _imageFuture;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant DriveImageWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.fileId != widget.fileId || oldWidget.thumbnail != widget.thumbnail) {
      _load();
    }
  }

  void _load() {
    _imageFuture = MediaService.getCachedImageFile(
      widget.fileId,
      thumbnail: widget.thumbnail,
    );
  }

  void _openFullScreen() {
    showDialog(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.black87,
        insetPadding: const EdgeInsets.all(12),
        child: Stack(
          children: [
            Center(
              child: InteractiveViewer(
                minScale: 0.5,
                maxScale: 4.0,
                child: DriveImageWidget(
                  fileId: widget.fileId,
                  thumbnail: false,
                  fit: BoxFit.contain,
                  enableFullScreenTap: false,
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
            Positioned(
              top: 8,
              right: 8,
              child: IconButton(
                style: IconButton.styleFrom(backgroundColor: Colors.black54),
                icon: const Icon(Icons.close, color: Colors.white),
                onPressed: () => Navigator.pop(ctx),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final placeholderBg = isDark ? Colors.grey[850] : Colors.grey[200];

    return FutureBuilder<File?>(
      future: _imageFuture,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return Container(
            width: widget.width ?? 200,
            height: widget.height ?? 150,
            decoration: BoxDecoration(
              color: placeholderBg,
              borderRadius: widget.borderRadius,
            ),
            child: const Center(
              child: SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          );
        }

        final file = snapshot.data;
        if (file == null || !file.existsSync()) {
          return Container(
            width: widget.width ?? 200,
            height: widget.height ?? 130,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: placeholderBg,
              borderRadius: widget.borderRadius,
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Icon(Icons.broken_image_outlined, color: Colors.grey, size: 30),
                const SizedBox(height: 6),
                const Text(
                  'Не удалось загрузить фото',
                  style: TextStyle(fontSize: 11, color: Colors.grey),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 4),
                TextButton.icon(
                  onPressed: () => setState(_load),
                  icon: const Icon(Icons.refresh, size: 14),
                  label: const Text('Повторить', style: TextStyle(fontSize: 11)),
                ),
              ],
            ),
          );
        }

        final img = ClipRRect(
          borderRadius: widget.borderRadius,
          child: Image.file(
            file,
            width: widget.width,
            height: widget.height,
            fit: widget.fit,
            errorBuilder: (_, __, ___) => Container(
              width: widget.width ?? 200,
              height: widget.height ?? 130,
              color: placeholderBg,
              child: const Center(
                child: Icon(Icons.broken_image_outlined, color: Colors.grey),
              ),
            ),
          ),
        );

        if (!widget.enableFullScreenTap) return img;

        return GestureDetector(
          onTap: _openFullScreen,
          child: img,
        );
      },
    );
  }
}

/// Карточка документа (PDF, Word, Excel и др.) с Google Drive с открытием в 1 нажатие.
class DriveDocumentCard extends StatefulWidget {
  final String fileId;
  final String fileName;
  final int? fileSize;
  final String? mimeType;
  final bool isDark;

  const DriveDocumentCard({
    super.key,
    required this.fileId,
    required this.fileName,
    this.fileSize,
    this.mimeType,
    required this.isDark,
  });

  @override
  State<DriveDocumentCard> createState() => _DriveDocumentCardState();
}

class _DriveDocumentCardState extends State<DriveDocumentCard> {
  bool _isOpening = false;

  IconData _iconForFile() {
    final lower = widget.fileName.toLowerCase();
    if (lower.endsWith('.pdf')) return Icons.picture_as_pdf;
    if (lower.endsWith('.xls') || lower.endsWith('.xlsx') || lower.endsWith('.csv')) {
      return Icons.table_chart;
    }
    if (lower.endsWith('.doc') || lower.endsWith('.docx')) return Icons.description;
    if (lower.endsWith('.zip') || lower.endsWith('.rar') || lower.endsWith('.7z')) {
      return Icons.folder_zip;
    }
    return Icons.insert_drive_file;
  }

  Color _colorForFile() {
    final lower = widget.fileName.toLowerCase();
    if (lower.endsWith('.pdf')) return Colors.red[700]!;
    if (lower.endsWith('.xls') || lower.endsWith('.xlsx') || lower.endsWith('.csv')) {
      return Colors.green[700]!;
    }
    if (lower.endsWith('.doc') || lower.endsWith('.docx')) return Colors.blue[700]!;
    if (lower.endsWith('.zip') || lower.endsWith('.rar') || lower.endsWith('.7z')) {
      return Colors.amber[800]!;
    }
    return Colors.blueGrey;
  }

  Future<void> _handleOpen() async {
    if (_isOpening) return;
    setState(() => _isOpening = true);
    try {
      await MediaService.openDocument(
        fileId: widget.fileId,
        fileName: widget.fileName,
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(e.toString().replaceFirst('Exception: ', '')),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isOpening = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final accent = _colorForFile();
    return InkWell(
      onTap: _handleOpen,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        constraints: const BoxConstraints(minWidth: 190, maxWidth: 260),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: widget.isDark ? Colors.black26 : Colors.black.withOpacity(0.05),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: accent.withOpacity(0.35)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: accent.withOpacity(0.15),
                borderRadius: BorderRadius.circular(8),
              ),
              child: _isOpening
                  ? SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(strokeWidth: 2, color: accent),
                    )
                  : Icon(_iconForFile(), color: accent, size: 22),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    widget.fileName,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: widget.isDark ? Colors.white : Colors.black87,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    _isOpening
                        ? 'Скачивание...'
                        : (widget.fileSize != null && widget.fileSize! > 0
                            ? '${MediaService.formatFileSize(widget.fileSize!)} • Открыть'
                            : 'Нажмите, чтобы открыть'),
                    style: TextStyle(
                      fontSize: 11,
                      color: widget.isDark ? Colors.white60 : Colors.grey[700],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Плейсхолдер статуса загрузки медиа (пока Render-воркер заливает файл на Google Диск).
class MediaUploadStatusBox extends StatelessWidget {
  final String status;
  final String? fileName;
  final String? errorText;
  final bool isDark;

  const MediaUploadStatusBox({
    super.key,
    required this.status,
    this.fileName,
    this.errorText,
    required this.isDark,
  });

  @override
  Widget build(BuildContext context) {
    final isError = status == 'error';
    return Container(
      constraints: const BoxConstraints(minWidth: 180, maxWidth: 250),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: isError
            ? Colors.red.withOpacity(0.12)
            : (isDark ? Colors.black26 : Colors.black.withOpacity(0.05)),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (isError)
            const Icon(Icons.error_outline, color: Colors.red, size: 22)
          else
            const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              isError
                  ? 'Ошибка загрузки${errorText != null && errorText!.isNotEmpty ? ': $errorText' : ''}'
                  : 'Загрузка ${fileName ?? 'файла'}...',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                color: isError
                    ? Colors.red[700]
                    : (isDark ? Colors.white70 : Colors.blueGrey[800]),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
