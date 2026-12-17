import 'dart:convert';

import 'package:flutter/foundation.dart';

/// Which wire protocol a provider speaks.
enum ProviderKind { openai, anthropic, gemini }

/// Which API an OpenAI-style provider speaks: the classic Chat Completions ("/chat/completions") or the newer
/// Responses API ("/responses"). Other provider kinds ignore it.
enum ApiProtocol { chat, responses }

ApiProtocol protocolFromName(String? name) {
  for (final p in ApiProtocol.values) {
    if (p.name == name) return p;
  }
  return ApiProtocol.chat;
}

String protocolLabel(ApiProtocol p) => p == ApiProtocol.responses ? 'Responses' : 'Chat Completions';

ProviderKind kindFromName(String? name) {
  for (final k in ProviderKind.values) {
    if (k.name == name) return k;
  }
  return ProviderKind.openai;
}

/// A ready-made provider the user can add with one tap.
class ProviderPreset {
  const ProviderPreset({
    required this.name,
    required this.kind,
    required this.baseUrl,
    required this.model,
    this.pdfNative = false,
    this.needsKey = true,
    this.note = '',
    this.protocol = ApiProtocol.chat,
  });

  final String name;
  final ProviderKind kind;
  final String baseUrl;
  final String model;
  final bool pdfNative;
  final bool needsKey;
  final String note;
  final ApiProtocol protocol;
}

const List<ProviderPreset> providerPresets = [
  ProviderPreset(
      name: 'OpenAI',
      kind: ProviderKind.openai,
      baseUrl: 'https://api.openai.com/v1',
      model: 'gpt-4o',
      pdfNative: true),
  ProviderPreset(
      name: 'Anthropic',
      kind: ProviderKind.anthropic,
      baseUrl: 'https://api.anthropic.com',
      model: 'claude-sonnet-4-5',
      pdfNative: true),
  ProviderPreset(
      name: 'Google Gemini',
      kind: ProviderKind.gemini,
      baseUrl: 'https://generativelanguage.googleapis.com',
      model: 'gemini-2.5-flash',
      pdfNative: true),
  ProviderPreset(
      name: 'OpenRouter',
      kind: ProviderKind.openai,
      baseUrl: 'https://openrouter.ai/api/v1',
      model: 'openai/gpt-4o',
      pdfNative: true,
      note: 'One key for hundreds of models'),
  ProviderPreset(
      name: 'Groq',
      kind: ProviderKind.openai,
      baseUrl: 'https://api.groq.com/openai/v1',
      model: 'llama-3.3-70b-versatile'),
  ProviderPreset(
      name: 'DeepSeek',
      kind: ProviderKind.openai,
      baseUrl: 'https://api.deepseek.com/v1',
      model: 'deepseek-chat'),
  ProviderPreset(
      name: 'Mistral',
      kind: ProviderKind.openai,
      baseUrl: 'https://api.mistral.ai/v1',
      model: 'mistral-large-latest'),
  ProviderPreset(
      name: 'Together AI',
      kind: ProviderKind.openai,
      baseUrl: 'https://api.together.xyz/v1',
      model: 'meta-llama/Llama-3.3-70B-Instruct-Turbo'),
  ProviderPreset(
      name: 'NVIDIA',
      kind: ProviderKind.openai,
      baseUrl: 'https://integrate.api.nvidia.com/v1',
      model: 'meta/llama-3.3-70b-instruct'),
  ProviderPreset(
      name: 'xAI',
      kind: ProviderKind.openai,
      baseUrl: 'https://api.x.ai/v1',
      model: 'grok-4'),
  ProviderPreset(
      name: 'Perplexity',
      kind: ProviderKind.openai,
      baseUrl: 'https://api.perplexity.ai',
      model: 'sonar'),
  ProviderPreset(
      name: 'Ollama (local)',
      kind: ProviderKind.openai,
      baseUrl: 'http://localhost:11434/v1',
      model: 'llama3.2',
      needsKey: false,
      note: 'Use your computer\'s IP instead of localhost'),
  ProviderPreset(
      name: 'LM Studio (local)',
      kind: ProviderKind.openai,
      baseUrl: 'http://localhost:1234/v1',
      model: '',
      needsKey: false,
      note: 'Use your computer\'s IP instead of localhost'),
  ProviderPreset(
      name: 'Jarvis AI',
      kind: ProviderKind.openai,
      baseUrl: 'https://jarvisai.to/v1',
      model: '',
      protocol: ApiProtocol.responses,
      note: 'OpenAI Responses API. Paste your key, fetch the models, then press Test connection'),
  ProviderPreset(
      name: 'Custom (OpenAI Responses API)',
      kind: ProviderKind.openai,
      baseUrl: 'https://',
      model: '',
      protocol: ApiProtocol.responses,
      note: 'For gateways that only offer /v1/responses'),
  ProviderPreset(
      name: 'Custom (OpenAI compatible)',
      kind: ProviderKind.openai,
      baseUrl: 'https://',
      model: ''),
];

