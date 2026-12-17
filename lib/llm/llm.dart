import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../core/models.dart';
import 'anthropic.dart';
import 'gemini.dart';
import 'openai_compat.dart';
import 'openai_responses.dart';

class ToolSpec {
  const ToolSpec({required this.name, required this.description, required this.parameters});

  final String name;
  final String description;

  /// JSON schema of the arguments.
  final Map<String, dynamic> parameters;
}

abstract class LlmEvent {
  const LlmEvent();
}

class TextDelta extends LlmEvent {
  const TextDelta(this.text);
  final String text;
}

class ToolCallDone extends LlmEvent {
  const ToolCallDone(this.call);
  final ToolCall call;
}

class LlmDone extends LlmEvent {
  const LlmDone();
}

/// An Anthropic extended-thinking block finished. Kept on the reply and replayed in the next request
/// (see ChatMessage.thinking) so a tool-calling conversation stays valid while thinking is enabled.
class ThinkingDone extends LlmEvent {
  const ThinkingDone(this.text, this.signature);
  final String text;
  final String signature;
}

/// Token counts the provider reported for this request (not every provider sends them).
class UsageEvent extends LlmEvent {
  const UsageEvent({this.inputTokens, this.outputTokens});
  final int? inputTokens;
  final int? outputTokens;
}

/// Reasoning the provider streams while the model works (a reasoning_content stream, a thinking block, Gemini
/// thought parts). [text] is what the provider sent; some providers only report that reasoning is happening
/// and send no text, in which case it is empty and only [chars] is known.
class ReasoningDelta extends LlmEvent {
  const ReasoningDelta(this.chars, {this.text = ''});
  final int chars;
  final String text;
}

/// A piece of a tool call's arguments while the model is still writing them (for example the content of a file
/// being written), so the app can show it as it arrives instead of only when the call is complete.
class ToolArgsDelta extends LlmEvent {
  const ToolArgsDelta(this.index, this.name, this.chunk);
  final int index;
  final String name;
  final String chunk;
}

enum StreamPhase { idle, connecting, waiting, streaming, reconnecting, done, stopped, failed }

/// A change in the connection while a reply is streaming (connecting, first data, reconnecting after a drop).
class StreamStatusEvent extends LlmEvent {
  const StreamStatusEvent(this.phase, {this.attempt = 0, this.detail = ''});
  final StreamPhase phase;
  final int attempt;
  final String detail;
}

class LlmRequest {
  const LlmRequest({
    required this.system,
    required this.messages,
    required this.model,
    this.tools = const <ToolSpec>[],
    this.temperature,
    this.pdfNative = false,
    this.vision = true,
    this.reasoningEffort = '',
  });

  final String system;
  final List<ChatMessage> messages;
  final String model;
  final List<ToolSpec> tools;
  final double? temperature;
  final bool pdfNative;

  /// '', 'low', 'high' or 'max' — extra thinking/reasoning effort for this model, if it supports one.
  final String reasoningEffort;

  /// False when the model cannot read images: they are replaced by a short note.
  final bool vision;

  LlmRequest withMessages(List<ChatMessage> next) => LlmRequest(
        system: system,
        messages: next,
        model: model,
        tools: tools,
        temperature: temperature,
        pdfNative: pdfNative,
        vision: vision,
        reasoningEffort: reasoningEffort,
      );
}

class LlmException implements Exception {
  LlmException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// The connection ended before the provider said the reply was finished (the network dropped, or the
/// server hung up). The reply so far is kept and the request can be continued.
class StreamDropped extends LlmException {
  StreamDropped(super.message);
}

/// True for a failure of the connection itself — as opposed to the provider answering with an error (bad key,
/// rate limit, unknown model), which retrying cannot fix.
bool isNetworkDrop(Object e) {
  if (e is StreamDropped || e is TimeoutException) return true;
  final t = e.toString();
  if (RegExp(r'^HTTP \d{3}').hasMatch(t)) return false;
  return RegExp(
    r'SocketException|ClientException|HandshakeException|TlsException|Connection (closed|reset|terminated|refused|timed out)|'
    r'Broken pipe|Failed host lookup|Network is unreachable|timed out|TimeoutException|HttpException|Software caused connection abort',
    caseSensitive: false,
  ).hasMatch(t);
}

/// Lets the Stop button cut a running request.
class AbortHandle {
  bool aborted = false;
  http.Client? client;
  final Completer<void> _signal = Completer<void>();

  /// Completes the moment Stop is pressed, so waiting code can give up at once.
  Future<void> get whenAborted => _signal.future;

  void abort() {
    aborted = true;
    if (!_signal.isCompleted) _signal.complete();
    client?.close();
  }
}

/// Result of a one-token test request to a model.
class PingResult {
  const PingResult(this.status, this.detail, this.ms);

  /// HTTP status, or 0 when the request timed out or the network failed.
  final int status;
  final String detail;
  final int ms;

  bool get ok => status >= 200 && status < 300;
}

abstract class LlmClient {
  Stream<LlmEvent> stream(LlmRequest request, AbortHandle abort);
  Future<List<String>> listModels();

