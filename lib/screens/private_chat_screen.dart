import '../theme/app_theme.dart';
import 'dart:io';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:intl/intl.dart';
import 'package:image_picker/image_picker.dart';
import 'package:file_picker/file_picker.dart';
import '../services/media_service.dart';
import '../widgets/drive_media_widgets.dart';
import '../widgets/responsive_layout.dart';

class _PendingAttachment {
  final File file;
  final String fileName;
  final int fileSize;
  final String mimeType;
  final bool isImage;

  const _PendingAttachment({
    required this.file,
    required this.fileName,
    required this.fileSize,
    required this.mimeType,
    required this.isImage,
  });
}

class PrivateChatScreen extends StatefulWidget {
  final String roomId;
  final String targetName;

  const PrivateChatScreen({
    super.key,
    required this.roomId,
    required this.targetName,
  });

  @override
  State<PrivateChatScreen> createState() => _PrivateChatScreenState();
}

class _PrivateChatScreenState extends State<PrivateChatScreen> {
  final TextEditingController _controller = TextEditingController();
  final TextEditingController _searchController = TextEditingController();
  final ImagePicker _imagePicker = ImagePicker();

  String? _myPhone;
  String _myName = 'Сотрудник';
  String? _clientPhone;

  bool _isSearching = false;
  String _searchQuery = '';
  bool _isSendingAction = false;
  _PendingAttachment? _pendingAttachment;

  // Защита от повторных записей is_read при каждом скролле
  final Set<String> _markedReadIds = {};
  late Stream<QuerySnapshot> _messagesStream;

  bool get _isClientChat => widget.roomId.startsWith('private_');

  Stream<QuerySnapshot> _createMessagesStream(String roomId) {
    return FirebaseFirestore.instance
        .collection('chat_rooms')
        .doc(roomId)
        .collection('messages')
        .orderBy('created_at', descending: true)
        .snapshots();
  }

  @override
  void initState() {
    super.initState();
    _messagesStream = _createMessagesStream(widget.roomId);
    _loadMyData();
  }

