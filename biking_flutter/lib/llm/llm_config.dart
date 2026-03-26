part of '../main.dart';

enum LlmProvider {
  openai,
  google,
  qwen,
  litellm;

  String get label {
    switch (this) {
      case LlmProvider.openai:
        return 'OpenAI';
      case LlmProvider.google:
        return 'Google';
      case LlmProvider.qwen:
        return 'Qwen';
      case LlmProvider.litellm:
        return 'LiteLLM';
    }
  }

  String get storageValue {
    switch (this) {
      case LlmProvider.openai:
        return 'openai';
      case LlmProvider.google:
        return 'google';
      case LlmProvider.qwen:
        return 'qwen';
      case LlmProvider.litellm:
        return 'litellm';
    }
  }

  String get defaultModel {
    switch (this) {
      case LlmProvider.openai:
        return 'gpt-4.1-mini';
      case LlmProvider.google:
        return 'gemini-2.5-pro';
      case LlmProvider.qwen:
        return 'qwen-max';
      case LlmProvider.litellm:
        return 'gemini-3.1-pro-preview';
    }
  }

  String get defaultBaseUrl {
    switch (this) {
      case LlmProvider.openai:
        return 'https://api.openai.com/v1';
      case LlmProvider.google:
        return 'https://generativelanguage.googleapis.com';
      case LlmProvider.qwen:
        return 'https://dashscope.aliyuncs.com/compatible-mode/v1';
      case LlmProvider.litellm:
        return '';
    }
  }

  static LlmProvider fromStorageValue(String? value) {
    return LlmProvider.values.firstWhere(
      (provider) => provider.storageValue == value,
      orElse: () => LlmProvider.openai,
    );
  }
}

class LlmSettings {
  const LlmSettings({
    required this.provider,
    required this.model,
    required this.apiKey,
    required this.baseUrl,
  });

  final LlmProvider provider;
  final String model;
  final String apiKey;
  final String baseUrl;

  factory LlmSettings.defaults() {
    return LlmSettings(
      provider: LlmProvider.openai,
      model: LlmProvider.openai.defaultModel,
      apiKey: '',
      baseUrl: LlmProvider.openai.defaultBaseUrl,
    );
  }

  LlmSettings copyWith({
    LlmProvider? provider,
    String? model,
    String? apiKey,
    String? baseUrl,
  }) {
    return LlmSettings(
      provider: provider ?? this.provider,
      model: model ?? this.model,
      apiKey: apiKey ?? this.apiKey,
      baseUrl: baseUrl ?? this.baseUrl,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'provider': provider.storageValue,
      'model': model,
      'apiKey': apiKey,
      'baseUrl': baseUrl,
    };
  }

  factory LlmSettings.fromJson(Map<String, dynamic> json) {
    final provider = LlmProvider.fromStorageValue(json['provider'] as String?);
    return LlmSettings(
      provider: provider,
      model: json['model'] as String? ?? provider.defaultModel,
      apiKey: json['apiKey'] as String? ?? '',
      baseUrl: json['baseUrl'] as String? ?? provider.defaultBaseUrl,
    );
  }
}

class Section11LlmException implements Exception {
  const Section11LlmException(this.message);

  final String message;

  @override
  String toString() => message;
}