class ProviderConfig {
  ProviderConfig({
    required this.id,
    required this.name,
    required this.kind,
    required this.baseUrl,
    this.apiKey = '',
    List<String>? models,
    this.model = '',
    this.pdfNative = false,
    this.supportsTools = true,
    this.maxTokens = 8192,
    this.apiProtocol = ApiProtocol.chat,
    this.verified = '',
    List<String>? noVision,
    Map<String, int>? health,
    Map<String, String>? reasoningEffort,
  })  : models = models ?? <String>[],
        noVision = noVision ?? <String>[],
        health = health ?? <String, int>{},
        reasoningEffort = reasoningEffort ?? <String, String>{};

  final String id;
  String name;
  ProviderKind kind;
  String baseUrl;
  String apiKey;
  List<String> models;
  String model;
  bool pdfNative;
  bool supportsTools;
  int maxTokens;

  /// Chat Completions or Responses (only for OpenAI-style providers).
  ApiProtocol apiProtocol;

  /// What a real, successful test of this provider looked like ([fingerprint] at that time). The provider counts
  /// as connected only while this still matches what is configured: changing the address, key, model or protocol
  /// means it has to be tested again.
  String verified;

  /// Describes the settings that decide whether the connection works.
  String get fingerprint => _fnv('${kind.name}|${kind == ProviderKind.openai ? apiProtocol.name : ''}|${baseUrl.trim()}|${apiKey.trim()}|${model.trim()}');

  bool get isVerified => verified.isNotEmpty && verified == fingerprint;

  /// Models that answered an image with a "no multimodal" error.
  List<String> noVision;

  /// Last test result per model: the HTTP status, or 0 for no answer.
  Map<String, int> health;

  /// Extra "thinking"/reasoning effort per model name: '' (off/default), 'low', 'high' or 'max'.
  /// Only models that support it use it; sent as the provider's own equivalent (reasoning_effort for
  /// OpenAI-compatible, a thinking token budget for Anthropic and Gemini).
  Map<String, String> reasoningEffort;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'kind': kind.name,
        'baseUrl': baseUrl,
        'apiKey': apiKey,
        'models': models,
        'model': model,
        'pdfNative': pdfNative,
        'supportsTools': supportsTools,
        'maxTokens': maxTokens,
        'apiProtocol': apiProtocol.name,
        'verified': verified,
        'noVision': noVision,
        'health': health,
        'reasoningEffort': reasoningEffort,
      };

  factory ProviderConfig.fromJson(Map<String, dynamic> j) => ProviderConfig(
        id: j['id'] as String? ?? newId(),
        name: j['name'] as String? ?? 'Provider',
        kind: kindFromName(j['kind'] as String?),
        baseUrl: j['baseUrl'] as String? ?? '',
        apiKey: j['apiKey'] as String? ?? '',
        models: (j['models'] as List?)?.whereType<String>().toList(),
        model: j['model'] as String? ?? '',
        pdfNative: j['pdfNative'] as bool? ?? false,
        supportsTools: j['supportsTools'] as bool? ?? true,
        maxTokens: (j['maxTokens'] as num?)?.toInt() ?? 8192,
        apiProtocol: protocolFromName(j['apiProtocol'] as String?),
        verified: j['verified'] as String? ?? '',
        noVision: (j['noVision'] as List?)?.whereType<String>().toList(),
        health: (j['health'] as Map?)?.map((k, v) => MapEntry(k.toString(), (v as num).toInt())),
        reasoningEffort: (j['reasoningEffort'] as Map?)?.map((k, v) => MapEntry(k.toString(), v.toString())),
      );
}

/// A short stable hash (FNV-1a) so the key itself is not copied into the "verified" marker.
String _fnv(String text) {
  var h = 0x811c9dc5;
  for (final u in text.codeUnits) {
    h = ((h ^ u) * 0x01000193) & 0xFFFFFFFF;
  }
  return h.toRadixString(16);
}

int _idCounter = 0;

/// Short unique id, good enough for local data.
String newId() {
  _idCounter++;
  return '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}$_idCounter';
}

enum AttachmentKind { image, pdf, text }

class Attachment {
  Attachment({
    required this.id,
    required this.name,
    required this.mime,
    required this.kind,
    this.path = '',
    this.size = 0,
    this.text = '',
  });

  final String id;
  final String name;
  final String mime;
  final AttachmentKind kind;

  /// Stored copy for images and PDFs.
  final String path;
  final int size;