  @override
  void didUpdateWidget(covariant PrivateChatScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.roomId != widget.roomId) {
      _messagesStream = _createMessagesStream(widget.roomId);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadMyData() async {
    final prefs = await SharedPreferences.getInstance();
    final phone = (prefs.getString('employee_phone') ?? '').trim();
    if (mounted) setState(() => _myPhone = phone);

    if (phone.isNotEmpty) {
      try {
        final doc = await FirebaseFirestore.instance
            .collection('employees')
            .doc(phone)
            .get();
        if (doc.exists && mounted) {
          setState(() => _myName = (doc.data()?['name'] ?? 'Сотрудник').toString());
        }
      } catch (_) {}
    }

    if (_isClientChat) {
      try {
        final roomSnap = await FirebaseFirestore.instance
            .collection('chat_rooms')
            .doc(widget.roomId)
            .get();
        final participants =
            (roomSnap.data()?['participants'] as List<dynamic>?) ?? [];
        for (final p in participants) {
          final pStr = p.toString();
          if (pStr.isNotEmpty && pStr != 'admin' && pStr != phone) {
            if (mounted) setState(() => _clientPhone = pStr);
            break;
          }
        }
      } catch (_) {}
    }
  }

  void _showSnack(String message, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: isError ? Colors.red[700] : null,
      ),
    );
  }

  void _showAttachmentPicker() {
    final isMobile = !kIsWeb && (Platform.isAndroid || Platform.isIOS);
    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: CircleAvatar(
                  backgroundColor: context.appColors.accentText,
                  child: Icon(Icons.photo_library, color: Colors.white),
                ),
                title: const Text('Фото из галереи'),
                subtitle: const Text('До 15 МБ • Загрузка через Google Диск'),
                onTap: () {
                  Navigator.pop(ctx);
                  _pickImage(ImageSource.gallery);
                },
              ),
              if (isMobile)
                ListTile(
                  leading: CircleAvatar(
                    backgroundColor: context.appColors.accent,
                    child: const Icon(Icons.camera_alt, color: Colors.white),
                  ),
                  title: const Text('Сделать фото'),
                  subtitle: const Text('Камера устройства'),
                  onTap: () {
                    Navigator.pop(ctx);
                    _pickImage(ImageSource.camera);
                  },
                ),
              ListTile(
                leading: CircleAvatar(
                  backgroundColor: context.appColors.warning,
                  child: Icon(Icons.description, color: Colors.white),
                ),
                title: const Text('Документ / Файл'),
                subtitle: const Text('PDF, Word, Excel, архивы (до 15 МБ)'),
                onTap: () {
                  Navigator.pop(ctx);
                  _pickDocument();
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _pickImage(ImageSource source) async {
    try {
      final pickedFile = await _imagePicker.pickImage(
        source: source,
        imageQuality: 75,
        maxWidth: 1600,
        maxHeight: 1600,
      );
      if (pickedFile == null) return;

      final file = File(pickedFile.path);
      final size = await MediaService.validateFileSize(file);
      final name = MediaService.sanitizeFileName(
        pickedFile.name.isNotEmpty
            ? pickedFile.name
            : MediaService.extractFileName(file.path),
      );
      final mime = MediaService.guessMimeType(name);

      if (mounted) {
        setState(() {
          _pendingAttachment = _PendingAttachment(
            file: file,
            fileName: name,
            fileSize: size,
            mimeType: mime.startsWith('image/') ? mime : 'image/jpeg',
            isImage: true,
          );
        });
      }
    } on MediaSizeLimitException catch (e) {
      _showSnack(e.toString(), isError: true);
    } catch (e) {
      _showSnack('Ошибка выбора фото: $e', isError: true);
    }
  }

  Future<void> _pickDocument() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.any,
        allowMultiple: false,
        withData: false,
      );
      if (result == null || result.files.isEmpty) return;

      final picked = result.files.single;
      if (picked.path == null || picked.path!.isEmpty) {
        _showSnack('Не удалось получить путь к выбранному файлу', isError: true);
        return;
      }

      final file = File(picked.path!);
      final size = await MediaService.validateFileSize(file);
      final name = MediaService.sanitizeFileName(
        picked.name.isNotEmpty
            ? picked.name
            : MediaService.extractFileName(file.path),
      );
      final mime = MediaService.guessMimeType(name);

      if (mounted) {
        setState(() {
          _pendingAttachment = _PendingAttachment(
            file: file,
            fileName: name,
            fileSize: size,
            mimeType: mime,
            isImage: mime.startsWith('image/'),
          );
        });
      }
    } on MediaSizeLimitException catch (e) {
      _showSnack(e.toString(), isError: true);
    } catch (e) {
      _showSnack('Ошибка выбора файла: $e', isError: true);
    }
  }

  Future<void> _sendMessage() async {
    if (_isSendingAction) return;
    final text = _controller.text.trim();
    final attachment = _pendingAttachment;

    if (text.isEmpty && attachment == null) return;

    setState(() {
      _isSendingAction = true;
      _pendingAttachment = null;
    });
    _controller.clear();

    try {
      final fallbackLabel = attachment == null
          ? ''
          : (attachment.isImage ? '📷 Фотография' : '📎 ${attachment.fileName}');
      final displayText = text.isNotEmpty ? text : fallbackLabel;

      final senderPhone = (_myPhone ?? '').trim();
      final msgData = <String, dynamic>{
        'text': displayText,
        'sender_phone': senderPhone,
        'sender_name': _myName,
        'created_at': FieldValue.serverTimestamp(),
        'is_read': false,
        'is_edited': false,
      };

      if (attachment != null) {
        msgData['media_status'] = 'uploading';
        msgData['file_name'] = attachment.fileName;
        msgData['mime_type'] = attachment.mimeType;
        msgData['file_size'] = attachment.fileSize;
        msgData['is_image'] = attachment.isImage;
      }

      final roomRef =
          FirebaseFirestore.instance.collection('chat_rooms').doc(widget.roomId);
      final msgRef = await roomRef.collection('messages').add(msgData);

      await roomRef.update({
        'last_message': displayText,
        'last_message_time': FieldValue.serverTimestamp(),
        'unread_count': FieldValue.increment(1),
        'last_sender': senderPhone,
      });

      if (attachment != null) {
        // Загружаем файл на Google Диск через Render-воркер; воркер сам обновит msgRef
        MediaService.uploadFileToDrive(
          file: attachment.file,
          folder: 'chats',
          customFileName: attachment.fileName,
          targetDocPath: 'chat_rooms/${widget.roomId}/messages/${msgRef.id}',
          waitForResult: false,
        ).catchError((Object e) async {
          await msgRef
              .update({
                'media_status': 'error',
                'media_error': e.toString().replaceFirst('Exception: ', ''),
              })
              .catchError((_) {});
          _showSnack('Ошибка загрузки файла: $e', isError: true);
          return null;
        });
      }
    } catch (e) {
      _showSnack('Ошибка отправки сообщения: $e', isError: true);
    } finally {
      if (mounted) setState(() => _isSendingAction = false);
    }
  }

  void _markMessageReadIfNeeded(
    DocumentReference msgRef,
    String msgId,
    bool isIncoming,
    Map<String, dynamic> data,
    bool isSending,
  ) {
    if (!isIncoming || isSending || data['is_read'] == true) return;
    if (_markedReadIds.contains(msgId)) return;
    _markedReadIds.add(msgId);

    WidgetsBinding.instance.addPostFrameCallback((_) async {
      try {
        await msgRef.update({'is_read': true});
        // Обнуляем unread_count только если последнее сообщение в комнате действительно входящее
        final roomRef = FirebaseFirestore.instance
            .collection('chat_rooms')
            .doc(widget.roomId);
        final roomSnap = await roomRef.get();
        final lastSender = roomSnap.data()?['last_sender']?.toString();
        final bool lastIsIncoming = _isClientChat
            ? (_clientPhone != null && lastSender == _clientPhone)
            : (lastSender != null && lastSender != _myPhone);
        if (lastIsIncoming && (roomSnap.data()?['unread_count'] as int? ?? 0) > 0) {
          await roomRef.update({'unread_count': 0});
        }
      } catch (_) {}
    });
  }

  void _editMessage(String messageId, String currentText) {
    final editController = TextEditingController(text: currentText);

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Редактировать сообщение'),
        content: TextField(
          controller: editController,
          maxLines: 3,
          autofocus: true,
          decoration: const InputDecoration(border: OutlineInputBorder()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Отмена'),
          ),
          ElevatedButton(
            onPressed: () async {
              final newText = editController.text.trim();
              if (newText.isEmpty || newText == currentText) {
                Navigator.pop(ctx);
                return;
              }
              Navigator.pop(ctx);
              try {
                await FirebaseFirestore.instance
                    .collection('chat_rooms')
                    .doc(widget.roomId)
                    .collection('messages')
                    .doc(messageId)
                    .update({
                  'text': newText,
                  'is_edited': true,
                  'edit_history': FieldValue.arrayUnion([
                    {'old_text': currentText, 'edited_at': DateTime.now()}
                  ]),
                });
              } catch (e) {
                debugPrint('Ошибка редактирования: $e');
              }
            },
            child: const Text('Сохранить'),
          ),
        ],
      ),
    );
  }

  void _showEditHistory(List<dynamic> history) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('История изменений', style: TextStyle(fontSize: 16)),
        content: SizedBox(
          width: double.maxFinite,
          child: ListView.builder(
            shrinkWrap: true,
            itemCount: history.length,
            itemBuilder: (context, index) {
              final item = history[index];
              final date =
                  (item['edited_at'] as Timestamp?)?.toDate() ?? DateTime.now();
              return ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(
                  item['old_text'] ?? '',
                  style: TextStyle(
                    decoration: TextDecoration.lineThrough,
                    color: context.appColors.textSecondary,
                  ),
                ),
                subtitle: Text(
                  DateFormat('dd.MM.yy HH:mm').format(date),
                  style: const TextStyle(fontSize: 10),
                ),
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Закрыть'),
          ),
        ],
      ),
    );
  }

  String _getFriendlyDate(DateTime date) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final yesterday = today.subtract(const Duration(days: 1));
    final targetDate = DateTime(date.year, date.month, date.day);
    if (targetDate == today) return 'СЕГОДНЯ';
    if (targetDate == yesterday) return 'ВЧЕРА';
    return DateFormat('dd MMMM yyyy').format(date).toUpperCase();
  }

  Widget _buildMediaContent(Map<String, dynamic> data, bool isDark) {
    final String driveFileId = (data['drive_file_id'] ?? '').toString().trim();
    final String mediaStatus = (data['media_status'] ?? '').toString();
    final String fileName = (data['file_name'] ?? 'Документ').toString();
    final String? mimeType = data['mime_type']?.toString();
    final int? fileSize = (data['file_size'] as num?)?.toInt();
    final bool isImage = data['is_image'] == true ||
        MediaService.isImageMimeOrName(mimeType, fileName);

    if (driveFileId.isNotEmpty) {
      if (isImage) {
        return Padding(
          padding: const EdgeInsets.only(bottom: 8.0),
          child: DriveImageWidget(
            fileId: driveFileId,
            width: 220,
            height: 165,
            fit: BoxFit.cover,
            thumbnail: true,
          ),
        );
      }
      return Padding(
        padding: const EdgeInsets.only(bottom: 8.0),
        child: DriveDocumentCard(
          fileId: driveFileId,
          fileName: fileName,
          fileSize: fileSize,
          mimeType: mimeType,
          isDark: isDark,
        ),
      );
    }

    if (mediaStatus == 'uploading' || mediaStatus == 'error') {
      return Padding(
        padding: const EdgeInsets.only(bottom: 8.0),
        child: MediaUploadStatusBox(
          status: mediaStatus,
          fileName: fileName,
          errorText: data['media_error']?.toString(),
          isDark: isDark,
        ),
      );
    }

    // Безопасная заглушка для старых тестовых сообщений с base64 (без декодирования)
    if (data['image_base64'] != null) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 6.0),
        child: Text(
          '(устаревшее вложение)',
          style: TextStyle(
            fontSize: 12,
            fontStyle: FontStyle.italic,
            color: context.appColors.textSecondary,
          ),
        ),
      );
    }

    return const SizedBox.shrink();
  }

  Widget _buildMessageBubble(
    Map<String, dynamic> data,
    String messageId,
    bool isRightSide,
    bool isExactMe,
    DateTime dt,
    bool isSending,
    bool isDark,
  ) {
    final bool showSenderName = (!isRightSide && widget.roomId.contains('team_')) ||
        (_isClientChat && isRightSide && !isExactMe);
    final bool isEdited = data['is_edited'] == true;
    final List<dynamic> editHistory = data['edit_history'] ?? [];

    final String rawText = (data['text'] ?? '').toString();
    final String fileName = (data['file_name'] ?? '').toString();
    final bool hasMedia = (data['drive_file_id'] ?? '').toString().isNotEmpty ||
        data['media_status'] != null ||
        data['image_base64'] != null;
    final bool isDefaultMediaCaption =
        rawText == '📷 Фотография' || (fileName.isNotEmpty && rawText == '📎 $fileName');
    final bool showText = rawText.isNotEmpty && !(hasMedia && isDefaultMediaCaption);

    return GestureDetector(
      onLongPress: isExactMe && !isSending && !hasMedia
          ? () => _editMessage(messageId, rawText)
          : null,
      onTap: () {
        if (isEdited) _showEditHistory(editHistory);
      },
      child: Align(
        alignment: isRightSide ? Alignment.centerRight : Alignment.centerLeft,
        child: Container(
          margin: EdgeInsets.only(
            left: isRightSide ? 50 : 10,
            right: isRightSide ? 10 : 50,
            top: 4,
            bottom: 4,
          ),
          padding: const EdgeInsets.all(12),
          constraints: BoxConstraints(
            maxWidth: (MediaQuery.sizeOf(context).width * 0.78).clamp(240.0, 560.0),
          ),
          decoration: BoxDecoration(
            color: isRightSide
                ? (isDark ? context.appColors.accent : context.appColors.accent.withOpacity(0.12))
                : (context.appColors.surfaceSubtle),
            borderRadius: BorderRadius.only(
              topLeft: const Radius.circular(16),
              topRight: const Radius.circular(16),
              bottomLeft: Radius.circular(isRightSide ? 16 : 4),
              bottomRight: Radius.circular(isRightSide ? 4 : 16),
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withOpacity(isDark ? 0.3 : 0.05),
                blurRadius: 2,
                offset: const Offset(0, 1),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment:
                isRightSide ? CrossAxisAlignment.end : CrossAxisAlignment.start,
            children: [
              if (showSenderName)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text(
                    data['sender_name'] ?? 'Коллега',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                      color: isDark ? Colors.lightBlue[200] : context.appColors.accent,
                    ),
                  ),
                ),
              _buildMediaContent(data, isDark),
              if (showText)
                Text(
                  rawText,
                  style: TextStyle(
                    fontSize: 15,
                    color: context.appColors.textPrimary,
                  ),
                ),
              const SizedBox(height: 4),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (isEdited)
                    Padding(
                      padding: const EdgeInsets.only(right: 4.0),
                      child: Text(
                        '(изм.)',
                        style: TextStyle(
                          fontSize: 10,
                          fontStyle: FontStyle.italic,
                          color: context.appColors.textSecondary,
                        ),
                      ),
                    ),
                  Text(
                    isSending ? 'Отправка...' : DateFormat('HH:mm').format(dt),
                    style: TextStyle(
                      fontSize: 10,
                      color: context.appColors.textSecondary,
                    ),
                  ),
                  if (isRightSide) ...[
                    const SizedBox(width: 4),
                    Icon(
                      isSending
                          ? Icons.access_time
                          : (data['is_read'] == true
                              ? Icons.done_all
                              : Icons.check),
                      size: 14,
                      color: isSending
                          ? context.appColors.textSecondary
                          : (data['is_read'] == true
                              ? (isDark ? Colors.lightBlueAccent : context.appColors.accentText)
                              : context.appColors.textSecondary),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPendingPreview(bool isDark) {
    final att = _pendingAttachment;
    if (att == null) return const SizedBox.shrink();

    return Container(
      margin: const EdgeInsets.only(bottom: 8.0, left: 8.0, right: 8.0),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: context.appColors.surfaceSubtle,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          if (att.isImage)
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Image.file(
                att.file,
                height: 56,
                width: 56,
                fit: BoxFit.cover,
              ),
            )
          else
            Container(
              height: 48,
              width: 48,
              decoration: BoxDecoration(
                color: context.appColors.warning.withOpacity(0.15),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(Icons.description, color: context.appColors.warning),
            ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  att.fileName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 13,
                    color: context.appColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  MediaService.formatFileSize(att.fileSize),
                  style: TextStyle(
                    fontSize: 11,
                    color: context.appColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            icon: const Icon(Icons.close, color: Colors.red),
            onPressed: () => setState(() => _pendingAttachment = null),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final c = context.appColors;
    final canSend =
        !_isSendingAction && (_controller.text.trim().isNotEmpty || _pendingAttachment != null);

    return Scaffold(
      backgroundColor: c.background,
      appBar: AppBar(
        title: _isSearching
            ? TextField(
                controller: _searchController,
                autofocus: true,
                style: TextStyle(color: c.textPrimary),
                decoration: InputDecoration(
                  hintText: 'Поиск по сообщениям...',
                  hintStyle: TextStyle(color: c.textSecondary),
                  filled: false,
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                  contentPadding: EdgeInsets.zero,
                ),
                onChanged: (val) =>
                    setState(() => _searchQuery = val.trim().toLowerCase()),
              )
            : Text(widget.targetName),
        actions: [
          IconButton(
            icon: Icon(_isSearching ? Icons.close : Icons.search),
            onPressed: () => setState(() {
              _isSearching = !_isSearching;
              if (!_isSearching) {
                _searchController.clear();
                _searchQuery = '';
              }
            }),
          ),
        ],
      ),
      body: ResponsiveBody(
        preset: ResponsivePreset.details,
        child: Column(
        children: [
          Expanded(
            child: StreamBuilder<QuerySnapshot>(
              stream: _messagesStream,
              builder: (context, snapshot) {
                if (!snapshot.hasData) {
                  return const Center(child: CircularProgressIndicator());
                }
                var messages = snapshot.data!.docs.toList();
                if (_searchQuery.isNotEmpty) {
                  messages = messages.where((doc) {
                    final d = doc.data() as Map<String, dynamic>;
                    final textMatch = (d['text'] ?? '')
                        .toString()
                        .toLowerCase()
                        .contains(_searchQuery);
                    final fileMatch = (d['file_name'] ?? '')
                        .toString()
                        .toLowerCase()
                        .contains(_searchQuery);
                    return textMatch || fileMatch;
                  }).toList();
                }
                if (messages.isEmpty) {
                  return Center(
                    child: Text(
                      _searchQuery.isNotEmpty
                          ? 'Ничего не найдено'
                          : 'Нет сообщений',
                      style: TextStyle(color: context.appColors.textSecondary),
                    ),
                  );
                }

                return ListView.builder(
                  reverse: true,
                  padding: const EdgeInsets.only(top: 10, bottom: 20),
                  itemCount: messages.length,
                  itemBuilder: (ctx, i) {
                    final data = messages[i].data() as Map<String, dynamic>;
                    final senderPhone = data['sender_phone']?.toString();
                    final bool isExactMe = senderPhone == _myPhone;
                    final bool isIncoming = _isClientChat
                        ? (_clientPhone != null
                            ? senderPhone == _clientPhone
                            : !isExactMe && senderPhone != 'admin')
                        : !isExactMe;
                    final bool isRightSide = !isIncoming;

                    final Timestamp? ts = data['created_at'] as Timestamp?;
                    final DateTime dt = ts?.toDate() ?? DateTime.now();
                    final bool isSending = ts == null;

                    _markMessageReadIfNeeded(
                      messages[i].reference,
                      messages[i].id,
                      isIncoming,
                      data,
                      isSending,
                    );

                    bool showDate = false;
                    if (i == messages.length - 1) {
                      showDate = true;
                    } else if (!isSending) {
                      final prevTs = (messages[i + 1].data()
                          as Map<String, dynamic>)['created_at'] as Timestamp?;
                      if (prevTs != null && prevTs.toDate().day != dt.day) {
                        showDate = true;
                      }
                    }

                    return Column(
                      children: [
                        if (showDate && !_isSearching)
                          Padding(
                            padding: const EdgeInsets.symmetric(
                              vertical: 16,
                              horizontal: 24,
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Divider(
                                    color: context.appColors.border,
                                    thickness: 1,
                                  ),
                                ),
                                Container(
                                  margin: const EdgeInsets.symmetric(
                                      horizontal: 12),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 4,
                                  ),
                                  decoration: BoxDecoration(
                                    color: context.appColors.surfaceSubtle,
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  child: Text(
                                    _getFriendlyDate(dt),
                                    style: TextStyle(
                                      color: context.appColors.textSecondary,
                                      fontSize: 11,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ),
                                Expanded(
                                  child: Divider(
                                    color: context.appColors.border,
                                    thickness: 1,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        _buildMessageBubble(
                          data,
                          messages[i].id,
                          isRightSide,
                          isExactMe,
                          dt,
                          isSending,
                          isDark,
                        ),
                      ],
                    );
                  },
                );
              },
            ),
          ),
          SafeArea(
            top: false,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8.0, vertical: 8.0),
              decoration: BoxDecoration(
                color: c.surface,
                border: Border(top: BorderSide(color: c.border, width: 1)),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _buildPendingPreview(isDark),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      IconButton(
                        icon: Icon(
                          Icons.attach_file,
                          color: c.textSecondary,
                        ),
                        tooltip: 'Прикрепить фото или документ',
                        onPressed: _showAttachmentPicker,
                      ),
                      Expanded(
                        child: TextField(
                          controller: _controller,
                          style: TextStyle(color: c.textPrimary),
                          decoration: InputDecoration(
                            hintText: _pendingAttachment != null
                                ? 'Подпись к файлу...'
                                : 'Сообщение...',
                            hintStyle: TextStyle(color: c.textSecondary),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(22),
                              borderSide: BorderSide(color: c.border),
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(22),
                              borderSide: BorderSide(color: c.border),
                            ),
                            focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(22),
                              borderSide: BorderSide(color: c.accent, width: 1.4),
                            ),
                            filled: true,
                            fillColor: c.surfaceSubtle,
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 10,
                            ),
                          ),
                          maxLines: 3,
                          minLines: 1,
                          textCapitalization: TextCapitalization.sentences,
                          onChanged: (_) => setState(() {}),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        margin: const EdgeInsets.only(bottom: 2),
                        decoration: BoxDecoration(
                          color: canSend ? c.accent : c.surfaceSubtle,
                          shape: BoxShape.circle,
                          border: canSend ? null : Border.all(color: c.border),
                        ),
                        child: IconButton(
                          icon: Icon(
                            Icons.send_rounded,
                            color: canSend ? Colors.white : c.textSecondary,
                          ),
                          onPressed: canSend ? _sendMessage : null,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
      ),
    );
  }
}
