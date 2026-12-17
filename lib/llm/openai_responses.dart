import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../core/models.dart';
import '../files/attachment_io.dart';
import 'llm.dart';

/// The OpenAI Responses API ("POST {base}/responses"), also offered by gateways such as Jarvis AI.
///
/// Requests are stateless (`store: false`): every call sends the whole conversation as "input" items, so it works the
/// same on a gateway that does not keep responses. Replies are read from the server-sent events the API streams
/// (`response.output_text.delta`, `response.function_call_arguments.delta`, `response.completed`, …).
class OpenAiResponsesClient implements LlmClient {
  OpenAiResponsesClient(this.config);

  final ProviderConfig config;

  Map<String, String> get _headers => <String, String>{
        if (config.apiKey.isNotEmpty) 'Authorization': 'Bearer ${config.apiKey}',
      };

  Uri get _url => Uri.parse(joinUrl(config.baseUrl, '/responses'));

  /// The conversation as Responses "input" items.
  Future<List<Map<String, dynamic>>> encodeInput(LlmRequest r) async {
    // A function_call without its output (or an output without its call) is rejected by the API, so only matched pairs go out.
    final answered = <String>{
      for (final m in r.messages)
        if (m.role == 'tool' && m.toolCallId.isNotEmpty) m.toolCallId,
    };
    final called = <String>{
      for (final m in r.messages)
        if (m.role == 'assistant' && !m.error)
          for (final c in m.toolCalls) c.id,
    };
    final out = <Map<String, dynamic>>[];
    for (final m in r.messages) {
      if (m.error) continue;
      if (m.role == 'user') {
        final parts = <Map<String, dynamic>>[];
        final buffer = StringBuffer();
        final media = <Map<String, dynamic>>[];
        for (final a in m.attachments) {
          if (a.kind == AttachmentKind.text) {
            buffer.writeln(documentBlock(a));
            buffer.writeln();
          } else if (a.kind == AttachmentKind.image && !r.vision) {
            if (a.text.trim().isNotEmpty) {
              buffer.writeln('[Image "${a.name}" cannot be shown to you. Text and description read from it by another tool:\n${a.text}\n[End of image]]');
            } else {
              buffer.writeln('[Image "${a.name}" was attached, but this model cannot see images.]');
            }
          } else if (a.kind == AttachmentKind.image) {
            media.add(<String, dynamic>{'type': 'input_image', 'image_url': 'data:${a.mime};base64,${await base64Of(a)}'});
          } else if (a.kind == AttachmentKind.pdf) {
            if (r.pdfNative) {
              media.add(<String, dynamic>{
                'type': 'input_file',
                'filename': a.name,
                'file_data': 'data:application/pdf;base64,${await base64Of(a)}',
              });
            } else {
              buffer.writeln('[PDF "${a.name}" was attached, but this provider cannot read PDFs.]');
            }
          }
        }
        buffer.write(m.text);
        final text = buffer.toString();
        parts.add(<String, dynamic>{'type': 'input_text', 'text': text.isEmpty ? ' ' : text});
        parts.addAll(media);
        out.add(<String, dynamic>{'type': 'message', 'role': 'user', 'content': parts});
      } else if (m.role == 'assistant') {
        if (m.text.trim().isNotEmpty) {
          out.add(<String, dynamic>{
            'type': 'message',
            'role': 'assistant',
            'content': <Map<String, dynamic>>[
              <String, dynamic>{'type': 'output_text', 'text': m.text},
            ],
          });
        }
        for (final c in m.toolCalls) {
          if (!answered.contains(c.id)) continue;
          out.add(<String, dynamic>{
            'type': 'function_call',
            'call_id': c.id,
            'name': c.name,
            'arguments': jsonEncode(c.args),
          });
        }
      } else if (m.role == 'tool') {
        if (!called.contains(m.toolCallId)) continue;
        out.add(<String, dynamic>{
          'type': 'function_call_output',
          'call_id': m.toolCallId,
          'output': m.text.isEmpty ? ' ' : m.text,
        });
      }
    }
    return out;
  }

