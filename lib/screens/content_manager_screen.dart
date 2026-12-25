import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/media_service.dart';
import '../theme/app_theme.dart';
import '../utils/phone_helper.dart';
import '../widgets/drive_media_widgets.dart';
import '../widgets/responsive_layout.dart';

Uint8List? _tryDecodeBase64Image(dynamic raw) {
  if (raw == null) return null;
  final str = raw.toString().trim();
  if (str.isEmpty) return null;
  try {
    return base64Decode(str);
  } catch (_) {
    return null;
  }
}

class ContentManagerScreen extends StatefulWidget {
  const ContentManagerScreen({super.key});

  @override
  State<ContentManagerScreen> createState() => _ContentManagerScreenState();
}

class _ContentManagerScreenState extends State<ContentManagerScreen> {
  late final Stream<QuerySnapshot> _newsFeedStream;
  bool _isCheckingAccess = true;
  bool _hasAccess = false;

  @override
  void initState() {
    super.initState();
    _newsFeedStream = FirebaseFirestore.instance
        .collection('news_feed')
        .orderBy('created_at', descending: true)
        .snapshots();
    _checkAccess();
  }

  Future<void> _checkAccess() async {
    bool allowed = false;
    try {
      final prefs = await SharedPreferences.getInstance();
      final rawPhone = (prefs.getString('employee_phone') ?? '').trim();
      final phone = normalizeTmPhone(rawPhone) ?? rawPhone;
      if (phone.isNotEmpty) {
        final doc = await FirebaseFirestore.instance
            .collection('employees')
            .doc(phone)
            .get();
        if (doc.exists && doc.data()?['is_approved'] == true) {
          final role = (doc.data()?['role'] ?? 'Сотрудник').toString();
          final perms = (doc.data()?['permissions'] as List<dynamic>?) ?? [];
          allowed = role == 'Владелец' || perms.contains('manage_settings');
        }
      }
    } catch (_) {
      allowed = false;
    }

    if (mounted) {
      setState(() {
        _hasAccess = allowed;
        _isCheckingAccess = false;
      });
    }
  }