  /// Extracted text for documents, or the text read from an image for models that cannot see.
  String text;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'mime': mime,
        'kind': kind.name,
        'path': path,
        'size': size,
        'text': text,
      };

  factory Attachment.fromJson(Map<String, dynamic> j) => Attachment(
        id: j['id'] as String? ?? newId(),
        name: j['name'] as String? ?? 'file',
        mime: j['mime'] as String? ?? 'application/octet-stream',
        kind: AttachmentKind.values.firstWhere(
          (k) => k.name == j['kind'],
          orElse: () => AttachmentKind.text,
        ),
        path: j['path'] as String? ?? '',
        size: (j['size'] as num?)?.toInt() ?? 0,
        text: j['text'] as String? ?? '',
      );
}

class ToolCall {
  ToolCall({required this.id, required this.name, required this.args, int? startedAt})
      : startedAt = startedAt ?? DateTime.now().millisecondsSinceEpoch;

  final String id;
  final String name;
  final Map<String, dynamic> args;

  /// When the model asked for this call (milliseconds since epoch); the steps timeline shows real times.
  final int startedAt;

  Map<String, dynamic> toJson() => <String, dynamic>{'id': id, 'name': name, 'args': args, 'at': startedAt};

  factory ToolCall.fromJson(Map<String, dynamic> j) => ToolCall(
        id: j['id'] as String? ?? newId(),
        name: j['name'] as String? ?? '',
        args: (j['args'] as Map?)?.cast<String, dynamic>() ?? <String, dynamic>{},
        startedAt: (j['at'] as num?)?.toInt(),
      );
}

class ChatMessage extends ChangeNotifier {
  ChatMessage({
    String? id,
    required this.role,
    this.text = '',
    List<Attachment>? attachments,
    List<ToolCall>? toolCalls,
    this.toolCallId = '',
    this.toolName = '',
    int? at,
    this.error = false,
    this.failed = false,
    this.auto = false,
    this.model = '',
    List<String>? sources,
    this.note = '',
    this.switched = '',
    List<String>? outputs,
    this.thinking = '',
    this.thinkingSignature = '',
    this.stats = '',
  })  : id = id ?? newId(),
        sources = sources ?? <String>[],
        outputs = outputs ?? <String>[],
        attachments = attachments ?? <Attachment>[],
        toolCalls = toolCalls ?? <ToolCall>[],
        at = at ?? DateTime.now().millisecondsSinceEpoch;

  final String id;

  /// Tells the one message view that shows this message to redraw.
  void touch() => notifyListeners();

  /// user, assistant or tool.
  final String role;
  String text;
  final List<Attachment> attachments;
  final List<ToolCall> toolCalls;
  final String toolCallId;
  final String toolName;
  final int at;
  bool error;

  /// On a tool-result message: the tool failed (shown as a failed step). Separate from [error] on purpose —
  /// the providers drop messages marked [error] from the history they send, and a tool result must stay.
  bool failed;

  /// A user turn the app wrote itself (long-task mode nudging the model to carry on) rather than the
  /// person; shown as a small "continuing automatically" line instead of a speech bubble.
  bool auto;
  String model;

  /// Web pages used for this answer, each as "title<TAB>url".
  final List<String> sources;

  /// Shown above the reply but never sent to the model, for example the text read from an image.
  String note;

  /// Set when the app moved this turn to another model because the first one could not answer.
  String switched;

  /// Files the assistant made for the person (a project ZIP, say), each as "name<TAB>path".
  final List<String> outputs;

  /// Anthropic extended-thinking block for this reply (its text and signature), kept so it can be
  /// replayed verbatim if the conversation continues with thinking still enabled — required for the
  /// next request to that model to stay valid when the earlier turn used a tool.
  String thinking;
  String thinkingSignature;

  /// How the reply streamed in (time to first token, tokens per second…), shown under the message.
  String stats;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'role': role,
        'text': text,
        'attachments': attachments.map((a) => a.toJson()).toList(),
        'toolCalls': toolCalls.map((c) => c.toJson()).toList(),
        'toolCallId': toolCallId,
        'toolName': toolName,
        'at': at,
        'error': error,
        'failed': failed,
        'auto': auto,
        'model': model,
        'sources': sources,
        'note': note,
        'switched': switched,
        'outputs': outputs,
        'thinking': thinking,
        'thinkingSignature': thinkingSignature,
        if (stats.isNotEmpty) 'stats': stats,
      };

  factory ChatMessage.fromJson(Map<String, dynamic> j) => ChatMessage(
        id: j['id'] as String?,
        role: j['role'] as String? ?? 'user',
        text: j['text'] as String? ?? '',
        attachments: (j['attachments'] as List?)
            ?.whereType<Map>()
            .map((m) => Attachment.fromJson(m.cast<String, dynamic>()))
            .toList(),
        toolCalls: (j['toolCalls'] as List?)
            ?.whereType<Map>()
            .map((m) => ToolCall.fromJson(m.cast<String, dynamic>()))
            .toList(),
        toolCallId: j['toolCallId'] as String? ?? '',
        toolName: j['toolName'] as String? ?? '',
        at: (j['at'] as num?)?.toInt(),
        error: j['error'] as bool? ?? false,
        failed: j['failed'] as bool? ?? false,
        auto: j['auto'] as bool? ?? false,
        model: j['model'] as String? ?? '',
        sources: (j['sources'] as List?)?.whereType<String>().toList(),
        note: j['note'] as String? ?? '',
        switched: j['switched'] as String? ?? '',
        outputs: (j['outputs'] as List?)?.whereType<String>().toList(),
        thinking: j['thinking'] as String? ?? '',
        stats: j['stats'] as String? ?? '',
        thinkingSignature: j['thinkingSignature'] as String? ?? '',
      );
}