  /// The request body for [r] (stateless, streamed unless [stream] is false).
  Map<String, dynamic> buildBody(LlmRequest r, List<Map<String, dynamic>> input, {bool stream = true}) {
    final body = <String, dynamic>{
      'model': r.model,
      'input': input,
      'store': false,
      'stream': stream,
      if (r.system.trim().isNotEmpty) 'instructions': r.system,
      if (r.temperature != null) 'temperature': r.temperature,
    };
    if (r.reasoningEffort.isNotEmpty) {
      body['reasoning'] = <String, dynamic>{
        'effort': r.reasoningEffort == 'max' ? 'high' : r.reasoningEffort,
        'summary': 'auto',
      };
    }
    if (r.tools.isNotEmpty && config.supportsTools) {
      body['tools'] = r.tools
          .map((t) => <String, dynamic>{
                'type': 'function',
                'name': t.name,
                'description': t.description,
                'parameters': t.parameters,
              })
          .toList();
    }
    return body;
  }

  @override
  Stream<LlmEvent> stream(LlmRequest request, AbortHandle abort) async* {
    final client = http.Client();
    abort.client = client;
    try {
      final input = await encodeInput(request);
      final body = buildBody(request, input);
      http.StreamedResponse res;
      try {
        res = await _open(client, body, abort);
      } on LlmException catch (e) {
        // Some gateways cannot stream: ask once for the whole reply instead.
        if (!abort.aborted && looksLikeNoStreaming(e.message)) {
          yield* _wholeReply(client, Map<String, dynamic>.of(body)..['stream'] = false);
          return;
        }
        throw LlmException(withConnectionHint(e.message, responses: true));
      }
      final type = (res.headers['content-type'] ?? '').toLowerCase();
      if (type.contains('text/html')) {
        await res.stream.drain<void>();
        throw LlmException('The server at ${config.baseUrl} answered with a web page, not with the API. '
            'Check the Base URL (it usually ends with /v1).');
      }
      if (type.contains('application/json')) {
        // The server ignored stream=true and sent the finished reply.
        final raw = utf8.decode(await res.stream.toBytes(), allowMalformed: true);
        yield* _fromBody(raw);
        return;
      }
      yield* parseResponsesStream(sseData(res));
    } catch (e) {
      if (abort.aborted) {
        yield const LlmDone();
        return;
      }
      if (e is LlmException) rethrow;
      throw LlmException(e.toString());
    } finally {
      client.close();
    }
  }

  /// Sends the request; when the server rejects an optional parameter (reasoning summary, reasoning, temperature)
  /// the request is repeated without it, because many models and gateways support only part of the API.
  Future<http.StreamedResponse> _open(http.Client client, Map<String, dynamic> body, AbortHandle abort) async {
    for (var attempt = 0;; attempt++) {
      try {
        return await postStream(client, _url, _headers, body);
      } on LlmException catch (e) {
        final m = e.message.toLowerCase();
        if (abort.aborted || attempt >= 3 || !(m.startsWith('http 400') || m.startsWith('http 422'))) rethrow;
        final reasoning = body['reasoning'];
        if (reasoning is Map && reasoning.containsKey('summary') && (m.contains('summary') || m.contains('verif'))) {
          reasoning.remove('summary');
        } else if (body.containsKey('reasoning') && m.contains('reasoning')) {
          body.remove('reasoning');
        } else if (body.containsKey('temperature') && m.contains('temperature')) {
          body.remove('temperature');
        } else {
          rethrow;
        }
      }
    }
  }

