part of '../main.dart';

class Section11CoachService {
  static const _maxRetryTokens = 3200;

  static Future<String> testConnection({
    required LlmSettings settings,
  }) async {
    _ensureApiKey(settings);

    const openAiPing = Section11PromptPackage(
      systemPrompt: 'You are a connection test assistant. Reply with pong only.',
      userPrompt: 'Reply with pong only.',
      maxTokens: 60,
    );
    const googlePing = Section11PromptPackage(
      systemPrompt: '你是连接测试助手。只回复 pong。',
      userPrompt: '只回复 pong',
      maxTokens: 60,
    );

    return _runTextGeneration(
      settings: settings,
      prompt: settings.provider == LlmProvider.google ? googlePing : openAiPing,
    );
  }

  static Future<String> analyzeRecentRides({
    required LlmSettings settings,
    required UserProfile profile,
    required List<RideAnalysis> rides,
  }) async {
    _ensureApiKey(settings);
    if (rides.isEmpty) {
      throw const Section11LlmException('暂无训练数据可供分析。');
    }

    return _runTextGeneration(
      settings: settings,
      prompt: Section11PromptBuilder.recentRides(
        profile: profile,
        rides: rides,
      ),
    );
  }

  static Future<String> analyzeRide({
    required LlmSettings settings,
    required UserProfile profile,
    required RideAnalysis ride,
    required List<RideAnalysis> recentRides,
  }) async {
    _ensureApiKey(settings);

    return _runTextGeneration(
      settings: settings,
      prompt: Section11PromptBuilder.singleRide(
        profile: profile,
        ride: ride,
        recentRides: recentRides,
      ),
    );
  }

  static void _ensureApiKey(LlmSettings settings) {
    if (settings.apiKey.trim().isEmpty) {
      throw const Section11LlmException('请先在设置里填写 LLM 的 API Key。');
    }
  }

  static Future<String> _runTextGeneration({
    required LlmSettings settings,
    required Section11PromptPackage prompt,
  }) async {
    try {
      switch (settings.provider) {
        case LlmProvider.google:
          return await _callGoogle(
            settings: settings,
            prompt: prompt,
          );
        case LlmProvider.openai:
        case LlmProvider.qwen:
        case LlmProvider.litellm:
          return await _callOpenAiCompatible(
            settings: settings,
            prompt: prompt,
          );
      }
    } on _Section11TruncatedResponseException {
      if (prompt.maxTokens >= _maxRetryTokens) {
        throw const Section11LlmException('AI 分析内容过长被截断，请稍后重试。');
      }

      final retriedPrompt = prompt.copyWith(
        maxTokens: math.min(prompt.maxTokens * 2, _maxRetryTokens),
      );

      switch (settings.provider) {
        case LlmProvider.google:
          return _callGoogle(
            settings: settings,
            prompt: retriedPrompt,
          );
        case LlmProvider.openai:
        case LlmProvider.qwen:
        case LlmProvider.litellm:
          return _callOpenAiCompatible(
            settings: settings,
            prompt: retriedPrompt,
          );
      }
    }
  }

  static Future<String> _callOpenAiCompatible({
    required LlmSettings settings,
    required Section11PromptPackage prompt,
  }) async {
    final baseUrl = settings.baseUrl.trim();
    if (baseUrl.isEmpty) {
      throw const Section11LlmException('请先填写 Base URL。');
    }

    final endpoint = _openAiCompatibleEndpoint(baseUrl);
    final body = {
      'model': settings.model,
      'messages': [
        {'role': 'system', 'content': prompt.systemPrompt},
        {'role': 'user', 'content': prompt.userPrompt},
      ],
      'temperature': 0.2,
      'max_tokens': prompt.maxTokens,
    };

    final data = await _postJson(
      uri: endpoint,
      headers: {
        'Authorization': 'Bearer ${settings.apiKey}',
        'Content-Type': 'application/json',
      },
      body: body,
    );

    final choices = data['choices'];
    if (choices is! List || choices.isEmpty) {
      throw const Section11LlmException('模型返回内容为空。');
    }

    final firstChoice = choices.first;
    final message = firstChoice['message'];
    final content = message is Map<String, dynamic> ? message['content'] : null;
    final normalized = _normalizeOpenAiContent(content);
    if (normalized.isEmpty) {
      throw const Section11LlmException('模型返回了空结果，请稍后重试。');
    }
    final finishReason = firstChoice['finish_reason']?.toString().toLowerCase();
    if (finishReason == 'length') {
      throw const _Section11TruncatedResponseException();
    }
    return normalized;
  }