class Conversation {
  Conversation({
    required this.id,
    this.title = 'New chat',
    this.providerId = '',
    this.model = '',
    int? createdAt,
    int? updatedAt,
    List<ChatMessage>? messages,
    List<String>? activeSkillIds,
    this.temporary = false,
    this.web = true,
    this.longTask = false,
    this.assistChats = false,
    this.projectId = '',
    this.turnInProgress = false,
    List<String>? planSteps,
    this.planCurrent = 0,
  })  : createdAt = createdAt ?? DateTime.now().millisecondsSinceEpoch,
        updatedAt = updatedAt ?? DateTime.now().millisecondsSinceEpoch,
        messages = messages ?? <ChatMessage>[],
        activeSkillIds = activeSkillIds ?? <String>[],
        planSteps = planSteps ?? <String>[];

  final String id;
  String title;
  String providerId;
  String model;
  final int createdAt;
  int updatedAt;
  final List<ChatMessage> messages;
  final List<String> activeSkillIds;

  /// A temporary chat does not use or write memory and is not kept on disk.
  bool temporary;

  /// Search the web before answering.
  bool web;

  /// Long-task mode for this chat: the model is expected to finish the whole job in one go (every
  /// comment replied to, not two), the step cap is raised, and a reply that stops short of done is
  /// nudged to carry on automatically instead of waiting for the person to type continue.
  bool longTask;

  /// The assistant works with the chat websites set in Settings > Plugins > Web chat team: it asks the first one to
  /// analyse and plan, hands work to the second one, and carries out the result itself.
  bool assistChats;

  /// The project (folder of files) this chat works on, or empty.
  String projectId;

  /// True from the moment a turn starts running until it genuinely concludes (an answer, an error, or
  /// a manual stop) — saved to disk as the turn runs, not just at the end. If this is still true the
  /// next time the conversation loads, the app process was killed mid-turn (backgrounded and reclaimed,
  /// force-closed, crashed): whatever the model was doing is really there in messages, not lost, but
  /// never got to finish. continueReply() is what resumes it correctly from here.
  bool turnInProgress;

  /// The current plan for this conversation, set by set_plan and enforced by ChatEngine.setPlan: once
  /// non-empty, these steps are locked in until planCurrent reaches their length (the plan is fully
  /// done) — a later set_plan call can only move planCurrent forward on them, never replace them with
  /// a different list, so a model that stops and resumes (or re-plans out of habit) cannot silently
  /// swap in a different plan mid-task. Shown in the UI as a small badge, not a full-width banner.
  List<String> planSteps;
  int planCurrent;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'title': title,
        'providerId': providerId,
        'model': model,
        'createdAt': createdAt,
        'updatedAt': updatedAt,
        'messages': messages.map((m) => m.toJson()).toList(),
        'activeSkillIds': activeSkillIds,
        'temporary': temporary,
        'web': web,
        'longTask': longTask,
        'assistChats': assistChats,
        'projectId': projectId,
        'turnInProgress': turnInProgress,
        'planSteps': planSteps,
        'planCurrent': planCurrent,
      };

  factory Conversation.fromJson(Map<String, dynamic> j) => Conversation(
        id: j['id'] as String? ?? newId(),
        title: j['title'] as String? ?? 'New chat',
        providerId: j['providerId'] as String? ?? '',
        model: j['model'] as String? ?? '',
        createdAt: (j['createdAt'] as num?)?.toInt(),
        updatedAt: (j['updatedAt'] as num?)?.toInt(),
        messages: (j['messages'] as List?)
            ?.whereType<Map>()
            .map((m) => ChatMessage.fromJson(m.cast<String, dynamic>()))
            .toList(),
        activeSkillIds: (j['activeSkillIds'] as List?)?.whereType<String>().toList(),
        temporary: j['temporary'] as bool? ?? false,
        web: j['web'] as bool? ?? true,
        longTask: j['longTask'] as bool? ?? false,
        assistChats: j['assistChats'] as bool? ?? false,
        projectId: j['projectId'] as String? ?? '',
        turnInProgress: j['turnInProgress'] as bool? ?? false,
        planSteps: (j['planSteps'] as List?)?.whereType<String>().toList(),
        planCurrent: (j['planCurrent'] as num?)?.toInt() ?? 0,
      );
}