  Stream<LlmEvent> _wholeReply(http.Client client, Map<String, dynamic> body) async* {
    final res = await client
        .post(_url, headers: <String, String>{..._headers, 'Content-Type': 'application/json'}, body: jsonEncode(body))
        .timeout(const Duration(minutes: 10));
    final raw = utf8.decode(res.bodyBytes, allowMalformed: true);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw LlmException(withConnectionHint(errorMessage(res.statusCode, raw), responses: true));
    }
    yield* _fromBody(raw);
  }

  Stream<LlmEvent> _fromBody(String raw) async* {
    Object? j;
    try {
      j = jsonDecode(raw);
    } catch (_) {
      throw LlmException('The server did not answer like the Responses API: ${raw.length > 200 ? raw.substring(0, 200) : raw}');
    }
    if (j is! Map) throw LlmException('Unexpected reply from the provider');
    yield* responseObjectEvents(j);
    yield const LlmDone();
  }

  @override
  Future<List<String>> listModels() async {
    final j = await getJson(Uri.parse(joinUrl(config.baseUrl, '/models')), _headers);
    final data = j is Map ? j['data'] : j;
    final ids = <String>[];
    if (data is List) {
      for (final m in data) {
        if (m is Map && m['id'] is String) ids.add(m['id'] as String);
      }
    }
    ids.sort();
    return ids;
  }

  @override
  Future<PingResult> ping(String model) async {
    final watch = Stopwatch()..start();
    try {
      final res = await http
          .post(_url,
              headers: <String, String>{..._headers, 'Content-Type': 'application/json'},
              body: jsonEncode(<String, dynamic>{'model': model, 'input': 'Hi', 'max_output_tokens': 16, 'store': false, 'stream': false}))
          .timeout(const Duration(seconds: 25));
      final text = utf8.decode(res.bodyBytes, allowMalformed: true);
      if (res.statusCode < 200 || res.statusCode >= 300) {
        return PingResult(res.statusCode, withConnectionHint(errorMessage(res.statusCode, text), responses: true), watch.elapsedMilliseconds);
      }
      Object? j;
      try {
        j = jsonDecode(text);
      } catch (_) {}
      if (j is Map && j['error'] == null && (j['output'] is List || j['object'] == 'response')) {
        return PingResult(res.statusCode, '', watch.elapsedMilliseconds);
      }
      final snippet = text.length > 160 ? text.substring(0, 160) : text;
      return PingResult(0, 'The server answered, but not like the Responses API: $snippet', watch.elapsedMilliseconds);
    } on TimeoutException {
      return PingResult(0, 'Timed out', watch.elapsedMilliseconds);
    } catch (e) {
      return PingResult(0, e.toString(), watch.elapsedMilliseconds);
    }
  }
}

String _responseError(Object? response) {
  if (response is Map) {
    final err = response['error'];
    if (err is Map && err['message'] != null) return err['message'].toString();
    if (err is String && err.isNotEmpty) return err;
    final inc = response['incomplete_details'];
    if (inc is Map && inc['reason'] != null) return 'The reply stopped early (${inc['reason']}).';
  }
  return 'The provider reported a failure without saying why.';
}

String _textOfItem(Map item) {
  final content = item['content'];
  final b = StringBuffer();
  if (content is List) {
    for (final part in content) {
      if (part is Map && (part['type'] == 'output_text' || part['type'] == 'refusal' || part['type'] == 'text')) {
        final t = part['text'] ?? part['refusal'];
        if (t is String) b.write(t);
      }
    }
  } else if (content is String) {
    b.write(content);
  }
  return b.toString();
}

/// The events for a finished Responses object (a non-streamed reply, or the "completed" event of a gateway that
/// does not stream the parts): usage, reasoning summary, text and tool calls.
Stream<LlmEvent> responseObjectEvents(Map response) async* {
  if (response['error'] is Map || response['status'] == 'failed') throw LlmException(_responseError(response));
  final usage = response['usage'];
  if (usage is Map) {
    final i = (usage['input_tokens'] as num?)?.toInt();
    final o = (usage['output_tokens'] as num?)?.toInt();
    if (i != null || o != null) yield UsageEvent(inputTokens: i, outputTokens: o);
  }
  final output = response['output'];
  if (output is! List) return;
  for (final item in output) {
    if (item is! Map) continue;
    final type = item['type'];
    if (type == 'reasoning') {
      final summary = item['summary'];
      if (summary is List) {
        final text = summary.whereType<Map>().map((s) => (s['text'] ?? '').toString()).where((t) => t.isNotEmpty).join('\n\n');
        if (text.isNotEmpty) yield ReasoningDelta(text.length, text: text);
      }
    } else if (type == 'message') {
      final text = _textOfItem(item);
      if (text.isNotEmpty) yield TextDelta(text);
    } else if (type == 'function_call') {
      final p = PendingToolCall((item['call_id'] ?? item['id'] ?? '').toString(), (item['name'] ?? '').toString());
      final args = item['arguments'];
      if (args is String) p.args.write(args);
      if (p.name.isNotEmpty) yield ToolCallDone(p.build());
    }
  }
}