  void _showCreatePostDialog() {
    if (!_hasAccess) return;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => const _CreatePostSheet(),
    );
  }

  Future<void> _deletePost(DocumentSnapshot doc) async {
    if (!_hasAccess) return;
    final data = (doc.data() as Map<String, dynamic>?) ?? {};
    final title = (data['title'] ?? 'Без заголовка').toString();
    final c = context.appColors;

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          'Удалить публикацию?',
          style: TextStyle(fontWeight: FontWeight.bold, color: c.danger),
        ),
        content: Text(
          'Пост «$title», все его комментарии и прикреплённое фото на Google Drive будут удалены безвозвратно.',
          style: TextStyle(color: c.textPrimary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Отмена', style: TextStyle(color: c.textSecondary)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: c.danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Удалить', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );

    if (confirm != true) return;

    try {
      final db = FirebaseFirestore.instance;
      final postRef = db.collection('news_feed').doc(doc.id);

      // Удаляем подколлекцию комментариев чанками по 400
      while (true) {
        final commentsSnap = await postRef.collection('comments').limit(400).get();
        if (commentsSnap.docs.isEmpty) break;
        final batch = db.batch();
        for (final commentDoc in commentsSnap.docs) {
          batch.delete(commentDoc.reference);
        }
        await batch.commit();
      }

      // Ставим связанные файлы Google Drive в очередь на удаление воркером
      final driveIds = MediaService.extractDriveFileIds(data);
      if (driveIds.isNotEmpty) {
        await MediaService.enqueueDriveDeletes(driveIds, source: 'news_feed');
      }

      await postRef.delete();

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Публикация «$title» удалена'),
            backgroundColor: context.appColors.success,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Ошибка удаления: $e'),
            backgroundColor: context.appColors.danger,
          ),
        );
      }
    }
  }

  Future<void> _togglePostActiveStatus(String docId, bool currentStatus) async {
    if (!_hasAccess) return;
    try {
      await FirebaseFirestore.instance
          .collection('news_feed')
          .doc(docId)
          .update({'is_active': !currentStatus});
      if (!mounted) return;
      final c = context.appColors;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            !currentStatus
                ? 'Пост снова виден клиентам'
                : 'Пост скрыт от клиентов',
          ),
          backgroundColor: !currentStatus ? c.success : c.warning,
          duration: const Duration(seconds: 2),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Ошибка обновления статуса: $e'),
          backgroundColor: context.appColors.danger,
        ),
      );
    }
  }

  Widget _buildPostImage(Map<String, dynamic> data) {
    final c = context.appColors;
    final driveFileId =
        (data['image_drive_id'] ?? data['drive_file_id'] ?? '').toString().trim();

    if (driveFileId.isNotEmpty) {
      return DriveImageWidget(
        fileId: driveFileId,
        width: double.infinity,
        height: 190,
        fit: BoxFit.cover,
        thumbnail: false,
        borderRadius: BorderRadius.zero,
        enableFullScreenTap: true,
      );
    }

    // Обратная совместимость со старыми постами на image_base64 (безопасное декодирование)
    final legacyBytes = _tryDecodeBase64Image(data['image_base64']);
    if (legacyBytes != null && legacyBytes.isNotEmpty) {
      return Image.memory(
        legacyBytes,
        height: 190,
        width: double.infinity,
        fit: BoxFit.cover,
        errorBuilder: (_, __, ___) => SizedBox(
          height: 60,
          child: Center(
            child: Text(
              'Ошибка отображения фото',
              style: TextStyle(color: c.textSecondary),
            ),
          ),
        ),
      );
    }

    final imageUrl = (data['image_url'] ?? '').toString().trim();
    if (imageUrl.isNotEmpty) {
      return Image.network(
        imageUrl,
        height: 190,
        width: double.infinity,
        fit: BoxFit.cover,
        loadingBuilder: (context, child, progress) {
          if (progress == null) return child;
          return const SizedBox(
            height: 190,
            child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
          );
        },
        errorBuilder: (_, __, ___) => SizedBox(
          height: 60,
          child: Center(
            child: Text(
              'Не удалось загрузить фото',
              style: TextStyle(color: c.textSecondary),
            ),
          ),
        ),
      );
    }

    return const SizedBox.shrink();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final c = context.appColors;

    if (_isCheckingAccess) {
      return Scaffold(
        backgroundColor: c.background,
        appBar: AppBar(title: const Text('Контент-Менеджер')),
        body: const Center(child: CircularProgressIndicator()),
      );
    }

    if (!_hasAccess) {
      return Scaffold(
        backgroundColor: c.background,
        appBar: AppBar(title: const Text('Контент-Менеджер')),
        body: SafeArea(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.lock_outline_rounded, size: 56, color: c.danger),
                  const SizedBox(height: 12),
                  Text(
                    'Нет доступа к управлению контентом',
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.bold,
                      color: c.textPrimary,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Требуется право «Управление настройками» или роль «Владелец».',
                    style: TextStyle(fontSize: 13, color: c.textSecondary),
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: c.background,
      appBar: AppBar(
        title: const Text('Контент-Менеджер'),
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _showCreatePostDialog,
        backgroundColor: c.accent,
        foregroundColor: Colors.white,
        icon: const Icon(Icons.add_box_outlined),
        label: const Text(
          'Создать пост',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
      ),
      body: ResponsiveBody(
        preset: ResponsivePreset.list,
        child: StreamBuilder<QuerySnapshot>(
          stream: _newsFeedStream,
          builder: (context, snapshot) {
            if (snapshot.connectionState == ConnectionState.waiting) {
              return const Center(child: CircularProgressIndicator());
            }

            if (snapshot.hasError) {
              return Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(
                    'Ошибка загрузки ленты: ${snapshot.error}',
                    style: TextStyle(color: c.danger),
                    textAlign: TextAlign.center,
                  ),
                ),
              );
            }

            if (!snapshot.hasData || snapshot.data!.docs.isEmpty) {
              return Center(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      Icons.newspaper,
                      size: 64,
                      color: c.textSecondary.withOpacity(0.55),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      'Лента пуста',
                      style: TextStyle(
                        color: c.textSecondary,
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Создайте первый пост, акцию или опрос!',
                      style: TextStyle(color: c.textSecondary, fontSize: 14),
                    ),
                  ],
                ),
              );
            }

            final docs = snapshot.data!.docs;

            return SafeArea(
              top: false,
              child: ListView.builder(
                padding: EdgeInsets.only(
                  top: 16,
                  left: 16,
                  right: 16,
                  bottom: MediaQuery.of(context).padding.bottom + 96,
                ),
                itemCount: docs.length,
                itemBuilder: (context, index) {
                  final doc = docs[index];
                  final data = (doc.data() as Map<String, dynamic>?) ?? {};

                  final type = (data['type'] ?? 'Новость').toString();
                  final title = (data['title'] ?? 'Без заголовка').toString();
                  final content = (data['content'] ?? '').toString();

                  final isActive = data['is_active'] != false;
                  final likes = (data['likes_count'] as num?)?.toInt() ?? 0;
                  final shares = (data['shares_count'] as num?)?.toInt() ?? 0;
                  final commentsCount =
                      (data['comments_count'] as num?)?.toInt() ?? 0;

                  final poll = data['poll'] as Map<String, dynamic>?;
                  final hasPoll = poll != null;
                  final pollVotes =
                      hasPoll ? ((poll['total_votes'] as num?)?.toInt() ?? 0) : 0;

                  final hasDriveImage = (data['image_drive_id'] ??
                          data['drive_file_id'] ??
                          '')
                      .toString()
                      .trim()
                      .isNotEmpty;
                  final hasLegacyBase64 =
                      (data['image_base64'] ?? '').toString().trim().isNotEmpty;

                  String dateStr = '';
                  final rawCreated = data['created_at'];
                  if (rawCreated is Timestamp) {
                    dateStr =
                        DateFormat('dd.MM.yy в HH:mm').format(rawCreated.toDate());
                  }

                  final Color typeColor = type == 'Акция'
                      ? c.warning
                      : (type == 'Конкурс' ? c.success : c.accentText);

                  return Card(
                    elevation: 2,
                    color: c.surface,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                      side: BorderSide(color: c.border),
                    ),
                    margin: const EdgeInsets.only(bottom: 16),
                    clipBehavior: Clip.antiAlias,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 10,
                          ),
                          decoration: BoxDecoration(
                            color: typeColor.withOpacity(isDark ? 0.22 : 0.12),
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Row(
                                children: [
                                  Icon(
                                    type == 'Акция'
                                        ? Icons.local_fire_department
                                        : (type == 'Конкурс'
                                            ? Icons.emoji_events
                                            : Icons.info),
                                    color: typeColor,
                                    size: 20,
                                  ),
                                  const SizedBox(width: 8),
                                  Text(
                                    type.toUpperCase(),
                                    style: TextStyle(
                                      fontWeight: FontWeight.bold,
                                      color: typeColor,
                                      fontSize: 12,
                                      letterSpacing: 1.2,
                                    ),
                                  ),
                                  if (hasDriveImage) ...[
                                    const SizedBox(width: 8),
                                    Icon(
                                      Icons.cloud_done_outlined,
                                      size: 15,
                                      color: c.success,
                                    ),
                                  ] else if (hasLegacyBase64) ...[
                                    const SizedBox(width: 8),
                                    Text(
                                      'legacy',
                                      style: TextStyle(
                                        fontSize: 10,
                                        color: c.textSecondary,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                              Text(
                                dateStr,
                                style: TextStyle(
                                  color: c.textSecondary,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ),
                        _buildPostImage(data),
                        Padding(
                          padding: const EdgeInsets.all(16.0),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                title,
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 18,
                                  color: c.textPrimary,
                                ),
                              ),
                              const SizedBox(height: 8),
                              Text(
                                content,
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: c.textSecondary,
                                  fontSize: 14,
                                  height: 1.4,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 8,
                          ),
                          color: c.surfaceSubtle,
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceAround,
                            children: [
                              Row(
                                children: [
                                  Icon(Icons.favorite, color: c.danger, size: 16),
                                  const SizedBox(width: 4),
                                  Text(
                                    '$likes',
                                    style: TextStyle(
                                      fontWeight: FontWeight.bold,
                                      color: c.textPrimary,
                                    ),
                                  ),
                                ],
                              ),
                              Row(
                                children: [
                                  Icon(
                                    Icons.chat_bubble_outline,
                                    color: c.accentText,
                                    size: 16,
                                  ),
                                  const SizedBox(width: 4),
                                  Text(
                                    '$commentsCount',
                                    style: TextStyle(
                                      fontWeight: FontWeight.bold,
                                      color: c.textPrimary,
                                    ),
                                  ),
                                ],
                              ),
                              Row(
                                children: [
                                  Icon(Icons.share, color: c.success, size: 16),
                                  const SizedBox(width: 4),
                                  Text(
                                    '$shares',
                                    style: TextStyle(
                                      fontWeight: FontWeight.bold,
                                      color: c.textPrimary,
                                    ),
                                  ),
                                ],
                              ),
                              if (hasPoll)
                                Row(
                                  children: [
                                    Icon(
                                      Icons.poll,
                                      color: c.accentText,
                                      size: 16,
                                    ),
                                    const SizedBox(width: 4),
                                    Text(
                                      '$pollVotes голосов',
                                      style: TextStyle(
                                        fontWeight: FontWeight.bold,
                                        color: c.textPrimary,
                                      ),
                                    ),
                                  ],
                                ),
                            ],
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Row(
                                children: [
                                  Switch(
                                    value: isActive,
                                    onChanged: (val) =>
                                        _togglePostActiveStatus(doc.id, isActive),
                                  ),
                                  Text(
                                    isActive ? 'Активен' : 'Скрыт',
                                    style: TextStyle(
                                      color: isActive
                                          ? c.accentText
                                          : c.textSecondary,
                                      fontWeight: FontWeight.bold,
                                      fontSize: 12,
                                    ),
                                  ),
                                ],
                              ),
                              IconButton(
                                icon: Icon(Icons.delete_outline, color: c.danger),
                                onPressed: () => _deletePost(doc),
                                tooltip: 'Удалить навсегда',
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            );
          },
        ),
      ),
    );
  }
}

class _CreatePostSheet extends StatefulWidget {
  const _CreatePostSheet();

  @override
  State<_CreatePostSheet> createState() => _CreatePostSheetState();
}

class _CreatePostSheetState extends State<_CreatePostSheet> {
  final ImagePicker _picker = ImagePicker();
  final TextEditingController _titleController = TextEditingController();
  final TextEditingController _contentController = TextEditingController();
  final TextEditingController _pollQuestionController = TextEditingController();
  final List<TextEditingController> _pollOptionsControllers = [
    TextEditingController(),
    TextEditingController(),
  ];

  String _selectedType = 'Акция';
  bool _isUploading = false;
  String _uploadStatusText = '';
  File? _selectedImage;
  int? _selectedImageSize;

  bool _allowComments = true;
  bool _allowLikes = true;
  bool _allowSharing = true;
  bool _hasPoll = false;

  @override
  void dispose() {
    _titleController.dispose();
    _contentController.dispose();
    _pollQuestionController.dispose();
    for (final ctrl in _pollOptionsControllers) {
      ctrl.dispose();
    }
    super.dispose();
  }

  Future<void> _pickImage() async {
    try {
      File? pickedFile;

      if (!kIsWeb && Platform.isWindows) {
        final res = await FilePicker.platform.pickFiles(
          type: FileType.image,
          allowMultiple: false,
        );
        final path =
            res != null && res.files.isNotEmpty ? res.files.single.path : null;
        if (path != null && path.isNotEmpty) {
          pickedFile = File(path);
        }
      } else {
        final XFile? image = await _picker.pickImage(
          source: ImageSource.gallery,
          imageQuality: 85,
          maxWidth: 1600,
        );
        if (image != null) {
          pickedFile = File(image.path);
        }
      }

      if (pickedFile == null) return;

      // Проверяем размер файла ДО загрузки (строгий лимит 15 МБ)
      final int sizeBytes = await MediaService.validateFileSize(pickedFile);
      if (!mounted) return;

      setState(() {
        _selectedImage = pickedFile;
        _selectedImageSize = sizeBytes;
      });
    } on MediaSizeLimitException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e.toString()),
          backgroundColor: context.appColors.danger,
          duration: const Duration(seconds: 4),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Ошибка выбора фото: ${e.toString().replaceFirst('Exception: ', '')}',
          ),
          backgroundColor: context.appColors.danger,
        ),
      );
    }
  }

  void _insertFormatting(String prefix, String suffix) {
    final text = _contentController.text;
    final selection = _contentController.selection;
    if (selection.isValid && selection.start >= 0 && selection.end >= 0) {
      final newText = text.replaceRange(
        selection.start,
        selection.end,
        '$prefix${text.substring(selection.start, selection.end)}$suffix',
      );
      _contentController.text = newText;
      _contentController.selection =
          TextSelection.collapsed(offset: selection.start + prefix.length);
    } else {
      _contentController.text = text + prefix + suffix;
    }
  }

  Future<void> _submitPost() async {
    final c = context.appColors;
    final title = _titleController.text.trim();
    final content = _contentController.text.trim();

    if (title.isEmpty || content.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Заполните заголовок и текст')),
      );
      return;
    }

    Map<String, dynamic>? pollData;
    if (_hasPoll) {
      final question = _pollQuestionController.text.trim();
      if (question.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Введите текст вопроса для опроса')),
        );
        return;
      }
      final List<Map<String, dynamic>> options = [];
      for (final ctrl in _pollOptionsControllers) {
        if (ctrl.text.trim().isNotEmpty) {
          options.add({'text': ctrl.text.trim(), 'votes': 0});
        }
      }
      if (options.length < 2) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('В опросе должно быть минимум 2 варианта ответа'),
          ),
        );
        return;
      }
      pollData = {
        'question': question,
        'options': options,
        'voted_users': [],
        'total_votes': 0,
      };
    }

    setState(() {
      _isUploading = true;
      _uploadStatusText = _selectedImage != null
          ? 'Проверка и загрузка фото на Google Диск...'
          : 'Публикация...';
    });

    try {
      String? imageDriveId;
      String? imageUrl;
      String? thumbUrl;

      if (_selectedImage != null) {
        // Повторная проверка лимита 15 МБ перед отправкой
        await MediaService.validateFileSize(_selectedImage!);

        final uploadRes = await MediaService.uploadFileToDrive(
          file: _selectedImage!,
          folder: 'news',
          waitForResult: true,
          onProgress: (p) {
            if (!mounted) return;
            final pct = (p * 100).round().clamp(0, 100);
            setState(() {
              _uploadStatusText = 'Загрузка фото на Google Диск ($pct%)...';
            });
          },
        );

        if (uploadRes == null || uploadRes.fileId.isEmpty) {
          throw Exception('Не удалось загрузить фото на Google Диск');
        }

        imageDriveId = uploadRes.fileId;
        imageUrl = uploadRes.imageUrl ??
            'https://lh3.googleusercontent.com/d/${uploadRes.fileId}=w1600';
        thumbUrl = uploadRes.thumbUrl ??
            'https://lh3.googleusercontent.com/d/${uploadRes.fileId}=w400';
      }

      if (mounted) {
        setState(() => _uploadStatusText = 'Сохранение публикации...');
      }

      final payload = <String, dynamic>{
        'title': title,
        'content': content,
        'type': _selectedType,
        'created_at': FieldValue.serverTimestamp(),
        'is_active': true,
        'allow_likes': _allowLikes,
        'allow_comments': _allowComments,
        'allow_sharing': _allowSharing,
        'likes_count': 0,
        'comments_count': 0,
        'liked_by': [],
        'shares_count': 0,
        'poll': pollData,
      };

      if (imageDriveId != null) {
        payload['image_drive_id'] = imageDriveId;
        payload['drive_file_id'] = imageDriveId;
        payload['image_url'] = imageUrl;
        payload['thumb_url'] = thumbUrl;
      }

      await FirebaseFirestore.instance.collection('news_feed').add(payload);

      if (mounted) {
        Navigator.pop(context);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Публикация успешно создана!'),
            backgroundColor: c.success,
          ),
        );
      }
    } on MediaSizeLimitException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(e.toString()),
            backgroundColor: c.danger,
            duration: const Duration(seconds: 4),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Ошибка: ${e.toString().replaceFirst('Exception: ', '')}',
            ),
            backgroundColor: c.danger,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _isUploading = false;
          _uploadStatusText = '';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.of(context).viewInsets.bottom + 20,
          left: 16,
          right: 16,
          top: 16,
        ),
        child: FractionallySizedBox(
          heightFactor: 0.94,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 44,
                    height: 4,
                    decoration: BoxDecoration(
                      color: c.textSecondary.withOpacity(0.5),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  'Создание публикации',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    color: c.textPrimary,
                  ),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 16),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      Radio<String>(
                        value: 'Акция',
                        groupValue: _selectedType,
                        activeColor: c.warning,
                        onChanged: _isUploading
                            ? null
                            : (val) => setState(() => _selectedType = val!),
                      ),
                      Text('Акция', style: TextStyle(color: c.textPrimary)),
                      const SizedBox(width: 8),
                      Radio<String>(
                        value: 'Новость',
                        groupValue: _selectedType,
                        activeColor: c.accentText,
                        onChanged: _isUploading
                            ? null
                            : (val) => setState(() => _selectedType = val!),
                      ),
                      Text('Новость', style: TextStyle(color: c.textPrimary)),
                      const SizedBox(width: 8),
                      Radio<String>(
                        value: 'Конкурс',
                        groupValue: _selectedType,
                        activeColor: c.success,
                        onChanged: _isUploading
                            ? null
                            : (val) => setState(() => _selectedType = val!),
                      ),
                      Text('Конкурс', style: TextStyle(color: c.textPrimary)),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _titleController,
                  enabled: !_isUploading,
                  style: TextStyle(
                    color: c.textPrimary,
                    fontWeight: FontWeight.bold,
                  ),
                  decoration: const InputDecoration(
                    labelText: 'Броский заголовок',
                  ),
                ),
                const SizedBox(height: 12),
                Container(
                  decoration: BoxDecoration(
                    color: c.surfaceSubtle,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                  child: Row(
                    children: [
                      IconButton(
                        icon: const Icon(Icons.format_bold),
                        tooltip: 'Жирный',
                        onPressed: _isUploading
                            ? null
                            : () => _insertFormatting('**', '**'),
                      ),
                      IconButton(
                        icon: const Icon(Icons.format_italic),
                        tooltip: 'Курсив',
                        onPressed: _isUploading
                            ? null
                            : () => _insertFormatting('_', '_'),
                      ),
                      IconButton(
                        icon: const Icon(Icons.title),
                        tooltip: 'Заголовок',
                        onPressed: _isUploading
                            ? null
                            : () => _insertFormatting('### ', '\n'),
                      ),
                      IconButton(
                        icon: const Icon(Icons.format_list_bulleted),
                        tooltip: 'Список',
                        onPressed: _isUploading
                            ? null
                            : () => _insertFormatting('• ', '\n'),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _contentController,
                  enabled: !_isUploading,
                  style: TextStyle(color: c.textPrimary),
                  decoration: const InputDecoration(
                    labelText: 'Основной текст статьи',
                    alignLabelWithHint: true,
                    helperText: 'Используйте панель выше для форматирования',
                  ),
                  maxLines: 6,
                  keyboardType: TextInputType.multiline,
                ),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    side: BorderSide(color: c.accent),
                  ),
                  onPressed: _isUploading ? null : _pickImage,
                  icon: Icon(Icons.add_photo_alternate_outlined,
                      color: c.accentText),
                  label: Text(
                    _selectedImage == null
                        ? 'ВЫБРАТЬ ФОТО (Google Drive, до 15 МБ)'
                        : 'ИЗМЕНИТЬ ФОТО',
                    style: TextStyle(
                      color: c.accentText,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (_selectedImage != null) ...[
                  const SizedBox(height: 10),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: Image.file(
                      _selectedImage!,
                      height: 160,
                      width: double.infinity,
                      fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) => Container(
                        height: 80,
                        color: c.surfaceSubtle,
                        child: Center(
                          child: Icon(Icons.image_outlined,
                              color: c.textSecondary),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Icon(Icons.cloud_upload_outlined,
                          color: c.success, size: 16),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Готово к загрузке на Google Drive (${MediaService.formatFileSize(_selectedImageSize ?? 0)})',
                          style: TextStyle(fontSize: 12, color: c.success),
                        ),
                      ),
                      TextButton(
                        onPressed: _isUploading
                            ? null
                            : () => setState(() {
                                  _selectedImage = null;
                                  _selectedImageSize = null;
                                }),
                        child: Text(
                          'Удалить',
                          style: TextStyle(color: c.danger, fontSize: 12),
                        ),
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: 24),
                Text(
                  'НАСТРОЙКИ ИНТЕРАКТИВА',
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 14,
                    color: c.textSecondary,
                    letterSpacing: 1.2,
                  ),
                ),
                const SizedBox(height: 8),
                SwitchListTile(
                  title: Text(
                    'Разрешить лайки',
                    style: TextStyle(color: c.textPrimary),
                  ),
                  value: _allowLikes,
                  onChanged: _isUploading
                      ? null
                      : (val) => setState(() => _allowLikes = val),
                ),
                SwitchListTile(
                  title: Text(
                    'Разрешить комментарии',
                    style: TextStyle(color: c.textPrimary),
                  ),
                  value: _allowComments,
                  onChanged: _isUploading
                      ? null
                      : (val) => setState(() => _allowComments = val),
                ),
                SwitchListTile(
                  title: Text(
                    'Разрешить делиться ссылкой',
                    style: TextStyle(color: c.textPrimary),
                  ),
                  subtitle: Text(
                    'Важно для конкурсов!',
                    style: TextStyle(fontSize: 12, color: c.textSecondary),
                  ),
                  value: _allowSharing,
                  onChanged: _isUploading
                      ? null
                      : (val) => setState(() => _allowSharing = val),
                ),
                const SizedBox(height: 16),
                Text(
                  'ГОЛОСОВАНИЕ / ОПРОС',
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 14,
                    color: c.textSecondary,
                    letterSpacing: 1.2,
                  ),
                ),
                const SizedBox(height: 8),
                SwitchListTile(
                  title: Text(
                    'Прикрепить опрос',
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      color: c.textPrimary,
                    ),
                  ),
                  value: _hasPoll,
                  onChanged: _isUploading
                      ? null
                      : (val) => setState(() => _hasPoll = val),
                ),
                if (_hasPoll) ...[
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: c.accent.withOpacity(0.12),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: c.accent.withOpacity(0.35)),
                    ),
                    child: Column(
                      children: [
                        TextField(
                          controller: _pollQuestionController,
                          enabled: !_isUploading,
                          style: TextStyle(
                            color: c.textPrimary,
                            fontWeight: FontWeight.bold,
                          ),
                          decoration: InputDecoration(
                            labelText: 'Текст вопроса (напр., Кто победит?)',
                            filled: true,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(8),
                              borderSide: BorderSide.none,
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        ..._pollOptionsControllers.asMap().entries.map((entry) {
                          final int index = entry.key;
                          return Padding(
                            padding: const EdgeInsets.only(bottom: 8.0),
                            child: Row(
                              children: [
                                Expanded(
                                  child: TextField(
                                    controller: entry.value,
                                    enabled: !_isUploading,
                                    style: TextStyle(color: c.textPrimary),
                                    decoration: InputDecoration(
                                      labelText: 'Вариант ответа ${index + 1}',
                                      filled: true,
                                      border: OutlineInputBorder(
                                        borderRadius: BorderRadius.circular(8),
                                        borderSide: BorderSide.none,
                                      ),
                                    ),
                                  ),
                                ),
                                if (_pollOptionsControllers.length > 2)
                                  IconButton(
                                    icon: Icon(Icons.remove_circle,
                                        color: c.danger),
                                    onPressed: _isUploading
                                        ? null
                                        : () {
                                            setState(() {
                                              _pollOptionsControllers[index]
                                                  .dispose();
                                              _pollOptionsControllers
                                                  .removeAt(index);
                                            });
                                          },
                                  ),
                              ],
                            ),
                          );
                        }),
                        TextButton.icon(
                          onPressed: _isUploading
                              ? null
                              : () {
                                  setState(() {
                                    _pollOptionsControllers
                                        .add(TextEditingController());
                                  });
                                },
                          icon: Icon(Icons.add, color: c.accentText),
                          label: Text(
                            'Добавить вариант',
                            style: TextStyle(
                              color: c.accentText,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 24),
                if (_isUploading && _uploadStatusText.isNotEmpty) ...[
                  Text(
                    _uploadStatusText,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: c.accentText,
                    ),
                  ),
                  const SizedBox(height: 10),
                ],
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    backgroundColor: _selectedType == 'Акция'
                        ? c.warning
                        : (_selectedType == 'Конкурс' ? c.success : c.accent),
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  onPressed: _isUploading ? null : _submitPost,
                  child: _isUploading
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(
                            color: Colors.white,
                            strokeWidth: 2,
                          ),
                        )
                      : const Text(
                          'ОПУБЛИКОВАТЬ КОНТЕНТ',
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            letterSpacing: 1.2,
                          ),
                        ),
                ),
                const SizedBox(height: 16),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