/// A reusable capability: instructions the assistant follows, plus the tools it may use.
class Skill {
  Skill({
    required this.id,
    required this.name,
    this.description = '',
    this.instructions = '',
    List<String>? tools,
    this.autoUse = true,
    this.enabled = true,
    this.alwaysOn = false,
    this.source = '',
  }) : tools = tools ?? <String>[];

  final String id;
  String name;
  String description;
  String instructions;

  /// Where this skill came from, for grouping the Skills list into folders: a GitHub "owner/repo"
  /// (or a site's host for a direct SKILL.md link) when installed with install_skills/install_plugin,
  /// or empty for a skill written or pasted by hand (create_skill, pasted text, a ZIP), which is
  /// grouped under a single "Manual" folder.
  String source;

  /// Tool ids from the built-in tool list.
  List<String> tools;

  /// When alwaysOn is off, let the assistant load it by itself (with the use_skill tool) when it fits.
  bool autoUse;
  bool enabled;

  /// Always put the full instructions in every conversation's prompt, instead of waiting for the
  /// assistant to decide to load it that turn. Set once by the person, or automatically the first
  /// time the assistant loads this skill with use_skill (see ChatEngine.loadSkill), so a skill the
  /// assistant has actually found useful once becomes a fixed part of how it behaves from then on.
  bool alwaysOn;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'description': description,
        'instructions': instructions,
        'tools': tools,
        'autoUse': autoUse,
        'enabled': enabled,
        'alwaysOn': alwaysOn,
        'source': source,
      };

  factory Skill.fromJson(Map<String, dynamic> j) => Skill(
        id: j['id'] as String? ?? newId(),
        name: j['name'] as String? ?? 'Skill',
        description: j['description'] as String? ?? '',
        instructions: j['instructions'] as String? ?? '',
        tools: (j['tools'] as List?)?.whereType<String>().toList(),
        autoUse: j['autoUse'] as bool? ?? true,
        enabled: j['enabled'] as bool? ?? true,
        alwaysOn: j['alwaysOn'] as bool? ?? false,
        source: j['source'] as String? ?? '',
      );
}

class MemoryFact {
  MemoryFact({required this.id, required this.text});

  final String id;
  final String text;

  Map<String, dynamic> toJson() => <String, dynamic>{'id': id, 'text': text};

  factory MemoryFact.fromJson(Map<String, dynamic> j) =>
      MemoryFact(id: j['id'] as String? ?? newId(), text: j['text'] as String? ?? '');
}

/// A user-added website the assistant can work on through the browser tools, the same generic
/// mechanism behind the named Gmail/Canva/Facebook/Instagram/YouTube plugins — but for any site the
/// person pastes a link to, instead of one Claude has to build in by name ahead of time.
class CustomSite {
  CustomSite({
    String? id,
    required this.name,
    required this.url,
    this.purpose = '',
    this.enabled = true,
  }) : id = id ?? newId();

  final String id;
  String name;
  String url;

  /// What the assistant should do there and for whom — fed into the system prompt verbatim, e.g.
  /// "Track shipments and reorder low-stock items" or "Post daily specials, read customer reviews".
  String purpose;
  bool enabled;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'url': url,
        'purpose': purpose,
        'enabled': enabled,
      };

  factory CustomSite.fromJson(Map<String, dynamic> j) => CustomSite(
        id: j['id'] as String?,
        name: j['name'] as String? ?? 'Site',
        url: j['url'] as String? ?? '',
        purpose: j['purpose'] as String? ?? '',
        enabled: j['enabled'] as bool? ?? true,
      );
}

/// A remote machine the user has already set up their own SSH access to, so the assistant can reach
/// it through Termux (`ssh ...`) without ever being given a host or login it was not explicitly handed.
/// alias is restricted to safe filename/command-token characters ([a-zA-Z0-9_-]) so it, and the key
/// file path derived from it, never need shell-escaping.
class SshHost {
  SshHost({
    String? id,
    required this.alias,
    required this.host,
    this.port = 22,
    required this.username,
    this.authMethod = 'key',
    this.password = '',
    this.hasKey = false,
    this.publicKey = '',
  }) : id = id ?? newId();

  final String id;
  String alias;
  String host;
  int port;
  String username;

  /// 'key' (recommended) or 'password'.
  String authMethod;

  /// Only meaningful for authMethod 'password'. Stored and shown to the model the same way an API key
  /// is — this app has no extra encryption layer beyond the device's own app sandbox.
  String password;

  /// Whether a keypair for this host already exists at ~/.ssh/<alias> in Termux.
  bool hasKey;