/// Turns the data payloads of a Responses event stream into app events. A stream that ends before
/// `response.completed` (or `[DONE]`) is reported as dropped, so the wrapper can continue the reply.
Stream<LlmEvent> parseResponsesStream(Stream<String> data) async* {
  final pending = <int, PendingToolCall>{};
  final textStreamed = <int>{};
  var any = false;
  var finished = false;
  var sawText = false;
  await for (final raw in data) {
    if (raw.isEmpty) continue;
    if (raw == '[DONE]') {
      finished = true;
      break;
    }
    Object? j;
    try {
      j = jsonDecode(raw);
    } catch (_) {
      continue;
    }
    if (j is! Map) continue;
    any = true;
    final type = (j['type'] ?? '').toString();
    if (type == 'error' || (j['error'] is Map && type.isEmpty)) {
      final e = j['error'];
      throw LlmException((e is Map ? e['message'] : j['message'])?.toString() ?? 'Provider error');
    }
    final index = (j['output_index'] as num?)?.toInt() ?? 0;
    switch (type) {
      case 'response.output_item.added':
        final item = j['item'];
        if (item is Map && item['type'] == 'function_call') {
          final p = pending.putIfAbsent(index, () => PendingToolCall('', ''));
          final id = (item['call_id'] ?? item['id'] ?? '').toString();
          if (id.isNotEmpty) p.id = id;
          final name = (item['name'] ?? '').toString();
          if (name.isNotEmpty) p.name = name;
        }
      case 'response.output_text.delta':
      case 'response.refusal.delta':
        final d = j['delta'];
        if (d is String && d.isNotEmpty) {
          sawText = true;
          textStreamed.add(index);
          yield TextDelta(d);
        }
      case 'response.reasoning_summary_text.delta':
      case 'response.reasoning_text.delta':
        final d = j['delta'];
        if (d is String && d.isNotEmpty) yield ReasoningDelta(d.length, text: d);
      case 'response.reasoning_summary_part.added':
        if (((j['summary_index'] as num?)?.toInt() ?? 0) > 0) yield const ReasoningDelta(2, text: '\n\n');
      case 'response.function_call_arguments.delta':
        final p = pending.putIfAbsent(index, () => PendingToolCall('', ''));
        final d = j['delta'];
        if (d is String && d.isNotEmpty) {
          p.args.write(d);
          if (p.name.isNotEmpty) yield ToolArgsDelta(index, p.name, d);
        }
      case 'response.function_call_arguments.done':
        final p = pending.putIfAbsent(index, () => PendingToolCall('', ''));
        final a = j['arguments'];
        if (a is String) {
          p.args
            ..clear()
            ..write(a);
        }
        if (j['name'] is String && (j['name'] as String).isNotEmpty) p.name = j['name'] as String;
      case 'response.output_item.done':
        final item = j['item'];
        if (item is! Map) break;
        if (item['type'] == 'function_call') {
          final p = pending.putIfAbsent(index, () => PendingToolCall('', ''));
          final id = (item['call_id'] ?? item['id'] ?? '').toString();
          if (id.isNotEmpty) p.id = id;
          final name = (item['name'] ?? '').toString();
          if (name.isNotEmpty) p.name = name;
          final a = item['arguments'];
          if (a is String && a.isNotEmpty && p.args.isEmpty) p.args.write(a);
        } else if (item['type'] == 'message' && !textStreamed.contains(index)) {
          final t = _textOfItem(item);
          if (t.isNotEmpty) {
            sawText = true;
            textStreamed.add(index);
            yield TextDelta(t);
          }
        }
      case 'response.completed':
      case 'response.incomplete':
        finished = true;
        final resp = j['response'];
        if (resp is Map) {
          if (pending.isEmpty && !sawText) {
            // A gateway that sends only the final object.
            if (type == 'response.incomplete' && (resp['output'] is! List || (resp['output'] as List).isEmpty)) {
              throw LlmException(_responseError(resp));
            }
            yield* responseObjectEvents(resp);
          } else {
            final usage = resp['usage'];
            if (usage is Map) {
              final i = (usage['input_tokens'] as num?)?.toInt();
              final o = (usage['output_tokens'] as num?)?.toInt();
              if (i != null || o != null) yield UsageEvent(inputTokens: i, outputTokens: o);
            }
          }
        }
      case 'response.failed':
        throw LlmException(_responseError(j['response']));
      default:
        break;
    }
    if (finished) break;
  }
  if (!any) throw LlmException('The provider sent an empty reply (nothing was streamed). Check the Base URL, the model ID and the API protocol.');
  if (!finished) throw StreamDropped('The connection closed before the reply was finished');
  final order = pending.keys.toList()..sort();
  for (final i in order) {
    final p = pending[i]!;
    if (p.name.isNotEmpty) yield ToolCallDone(p.build());
  }
  yield const LlmDone();
}
