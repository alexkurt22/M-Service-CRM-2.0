import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:googleapis_auth/auth_io.dart';
import 'package:http/http.dart' as http;

class PushService {
  // 1. Отправка конкретному клиенту
  static Future<String> sendPushToToken(String token, String title, String body) async {
    try {
      final jsonString = await rootBundle.loadString('assets/firebase_credentials.json');
      final Map<String, dynamic> account = jsonDecode(jsonString);
      
      // 🔥 Восстанавливаем переносы строк для валидности ключа
      account['private_key'] = (account['private_key'] as String).replaceAll(r'\n', '\n');
      
      final accountCredentials = ServiceAccountCredentials.fromJson(account);
      final scopes = ['https://www.googleapis.com/auth/firebase.messaging'];
      final client = await clientViaServiceAccount(accountCredentials, scopes);
      final projectId = account['project_id'];

      final url = 'https://fcm.googleapis.com/v1/projects/$projectId/messages:send';
      final payload = {
        'message': {
          'token': token,
          'notification': { 'title': title, 'body': body },
          'android': {
            'priority': 'high',
            'notification': { 'sound': 'default', 'default_vibrate_timings': true, 'default_sound': true }
          }
        }
      };

      final response = await client.post(
        Uri.parse(url),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode(payload),
      );
      client.close();
      return response.statusCode == 200 ? 'Успех (200)' : 'Ошибка: ${response.statusCode} ${response.body}';
    } catch (e) {
      return 'Сбой: $e';
    }
  }

  // 2. Рассылка всем сотрудникам (ДЛЯ КОМАНДНОГО ЧАТА И НОВЫХ ЗАКАЗОВ)
  static Future<String> sendPushToAdmins(String title, String body) async {
    try {
      final jsonString = await rootBundle.loadString('assets/firebase_credentials.json');
      final Map<String, dynamic> account = jsonDecode(jsonString);
      
      // 🔥 Восстанавливаем переносы строк
      account['private_key'] = (account['private_key'] as String).replaceAll(r'\n', '\n');
      
      final accountCredentials = ServiceAccountCredentials.fromJson(account);
      final scopes = ['https://www.googleapis.com/auth/firebase.messaging'];
      final client = await clientViaServiceAccount(accountCredentials, scopes);
      final projectId = account['project_id'];

      final url = 'https://fcm.googleapis.com/v1/projects/$projectId/messages:send';
      final payload = {
        'message': {
          'topic': 'admins', // Топик, на который подписаны сотрудники в Dashboard
          'notification': { 'title': title, 'body': body },
          'android': {
            'priority': 'high',
            'notification': { 'sound': 'default', 'default_vibrate_timings': true, 'default_sound': true }
          }
        }
      };

      final response = await client.post(
        Uri.parse(url),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode(payload),
      );
      client.close();
      return response.statusCode == 200 ? 'Успех (200)' : 'Ошибка: ${response.statusCode} ${response.body}';
    } catch (e) {
      return 'Сбой: $e';
    }
  }
}