  /// The public key's content, cached after generating or importing it, so it can be shown again
  /// (e.g. "add this to the server's authorized_keys") without reading it back from Termux.
  String publicKey;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'alias': alias,
        'host': host,
        'port': port,
        'username': username,
        'authMethod': authMethod,
        'password': password,
        'hasKey': hasKey,
        'publicKey': publicKey,
      };

  factory SshHost.fromJson(Map<String, dynamic> j) => SshHost(
        id: j['id'] as String?,
        alias: j['alias'] as String? ?? 'host',
        host: j['host'] as String? ?? '',
        port: (j['port'] as num?)?.toInt() ?? 22,
        username: j['username'] as String? ?? '',
        authMethod: j['authMethod'] as String? ?? 'key',
        password: j['password'] as String? ?? '',
        hasKey: j['hasKey'] as bool? ?? false,
        publicKey: j['publicKey'] as String? ?? '',
      );
}

/// App-wide preferences.
class AppSettings {
  AppSettings({
    this.themeMode = 'dark',
    this.customInstructions = '',
    this.temperature,
    this.webTools = true,
    this.memoryEnabled = true,
    this.selfImprove = true,
    this.maxAttachments = 20,
    this.maxToolSteps = 100,
    this.defaultProviderId = '',
    this.webAlways = true,
    this.pluginGithub = true,
    this.pluginBrowser = true,
    this.githubWrite = true,
    this.githubToken = '',
    this.pluginGmail = false,
    this.pluginCanva = false,
    this.pluginFacebook = false,
    this.pluginInstagram = false,
    this.pluginYoutube = false,
    this.imageReader = 'helper',
    this.helperProviderId = '',
    this.helperModel = '',
    this.browserVisible = false,
    this.browserCursor = true,
    this.thinkingPanel = true,
    this.thinkingAutoScroll = true,
    this.workersMax = 2,
    this.agentsMax = 4,
    this.workersMode = 'auto',
    this.workersPriority = 'normal',
    this.workerTimeoutSec = 180,
    this.workerRetries = 1,
    this.winScanWorkers = 10,
    this.winScanTarget = '',
    this.browserPhoneMode = false,
    this.webChatPrimary = '',
    this.webChatSecondary = '',
    this.webChatImage = '',
    this.keepAlive = true,
    this.autoSwitchModel = true,
    this.proxyMode = 'off',
    this.proxyKind = 'http',
    this.proxyHost = '',
    this.proxyPort = 0,
    this.proxyUser = '',
    this.proxyPass = '',
    this.torHost = '127.0.0.1',
    this.torPort = 9050,
    this.proxyBypassLan = true,
    this.proxyBrowser = true,
    this.localBrowser = '',
    this.localBrowserName = '',
    this.localBrowserVersion = '',
    this.termuxTools = false,
    this.assistantProviderId = '',
    this.assistantModel = '',
    this.ftpEnabled = false,
    this.ftpPort = 2121,
    this.ftpUsername = '',
    this.ftpPassword = '',
    List<String>? favorites,
  }) : favorites = favorites ?? <String>[];

  /// system, dark or light.
  String themeMode;
  String customInstructions;

  /// null leaves the provider default.
  double? temperature;
  bool webTools;
  bool memoryEnabled;
  /// Whether the model can record lasting operational lessons (mistakes fixed, approaches that
  /// worked, corrections about how to work) that get fed back into every future chat regardless of
  /// which model answers it — the app's own memory of what worked, not the model's training.
  bool selfImprove;
  int maxAttachments;
  int maxToolSteps;
  String defaultProviderId;

  /// New chats search the web before answering.
  bool webAlways;
  bool pluginGithub;
  bool pluginBrowser;

  /// Let the assistant commit, open pull requests and issues with the token.
  bool githubWrite;
  String githubToken;
  bool pluginGmail;
  bool pluginCanva;

  /// Facebook, Instagram and YouTube through the built-in browser, the same pattern as Gmail/Canva.
  bool pluginFacebook;
  bool pluginInstagram;
  bool pluginYoutube;

  /// How images are read for models that cannot see: off, helper (another model) or lens (Google Lens in the browser).
  String imageReader;
  String helperProviderId;
  String helperModel;

  /// Show the browser panel while the assistant works in it. Off: it works in the background.
  bool browserVisible;

  /// Show an animated mouse cursor in the built-in browser while the assistant works.
  bool browserCursor;

  /// The Thinking panel (overview, timeline, inspector) under the chat, and whether it follows the running stage.
  bool thinkingPanel;
  bool thinkingAutoScroll;

  /// Multi-agent work: how many workers run at once (default 2), how many agents may be active, how the
  /// orchestrator schedules ('parallel', 'sequential' or 'auto'), the default task priority
  /// ('low', 'normal', 'high'), how long one worker may run, and how often a failed task is retried.
  int workersMax;
  int agentsMax;
  String workersMode;
  String workersPriority;
  int workerTimeoutSec;
  int workerRetries;

  /// Chat websites used as helpers, driven in the background through the built-in browser:
  /// the first one analyses and plans, the second one builds or reviews, the third one reads images.
  String webChatPrimary;
  String webChatSecondary;
  String webChatImage;