  /// Sends a tiny request and reports the HTTP status, to see which models really answer.
  Future<PingResult> ping(String model);
}

/// POSTs [body] and returns status and a short error text, never throws.
Future<PingResult> postForStatus(Uri url, Map<String, String> headers, Object body,
    {Duration timeout = const Duration(seconds: 25)}) async {
  final watch = Stopwatch()..start();
  try {
    final res = await http
        .post(url, headers: <String, String>{...headers, 'Content-Type': 'application/json'}, body: jsonEncode(body))
        .timeout(timeout);
    final text = utf8.decode(res.bodyBytes, allowMalformed: true);
    final ok = res.statusCode >= 200 && res.statusCode < 300;
    return PingResult(res.statusCode, ok ? '' : errorMessage(res.statusCode, text), watch.elapsedMilliseconds);
  } on TimeoutException {
    return PingResult(0, 'Timed out', watch.elapsedMilliseconds);
  } catch (e) {
    return PingResult(0, e.toString(), watch.elapsedMilliseconds);
  }
}

LlmClient createClient(ProviderConfig config) {
  switch (config.kind) {
    case ProviderKind.anthropic:
      return AnthropicClient(config);
    case ProviderKind.gemini:
      return GeminiClient(config);
    case ProviderKind.openai:
      return config.apiProtocol == ApiProtocol.responses ? OpenAiResponsesClient(config) : OpenAiCompatClient(config);
  }
}

/// An error from a provider that says the request cannot be streamed.
bool looksLikeNoStreaming(String message) {
  final m = message.toLowerCase();
  if (!(m.startsWith('http 400') || m.startsWith('http 422') || m.startsWith('http 501'))) return false;
  return m.contains('stream') && (m.contains('not support') || m.contains('unsupported') || m.contains('not allowed') || m.contains('invalid') || m.contains('unknown') || m.contains('unrecognized'));
}

String joinUrl(String base, String path) {
  final trimmed = base.trim().replaceAll(RegExp(r'/+$'), '');
  return '$trimmed$path';
}

/// Pulls a readable message out of a provider error body.
String errorMessage(int status, String body) {
  String detail = '';
  try {
    final j = jsonDecode(body);
    if (j is Map) {
      final err = j['error'];
      if (err is Map && err['message'] is String) {
        detail = err['message'] as String;
      } else if (err is String) {
        detail = err;
      } else if (j['message'] is String) {
        detail = j['message'] as String;
      } else if (j['detail'] is String) {
        detail = j['detail'] as String;
      }
    } else if (j is List && j.isNotEmpty && j.first is Map) {
      final err = (j.first as Map)['error'];
      if (err is Map && err['message'] is String) detail = err['message'] as String;
    }
  } catch (_) {
    detail = body;
  }
  if (detail.isEmpty) detail = body;
  if (detail.length > 400) detail = detail.substring(0, 400);
  return 'HTTP $status: $detail'.trim();
}

/// Adds a plain-language hint to an "HTTP nnn: …" error so it says what to check (key, address, protocol, quota).
String withConnectionHint(String message, {required bool responses}) {
  final m = RegExp(r'^HTTP (\d{3})').firstMatch(message);
  if (m == null) return message;
  final code = int.parse(m.group(1)!);
  final other = responses ? 'Chat Completions' : 'Responses';
  String? hint;
  if (code == 401 || code == 403) {
    hint = 'Check the API key, and that this key is allowed to use this model.';
  } else if (code == 404) {
    hint = 'The endpoint or the model was not found. Check the Base URL (it usually ends with /v1) and the model ID, or try the $other API protocol.';
  } else if (code == 405) {
    hint = 'This address does not accept this kind of request. Check the Base URL and the API protocol ($other may be the right one).';
  } else if (code == 429) {
    hint = 'Too many requests, or the quota of this key is used up.';
  } else if (code >= 500) {
    hint = 'The provider or its gateway failed. Try again later or pick another model.';
  }
  return hint == null ? message : '$message\n→ $hint';
}

String _encodeBody(Object body) => jsonEncode(body);

Future<http.StreamedResponse> postStream(
  http.Client client,
  Uri url,
  Map<String, String> headers,
  Object body,
) async {
  final req = http.Request('POST', url);
  req.headers.addAll(headers);
  req.headers['Content-Type'] = 'application/json';
  req.body = await compute(_encodeBody, body);
  // Only covers getting the response headers/first byte, not reading the rest of the stream — a slow
  // "thinking"/reasoning model can sit silently for minutes before its first token, so this has to be
  // generous rather than a normal request timeout.
  final res = await client.send(req).timeout(const Duration(minutes: 10));
  if (res.statusCode < 200 || res.statusCode >= 300) {
    final text = await res.stream.bytesToString();
    throw LlmException(errorMessage(res.statusCode, text));
  }
  return res;
}

/// The data payloads of a server-sent-events response.
Stream<String> sseData(http.StreamedResponse res) async* {
  final lines = res.stream.transform(utf8.decoder).transform(const LineSplitter());
  await for (final line in lines) {
    if (line.startsWith('data:')) {
      yield line.substring(5).trim();
    }
  }
}

Future<dynamic> getJson(Uri url, Map<String, String> headers) async {
  final res = await http.get(url, headers: headers).timeout(const Duration(seconds: 30));
  if (res.statusCode < 200 || res.statusCode >= 300) {
    throw LlmException(errorMessage(res.statusCode, utf8.decode(res.bodyBytes, allowMalformed: true)));
  }
  return jsonDecode(utf8.decode(res.bodyBytes, allowMalformed: true));
}

class PendingToolCall {
  PendingToolCall(this.id, this.name);
  String id;
  String name;
  final StringBuffer args = StringBuffer();

  ToolCall build() {
    Map<String, dynamic> parsed = <String, dynamic>{};
    final raw = args.toString().trim();
    if (raw.isNotEmpty) {
      try {
        final j = jsonDecode(raw);
        if (j is Map) parsed = j.cast<String, dynamic>();
      } catch (_) {
        parsed = <String, dynamic>{'_raw': raw};
      }
    }
    return ToolCall(id: id.isEmpty ? newId() : id, name: name, args: parsed);
  }
}
