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
import '../utils/chat_helper.dart';
import '../utils/phone_helper.dart';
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
  final ScrollController _scrollController = ScrollController();
  final ImagePicker _imagePicker = ImagePicker();

  String? _myPhone;
  String _myName = 'Сотрудник';
  String? _clientPhone;

  bool _isSearching = false;
  String _searchQuery = '';
  DateTime? _selectedDate;
  int _currentMatchCursor = 0;
  String? _focusedMessageId;
  final GlobalKey _focusedMessageKey = GlobalKey();
  int? _minBuiltIndex;
  int? _maxBuiltIndex;
  int _scrollJumpNonce = 0;

  bool _isSendingAction = false;
  _PendingAttachment? _pendingAttachment;

  // Защита от повторных записей is_read при каждом скролле
  final Set<String> _markedReadIds = {};
  bool _isResettingRoomUnread = false;
  late Stream<QuerySnapshot> _messagesStream;

  bool get _isClientChat => widget.roomId.startsWith('private_');

  String get _myNormPhone {
    final raw = (_myPhone ?? '').trim();
    if (raw.isEmpty) return '';
    return normalizeTmPhone(raw) ?? raw;
  }

  String _normPhone(String? raw) {
    final s = (raw ?? '').trim();
    if (s.isEmpty) return '';
    return normalizeTmPhone(s) ?? s;
  }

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
    if (_isClientChat) {
      final parsedClient = extractClientPhoneFromRoom(
        const <String, dynamic>{},
        roomId: widget.roomId,
      );
      if (parsedClient.isNotEmpty) {
        _clientPhone = parsedClient;
      }
    }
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
    _scrollController.dispose();
    super.dispose();
  }

  bool _isSameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  bool _matchesQuery(Map<String, dynamic> data, String query) {
    if (query.isEmpty) return false;
    final text = (data['text'] ?? '').toString().toLowerCase();
    final fileName = (data['file_name'] ?? '').toString().toLowerCase();
    return text.contains(query) || fileName.contains(query);
  }

  DateTime? _findNearestDateWithMessages(
    List<QueryDocumentSnapshot> allDocs,
    DateTime targetDate,
  ) {
    DateTime? nearest;
    int? bestDiffDays;
    final targetDay = DateTime(targetDate.year, targetDate.month, targetDate.day);
    for (final doc in allDocs) {
      final ts = (doc.data() as Map<String, dynamic>)['created_at'] as Timestamp?;
      if (ts == null) continue;
      final dt = ts.toDate();
      final day = DateTime(dt.year, dt.month, dt.day);
      final diff = (day.difference(targetDay).inDays).abs();
      if (bestDiffDays == null || diff < bestDiffDays) {
        bestDiffDays = diff;
        nearest = day;
      }
    }
    return nearest;
  }

  Future<void> _pickSearchDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _selectedDate ?? now,
      firstDate: DateTime(2022, 1, 1),
      lastDate: DateTime(now.year, now.month, now.day).add(const Duration(days: 1)),
      helpText: 'Перейти к дате переписки',
      cancelText: 'Отмена',
      confirmText: 'Выбрать',
    );
    if (picked == null || !mounted) return;
    setState(() {
      _isSearching = true;
      _selectedDate = DateTime(picked.year, picked.month, picked.day);
      _currentMatchCursor = 0;
      _focusedMessageId = null;
    });
  }

  void _closeSearch() {
    setState(() {
      _isSearching = false;
      _searchController.clear();
      _searchQuery = '';
      _selectedDate = null;
      _currentMatchCursor = 0;
      _focusedMessageId = null;
    });
  }

  void _scrollToMatchedMessage(int targetIndex, int totalCount, String messageId) {
    final nonce = ++_scrollJumpNonce;
    setState(() {
      _focusedMessageId = messageId;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _ensureTargetVisible(targetIndex, totalCount, nonce, 0);
    });
  }

  void _ensureTargetVisible(
    int targetIndex,
    int totalCount,
    int nonce,
    int attempt,
  ) {
    if (!mounted || nonce != _scrollJumpNonce) return;
    final targetCtx = _focusedMessageKey.currentContext;
    if (targetCtx != null) {
      Scrollable.ensureVisible(
        targetCtx,
        duration: const Duration(milliseconds: 240),
        curve: Curves.easeOutCubic,
        alignment: 0.5,
      );
      return;
    }
    if (!_scrollController.hasClients || attempt >= 8) return;
    final pos = _scrollController.position;
    final maxExtent = pos.maxScrollExtent;
    if (maxExtent <= 0) return;

    double nextOffset;
    if (attempt == 0) {
      final ratio = totalCount <= 1 ? 0.0 : targetIndex / (totalCount - 1);
      nextOffset = (ratio * maxExtent).clamp(0.0, maxExtent);
    } else if (_minBuiltIndex != null && _maxBuiltIndex != null) {
      final step = (pos.viewportDimension * 0.85).clamp(180.0, 900.0);
      if (targetIndex > _maxBuiltIndex!) {
        nextOffset = (pos.pixels + step).clamp(0.0, maxExtent);
      } else if (targetIndex < _minBuiltIndex!) {
        nextOffset = (pos.pixels - step).clamp(0.0, maxExtent);
      } else {
        return;
      }
      if ((nextOffset - pos.pixels).abs() < 1.0) return;
    } else {
      return;
    }

    _minBuiltIndex = null;
    _maxBuiltIndex = null;
    _scrollController.jumpTo(nextOffset);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _ensureTargetVisible(targetIndex, totalCount, nonce, attempt + 1);
    });
  }

  Widget _buildHighlightedText(
    String text,
    String query,
    TextStyle baseStyle,
    bool isFocusedMatch,
    bool isDark,
  ) {
    if (query.isEmpty) {
      return Text(text, style: baseStyle);
    }
    final c = context.appColors;
    final lowerText = text.toLowerCase();
    final lowerQuery = query.toLowerCase();
    final List<TextSpan> spans = [];
    int start = 0;

    while (true) {
      final idx = lowerText.indexOf(lowerQuery, start);
      if (idx < 0) {
        if (start < text.length) {
          spans.add(TextSpan(text: text.substring(start)));
        }
        break;
      }
      if (idx > start) {
        spans.add(TextSpan(text: text.substring(start, idx)));
      }
      spans.add(
        TextSpan(
          text: text.substring(idx, idx + query.length),
          style: TextStyle(
            backgroundColor: isFocusedMatch
                ? c.warning
                : c.warning.withOpacity(isDark ? 0.45 : 0.35),
            color: isFocusedMatch ? Colors.black87 : baseStyle.color,
            fontWeight: FontWeight.w700,
          ),
        ),
      );
      start = idx + query.length;
    }

    return Text.rich(TextSpan(style: baseStyle, children: spans));
  }

  Widget _buildSearchNavigationBar({
    required List<int> matchIndices,
    required List<QueryDocumentSnapshot> displayedMessages,
    required int activeMatchPos,
  }) {
    final c = context.appColors;
    final hasMatches = matchIndices.isNotEmpty;

    void stepMatch(int delta) {
      if (!hasMatches) return;
      final nextPos = (activeMatchPos + delta) % matchIndices.length;
      final normalizedPos = nextPos < 0 ? nextPos + matchIndices.length : nextPos;
      final msgIdx = matchIndices[normalizedPos];
      setState(() => _currentMatchCursor = normalizedPos);
      _scrollToMatchedMessage(
        msgIdx,
        displayedMessages.length,
        displayedMessages[msgIdx].id,
      );
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: c.surface,
        border: Border(bottom: BorderSide(color: c.border, width: 1)),
      ),
      child: Row(
        children: [
          if (_selectedDate != null)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: InkWell(
                borderRadius: BorderRadius.circular(16),
                onTap: _pickSearchDate,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: c.accent.withOpacity(0.12),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: c.accent.withOpacity(0.35)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.calendar_today_rounded,
                          size: 13, color: c.accentText),
                      const SizedBox(width: 5),
                      Text(
                        DateFormat('dd.MM.yyyy').format(_selectedDate!),
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: c.accentText,
                        ),
                      ),
                      const SizedBox(width: 4),
                      GestureDetector(
                        onTap: () => setState(() {
                          _selectedDate = null;
                          _currentMatchCursor = 0;
                          _focusedMessageId = null;
                        }),
                        child: Icon(Icons.close_rounded,
                            size: 15, color: c.accentText),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          Expanded(
            child: Text(
              _searchQuery.isNotEmpty
                  ? (hasMatches
                      ? '${activeMatchPos + 1} из ${matchIndices.length}'
                      : '0 из 0')
                  : 'Сообщений за день: ${displayedMessages.length}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: _searchQuery.isNotEmpty && !hasMatches
                    ? c.danger
                    : c.textSecondary,
              ),
            ),
          ),
          if (_searchQuery.isNotEmpty) ...[
            IconButton(
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
              tooltip: 'Предыдущее совпадение (старше)',
              icon: Icon(
                Icons.keyboard_arrow_up_rounded,
                color: hasMatches ? c.textPrimary : c.textSecondary.withOpacity(0.4),
              ),
              onPressed: hasMatches ? () => stepMatch(1) : null,
            ),
            IconButton(
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
              tooltip: 'Следующее совпадение (новее)',
              icon: Icon(
                Icons.keyboard_arrow_down_rounded,
                color: hasMatches ? c.textPrimary : c.textSecondary.withOpacity(0.4),
              ),
              onPressed: hasMatches ? () => stepMatch(-1) : null,
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _loadMyData() async {
    final prefs = await SharedPreferences.getInstance();
    final rawPhone = (prefs.getString('employee_phone') ?? '').trim();
    final phone = _normPhone(rawPhone);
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
        final roomData = roomSnap.data() ?? const <String, dynamic>{};
        final extracted =
            extractClientPhoneFromRoom(roomData, roomId: widget.roomId);
        if (extracted.isNotEmpty && mounted) {
          setState(() => _clientPhone = extracted);
        }
      } catch (_) {}
    }

    // Сбрасываем непрочитанный счётчик комнаты сразу при открытии чата,
    // даже если сотрудник только прочитал сообщения и вышел без ответа.
    await _resetRoomUnreadIfIncoming();
  }

  Future<void> _resetRoomUnreadIfIncoming() async {
    if (_isResettingRoomUnread) return;
    _isResettingRoomUnread = true;
    try {
      final roomRef = FirebaseFirestore.instance
          .collection('chat_rooms')
          .doc(widget.roomId);
      final roomSnap = await roomRef.get();
      if (!roomSnap.exists || roomSnap.data() == null) return;
      final roomData = roomSnap.data()!;

      final int unread = (roomData['unread_count'] as num?)?.toInt() ?? 0;
      if (unread <= 0) return;

      final String lastSenderRaw = (roomData['last_sender'] ?? '').toString();
      final String lastSenderNorm = _normPhone(lastSenderRaw);
      final String myNorm = _myNormPhone;

      bool lastIsIncoming;
      if (_isClientChat) {
        final String clientNorm = _normPhone(_clientPhone).isNotEmpty
            ? _normPhone(_clientPhone)
            : extractClientPhoneFromRoom(roomData, roomId: widget.roomId);
        if (clientNorm.isNotEmpty) {
          lastIsIncoming = lastSenderNorm == clientNorm;
        } else {
          lastIsIncoming = lastSenderNorm.isNotEmpty &&
              lastSenderNorm != 'admin' &&
              lastSenderNorm != myNorm;
        }
      } else {
        lastIsIncoming = lastSenderNorm.isNotEmpty &&
            (myNorm.isEmpty || lastSenderNorm != myNorm);
      }

      if (lastIsIncoming) {
        await roomRef.update({'unread_count': 0});
      }
    } catch (_) {
    } finally {
      _isResettingRoomUnread = false;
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
        await _resetRoomUnreadIfIncoming();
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
    bool isDark, {
    bool isSearchMatch = false,
    bool isFocusedMatch = false,
  }) {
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
          key: isFocusedMatch ? _focusedMessageKey : null,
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
            border: isFocusedMatch
                ? Border.all(color: context.appColors.warning, width: 2)
                : isSearchMatch
                    ? Border.all(
                        color: context.appColors.warning.withOpacity(0.65),
                        width: 1.2,
                      )
                    : null,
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
                _buildHighlightedText(
                  rawText,
                  _searchQuery,
                  TextStyle(
                    fontSize: 15,
                    color: context.appColors.textPrimary,
                  ),
                  isFocusedMatch,
                  isDark,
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
                onChanged: (val) => setState(() {
                  _searchQuery = val.trim().toLowerCase();
                  _currentMatchCursor = 0;
                  _focusedMessageId = null;
                }),
              )
            : Text(widget.targetName),
        actions: [
          IconButton(
            icon: Icon(
              Icons.calendar_month_rounded,
              color: _selectedDate != null ? c.accent : null,
            ),
            tooltip: 'Фильтр по дате',
            onPressed: _pickSearchDate,
          ),
          IconButton(
            icon: Icon(_isSearching ? Icons.close_rounded : Icons.search_rounded),
            tooltip: _isSearching ? 'Закрыть поиск' : 'Поиск по чату',
            onPressed: () {
              if (_isSearching) {
                _closeSearch();
              } else {
                setState(() => _isSearching = true);
              }
            },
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
                final allMessages = snapshot.data!.docs;
                final displayedMessages = _selectedDate == null
                    ? allMessages
                    : allMessages.where((doc) {
                        final ts = (doc.data()
                                as Map<String, dynamic>)['created_at']
                            as Timestamp?;
                        if (ts == null) return false;
                        return _isSameDay(ts.toDate(), _selectedDate!);
                      }).toList();

                final List<int> matchIndices = [];
                if (_searchQuery.isNotEmpty) {
                  for (int i = 0; i < displayedMessages.length; i++) {
                    final d =
                        displayedMessages[i].data() as Map<String, dynamic>;
                    if (_matchesQuery(d, _searchQuery)) {
                      matchIndices.add(i);
                    }
                  }
                }

                final int activeMatchPos = matchIndices.isEmpty
                    ? 0
                    : _currentMatchCursor.clamp(0, matchIndices.length - 1);
                final String? activeMatchId = matchIndices.isEmpty
                    ? null
                    : (_focusedMessageId != null &&
                            matchIndices.any((idx) =>
                                displayedMessages[idx].id == _focusedMessageId)
                        ? _focusedMessageId
                        : displayedMessages[matchIndices[activeMatchPos]].id);

                final bool showSearchBar =
                    _searchQuery.isNotEmpty || _selectedDate != null;

                if (allMessages.isEmpty) {
                  return Center(
                    child: Text(
                      'Нет сообщений',
                      style: TextStyle(color: context.appColors.textSecondary),
                    ),
                  );
                }

                if (displayedMessages.isEmpty && _selectedDate != null) {
                  final nearestDate = _findNearestDateWithMessages(
                      allMessages, _selectedDate!);
                  return Column(
                    children: [
                      _buildSearchNavigationBar(
                        matchIndices: matchIndices,
                        displayedMessages: displayedMessages,
                        activeMatchPos: activeMatchPos,
                      ),
                      Expanded(
                        child: Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24.0),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.event_busy_rounded,
                                    size: 48, color: c.textSecondary),
                                const SizedBox(height: 12),
                                Text(
                                  'Нет сообщений за ${DateFormat('dd.MM.yyyy').format(_selectedDate!)}',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    color: c.textPrimary,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                const SizedBox(height: 12),
                                if (nearestDate != null)
                                  OutlinedButton.icon(
                                    icon: const Icon(Icons.history_rounded,
                                        size: 18),
                                    label: Text(
                                      'Ближайший день: ${DateFormat('dd.MM.yyyy').format(nearestDate)}',
                                    ),
                                    onPressed: () => setState(() {
                                      _selectedDate = nearestDate;
                                      _currentMatchCursor = 0;
                                      _focusedMessageId = null;
                                    }),
                                  ),
                                TextButton(
                                  onPressed: () => setState(() {
                                    _selectedDate = null;
                                    _currentMatchCursor = 0;
                                    _focusedMessageId = null;
                                  }),
                                  child: const Text('Показать всю переписку'),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  );
                }

                return Column(
                  children: [
                    if (showSearchBar)
                      _buildSearchNavigationBar(
                        matchIndices: matchIndices,
                        displayedMessages: displayedMessages,
                        activeMatchPos: activeMatchPos,
                      ),
                    Expanded(
                      child: ListView.builder(
                        controller: _scrollController,
                        reverse: true,
                        cacheExtent: 1200,
                        padding: const EdgeInsets.only(top: 10, bottom: 20),
                        itemCount: displayedMessages.length,
                        itemBuilder: (ctx, i) {
                          if (_minBuiltIndex == null || i < _minBuiltIndex!) {
                            _minBuiltIndex = i;
                          }
                          if (_maxBuiltIndex == null || i > _maxBuiltIndex!) {
                            _maxBuiltIndex = i;
                          }

                          final data = displayedMessages[i].data()
                              as Map<String, dynamic>;
                          final senderNorm =
                              _normPhone(data['sender_phone']?.toString());
                          final myNorm = _myNormPhone;
                          final clientNorm = _normPhone(_clientPhone);
                          final bool isExactMe =
                              myNorm.isNotEmpty && senderNorm == myNorm;
                          final bool isIncoming = _isClientChat
                              ? (clientNorm.isNotEmpty
                                  ? senderNorm == clientNorm
                                  : !isExactMe && senderNorm != 'admin')
                              : !isExactMe;
                          final bool isRightSide = !isIncoming;

                          final Timestamp? ts = data['created_at'] as Timestamp?;
                          final DateTime dt = ts?.toDate() ?? DateTime.now();
                          final bool isSending = ts == null;

                          _markMessageReadIfNeeded(
                            displayedMessages[i].reference,
                            displayedMessages[i].id,
                            isIncoming,
                            data,
                            isSending,
                          );

                          bool showDate = false;
                          if (i == displayedMessages.length - 1) {
                            showDate = true;
                          } else if (!isSending) {
                            final prevTs = (displayedMessages[i + 1].data()
                                    as Map<String, dynamic>)['created_at']
                                as Timestamp?;
                            if (prevTs != null &&
                                !_isSameDay(prevTs.toDate(), dt)) {
                              showDate = true;
                            }
                          }

                          final bool isMatch = _searchQuery.isNotEmpty &&
                              _matchesQuery(data, _searchQuery);
                          final bool isFocused = isMatch &&
                              activeMatchId == displayedMessages[i].id;

                          return Column(
                            children: [
                              if (showDate)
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
                                          borderRadius:
                                              BorderRadius.circular(12),
                                        ),
                                        child: Text(
                                          _getFriendlyDate(dt),
                                          style: TextStyle(
                                            color:
                                                context.appColors.textSecondary,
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
                                displayedMessages[i].id,
                                isRightSide,
                                isExactMe,
                                dt,
                                isSending,
                                isDark,
                                isSearchMatch: isMatch,
                                isFocusedMatch: isFocused,
                              ),
                            ],
                          );
                        },
                      ),
                    ),
                  ],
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