  /// The built-in browser shows sites as on a phone instead of as on a computer (phone mode signs in to Google).
  bool browserPhoneMode;

  /// Parallel workers for the Full Windows scan: 5 or 10.
  int winScanWorkers;

  /// The SSH target that worked last time (destination|port|key), so the next scan starts there.
  String winScanTarget;

  /// Keep long tasks running when the app is in the background.
  bool keepAlive;

  /// When a model cannot answer (out of tokens, rate limited, no response), carry on with another model
  /// that passed the last health check.
  bool autoSwitchModel;

  /// Network route: off, custom (an HTTP or SOCKS5 proxy) or tor (a Tor SOCKS5 port on this phone).
  String proxyMode;
  String proxyKind;
  String proxyHost;
  int proxyPort;
  String proxyUser;
  String proxyPass;
  String torHost;
  int torPort;

  /// Keep addresses on the local network off the proxy.
  bool proxyBypassLan;

  /// Send the built-in browser through it too.
  bool proxyBrowser;

  /// The browser the built-in browser presents itself as: the package name of an installed browser
  /// (Firefox, Chrome, Tor Browser…), or empty for the built-in default.
  String localBrowser;
  String localBrowserName;
  String localBrowserVersion;

  /// Let the assistant run real shell commands through a separately installed Termux app (off by
  /// default: unlike the other tools, this reaches a real Linux environment on the device, not a sandbox).
  bool termuxTools;

  /// A second model (any configured provider/model — the user's own account/key) the assistant can
  /// consult mid-task for a second opinion when its own judgement feels weak, e.g. why a command
  /// failed or what to try next. Empty providerId means none is configured and the ask_advisor tool
  /// is not offered at all.
  String assistantProviderId;
  String assistantModel;

  /// A local FTP server over the Projects folder, for editing those files directly from another
  /// device on the same network (a PC's file manager, FileZilla, ...) — off by default, same as
  /// Termux, since it's real read/write access to those files from any device that can reach it.
  bool ftpEnabled;
  int ftpPort;
  String ftpUsername;
  String ftpPassword;