  static Future<String> _callGoogle({
    required LlmSettings settings,
    required Section11PromptPackage prompt,
  }) async {
    final baseUrl = settings.baseUrl.trim().isEmpty
        ? settings.provider.defaultBaseUrl
        : settings.baseUrl.trim();
    final endpoint = _googleEndpoint(
      baseUrl: baseUrl,
      model: settings.model,
      apiKey: settings.apiKey,
    );

    final body = {
      'systemInstruction': {
        'parts': [
          {'text': prompt.systemPrompt},
        ],
      },
      'contents': [
        {
          'role': 'user',
          'parts': [
            {'text': prompt.userPrompt},
          ],
        },
      ],
      'generationConfig': {
        'temperature': 0.2,
        'maxOutputTokens': prompt.maxTokens,
      },
    };

    final data = await _postJson(
      uri: endpoint,
      headers: {'Content-Type': 'application/json'},
      body: body,
    );

    final candidates = data['candidates'];
    if (candidates is! List || candidates.isEmpty) {
      throw const Section11LlmException('Google 模型返回内容为空。');
    }

    final firstCandidate = candidates.first;
    final content = firstCandidate['content'];
    final parts = content is Map<String, dynamic> ? content['parts'] : null;
    if (parts is! List || parts.isEmpty) {
      throw const Section11LlmException('Google 模型返回了空结果。');
    }

    final text = parts
        .map((part) => part is Map<String, dynamic> ? part['text'] : null)
        .whereType<String>()
        .join('\n')
        .trim();
    if (text.isEmpty) {
      throw const Section11LlmException('Google 模型返回了空结果。');
    }
    final finishReason = firstCandidate['finishReason']?.toString().toUpperCase();
    if (finishReason == 'MAX_TOKENS') {
      throw const _Section11TruncatedResponseException();
    }
    return text;
  }

  static Future<Map<String, dynamic>> _postJson({
    required Uri uri,
    required Map<String, String> headers,
    required Map<String, dynamic> body,
  }) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 20);
    try {
      final request = await client.postUrl(uri).timeout(
            const Duration(seconds: 20),
          );
      headers.forEach(request.headers.set);
      request.add(utf8.encode(jsonEncode(body)));
      final response = await request.close().timeout(
            const Duration(seconds: 60),
          );
      final responseText = await utf8.decodeStream(response);
      final decoded =
          responseText.isEmpty ? <String, dynamic>{} : jsonDecode(responseText);

      if (response.statusCode < 200 || response.statusCode >= 300) {
        final message = decoded is Map<String, dynamic>
            ? _extractErrorMessage(decoded)
            : '请求失败（HTTP ${response.statusCode}）';
        throw Section11LlmException(message);
      }

      if (decoded is! Map<String, dynamic>) {
        throw const Section11LlmException('模型响应格式异常。');
      }
      return decoded;
    } on SocketException {
      throw const Section11LlmException('网络连接失败，请检查 Base URL 和网络状态。');
    } on HandshakeException {
      throw const Section11LlmException('TLS 握手失败，请检查 Base URL 是否正确。');
    } on HttpException catch (error) {
      throw Section11LlmException('请求失败：${error.message}');
    } on FormatException {
      throw const Section11LlmException('模型响应不是合法 JSON。');
    } on TimeoutException {
      throw const Section11LlmException('请求超时，请稍后重试。');
    } finally {
      client.close(force: true);
    }
  }

  static String _extractErrorMessage(Map<String, dynamic> data) {
    final error = data['error'];
    if (error is Map<String, dynamic>) {
      final message = error['message'];
      if (message is String && message.trim().isNotEmpty) {
        return message.trim();
      }
    }
    final message = data['message'];
    if (message is String && message.trim().isNotEmpty) {
      return message.trim();
    }
    return '模型请求失败。';
  }

  static Uri _openAiCompatibleEndpoint(String baseUrl) {
    final trimmed = baseUrl.replaceFirst(RegExp(r'/*$'), '');
    if (trimmed.endsWith('/chat/completions')) {
      return Uri.parse(trimmed);
    }
    if (trimmed.endsWith('/v1')) {
      return Uri.parse('$trimmed/chat/completions');
    }
    return Uri.parse('$trimmed/v1/chat/completions');
  }

  static Uri _googleEndpoint({
    required String baseUrl,
    required String model,
    required String apiKey,
  }) {
    final trimmed = baseUrl.replaceFirst(RegExp(r'/*$'), '');
    final endpoint = trimmed.contains(':generateContent')
        ? trimmed
        : trimmed.endsWith('/v1beta')
            ? '$trimmed/models/$model:generateContent'
            : '$trimmed/v1beta/models/$model:generateContent';
    final uri = Uri.parse(endpoint);
    final query = Map<String, String>.from(uri.queryParameters);
    query['key'] = apiKey;
    return uri.replace(queryParameters: query);
  }

  static String _normalizeOpenAiContent(dynamic content) {
    if (content is String) {
      return content.trim();
    }
    if (content is List) {
      return content
          .map((item) {
            if (item is Map<String, dynamic> && item['type'] == 'text') {
              return item['text'] as String?;
            }
            return null;
          })
          .whereType<String>()
          .join('\n')
          .trim();
    }
    return '';
  }
}

class _Section11TruncatedResponseException implements Exception {
  const _Section11TruncatedResponseException();
}