  /// Favorite models, each as "providerId|model".
  List<String> favorites;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'themeMode': themeMode,
        'customInstructions': customInstructions,
        'temperature': temperature,
        'webTools': webTools,
        'memoryEnabled': memoryEnabled,
        'selfImprove': selfImprove,
        'maxAttachments': maxAttachments,
        'maxToolSteps': maxToolSteps,
        'defaultProviderId': defaultProviderId,
        'webAlways': webAlways,
        'pluginGithub': pluginGithub,
        'pluginBrowser': pluginBrowser,
        'githubWrite': githubWrite,
        'githubToken': githubToken,
        'pluginGmail': pluginGmail,
        'pluginCanva': pluginCanva,
        'pluginFacebook': pluginFacebook,
        'pluginInstagram': pluginInstagram,
        'pluginYoutube': pluginYoutube,
        'imageReader': imageReader,
        'helperProviderId': helperProviderId,
        'helperModel': helperModel,
        'browserVisible': browserVisible,
        'browserCursor': browserCursor,
        'thinkingPanel': thinkingPanel,
        'thinkingAutoScroll': thinkingAutoScroll,
        'workersMax': workersMax,
        'agentsMax': agentsMax,
        'workersMode': workersMode,
        'workersPriority': workersPriority,
        'workerTimeoutSec': workerTimeoutSec,
        'workerRetries': workerRetries,
        'winScanWorkers': winScanWorkers,
        'winScanTarget': winScanTarget,
        'browserPhoneMode': browserPhoneMode,
        'webChatPrimary': webChatPrimary,
        'webChatSecondary': webChatSecondary,
        'webChatImage': webChatImage,
        'keepAlive': keepAlive,
        'autoSwitchModel': autoSwitchModel,
        'proxyMode': proxyMode,
        'proxyKind': proxyKind,
        'proxyHost': proxyHost,
        'proxyPort': proxyPort,
        'proxyUser': proxyUser,
        'proxyPass': proxyPass,
        'torHost': torHost,
        'torPort': torPort,
        'proxyBypassLan': proxyBypassLan,
        'proxyBrowser': proxyBrowser,
        'localBrowser': localBrowser,
        'localBrowserName': localBrowserName,
        'localBrowserVersion': localBrowserVersion,
        'termuxTools': termuxTools,
        'assistantProviderId': assistantProviderId,
        'assistantModel': assistantModel,
        'ftpEnabled': ftpEnabled,
        'ftpPort': ftpPort,
        'ftpUsername': ftpUsername,
        'ftpPassword': ftpPassword,
        'favorites': favorites,
      };

  factory AppSettings.fromJson(Map<String, dynamic> j) => AppSettings(
        themeMode: j['themeMode'] as String? ?? 'dark',
        customInstructions: j['customInstructions'] as String? ?? '',
        temperature: (j['temperature'] as num?)?.toDouble(),
        webTools: j['webTools'] as bool? ?? true,
        memoryEnabled: j['memoryEnabled'] as bool? ?? true,
        selfImprove: j['selfImprove'] as bool? ?? true,
        maxAttachments: (j['maxAttachments'] as num?)?.toInt() ?? 20,
        maxToolSteps: _steps((j['maxToolSteps'] as num?)?.toInt()),
        defaultProviderId: j['defaultProviderId'] as String? ?? '',
        webAlways: j['webAlways'] as bool? ?? true,
        pluginGithub: j['pluginGithub'] as bool? ?? true,
        pluginBrowser: j['pluginBrowser'] as bool? ?? true,
        githubWrite: j['githubWrite'] as bool? ?? true,
        githubToken: j['githubToken'] as String? ?? '',
        pluginGmail: j['pluginGmail'] as bool? ?? false,
        pluginCanva: j['pluginCanva'] as bool? ?? false,
        pluginFacebook: j['pluginFacebook'] as bool? ?? false,
        pluginInstagram: j['pluginInstagram'] as bool? ?? false,
        pluginYoutube: j['pluginYoutube'] as bool? ?? false,
        imageReader: j['imageReader'] as String? ?? 'helper',
        helperProviderId: j['helperProviderId'] as String? ?? '',
        helperModel: j['helperModel'] as String? ?? '',
        browserVisible: j['browserVisible'] as bool? ?? false,
        browserCursor: j['browserCursor'] as bool? ?? true,
        thinkingPanel: j['thinkingPanel'] as bool? ?? true,
        thinkingAutoScroll: j['thinkingAutoScroll'] as bool? ?? true,
        workersMax: ((j['workersMax'] as num?)?.toInt() ?? 2).clamp(1, 8),
        agentsMax: ((j['agentsMax'] as num?)?.toInt() ?? 4).clamp(1, 16),
        workersMode: const {'parallel', 'sequential', 'auto'}.contains(j['workersMode']) ? j['workersMode'] as String : 'auto',
        workersPriority: const {'low', 'normal', 'high'}.contains(j['workersPriority']) ? j['workersPriority'] as String : 'normal',
        workerTimeoutSec: ((j['workerTimeoutSec'] as num?)?.toInt() ?? 180).clamp(10, 1800),
        workerRetries: ((j['workerRetries'] as num?)?.toInt() ?? 1).clamp(0, 5),
        winScanWorkers: ((j['winScanWorkers'] as num?)?.toInt() ?? 10) <= 5 ? 5 : 10,
        winScanTarget: j['winScanTarget'] as String? ?? '',
        browserPhoneMode: j['browserPhoneMode'] as bool? ?? false,
        webChatPrimary: j['webChatPrimary'] as String? ?? '',
        webChatSecondary: j['webChatSecondary'] as String? ?? '',
        webChatImage: j['webChatImage'] as String? ?? '',
        keepAlive: j['keepAlive'] as bool? ?? true,
        autoSwitchModel: j['autoSwitchModel'] as bool? ?? true,
        proxyMode: j['proxyMode'] as String? ?? 'off',
        proxyKind: j['proxyKind'] as String? ?? 'http',
        proxyHost: j['proxyHost'] as String? ?? '',
        proxyPort: (j['proxyPort'] as num?)?.toInt() ?? 0,
        proxyUser: j['proxyUser'] as String? ?? '',
        proxyPass: j['proxyPass'] as String? ?? '',
        torHost: j['torHost'] as String? ?? '127.0.0.1',
        torPort: (j['torPort'] as num?)?.toInt() ?? 9050,
        proxyBypassLan: j['proxyBypassLan'] as bool? ?? true,
        proxyBrowser: j['proxyBrowser'] as bool? ?? true,
        localBrowser: j['localBrowser'] as String? ?? '',
        localBrowserName: j['localBrowserName'] as String? ?? '',
        localBrowserVersion: j['localBrowserVersion'] as String? ?? '',
        termuxTools: j['termuxTools'] as bool? ?? false,
        assistantProviderId: j['assistantProviderId'] as String? ?? '',
        assistantModel: j['assistantModel'] as String? ?? '',
        ftpEnabled: j['ftpEnabled'] as bool? ?? false,
        ftpPort: (j['ftpPort'] as num?)?.toInt() ?? 2121,
        ftpUsername: j['ftpUsername'] as String? ?? '',
        ftpPassword: j['ftpPassword'] as String? ?? '',
        favorites: (j['favorites'] as List?)?.whereType<String>().toList(),
      );
}

/// The old defaults of 8 and 20 steps are too small for agent and project tasks, so they become 30.
int _steps(int? saved) => (saved == null || saved == 8 || saved == 20 || saved == 30) ? 100 : saved;

String prettyJson(Object? value) => const JsonEncoder.withIndent('  ').convert(value);
