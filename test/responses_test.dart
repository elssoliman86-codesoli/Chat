import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:omni_chat/core/models.dart';
import 'package:omni_chat/llm/llm.dart';
import 'package:omni_chat/llm/openai_compat.dart';
import 'package:omni_chat/llm/openai_responses.dart';
import 'package:omni_chat/llm/resilient.dart';

typedef _Handler = Future<void> Function(int n, Map<String, dynamic> body, HttpRequest req);

/// A local server that speaks like /v1/responses.
class _Server {
  _Server(this.handler);
  final _Handler handler;
  late HttpServer server;
  final List<Map<String, dynamic>> bodies = <Map<String, dynamic>>[];
  final List<HttpRequest> requests = <HttpRequest>[];
  final List<String> paths = <String>[];
  final List<String?> auth = <String?>[];

  String get base => 'http://127.0.0.1:${server.port}/v1';

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      final raw = await utf8.decoder.bind(req).join();
      Map<String, dynamic> body = <String, dynamic>{};
      try {
        body = jsonDecode(raw) as Map<String, dynamic>;
      } catch (_) {}
      bodies.add(body);
      paths.add(req.uri.path);
      auth.add(req.headers.value('authorization'));
      try {
        await handler(bodies.length, body, req);
      } catch (_) {}
    });
  }

  Future<void> stop() => server.close(force: true);
}

/// Writes events like the real API: "event: type" then "data: {json}".
Future<void> _events(HttpRequest req, List<Map<String, dynamic>> events, {bool end = true}) async {
  final res = req.response;
  res.headers.contentType = ContentType('text', 'event-stream');
  for (final e in events) {
    res.write('event: ${e['type']}\ndata: ${jsonEncode(e)}\n\n');
    await res.flush();
    await Future<void>.delayed(const Duration(milliseconds: 3));
  }
  if (end) await res.close();
}

Future<void> _json(HttpRequest req, int status, Object body) async {
  req.response.statusCode = status;
  req.response.headers.contentType = ContentType.json;
  req.response.write(jsonEncode(body));
  await req.response.close();
}

Future<void> _cut(HttpRequest req, List<Map<String, dynamic>> events) async {
  final socket = await req.response.detachSocket(writeHeaders: false);
  final body = events.map((e) => 'event: ${e['type']}\ndata: ${jsonEncode(e)}\n\n').join();
  socket.add(('HTTP/1.1 200 OK\r\ncontent-type: text/event-stream\r\ncontent-length: ${body.length + 5000}\r\n\r\n$body').codeUnits);
  await socket.flush();
  await Future<void>.delayed(const Duration(milliseconds: 30));
  socket.destroy();
}

Map<String, dynamic> _delta(String t) => {'type': 'response.output_text.delta', 'item_id': 'msg_1', 'output_index': 0, 'content_index': 0, 'delta': t};

Map<String, dynamic> _completed({int input = 7, int output = 3, List<Object> out = const <Object>[]}) => {
      'type': 'response.completed',
      'response': {
        'status': 'completed',
        'output': out,
        'usage': {'input_tokens': input, 'output_tokens': output},
      },
    };

ProviderConfig _cfg(String base, {bool tools = true}) => ProviderConfig(
      id: 'p',
      name: 'Jarvis',
      kind: ProviderKind.openai,
      baseUrl: base,
      apiKey: 'sk-test',
      model: 'gpt-5',
      apiProtocol: ApiProtocol.responses,
      supportsTools: tools,
    );

LlmRequest _req({List<ChatMessage>? messages, List<ToolSpec> tools = const <ToolSpec>[], String effort = ''}) => LlmRequest(
      system: 'be brief',
      messages: messages ?? <ChatMessage>[ChatMessage(role: 'user', text: 'hi')],
      model: 'gpt-5',
      tools: tools,
      reasoningEffort: effort,
    );

const ToolSpec _tool = ToolSpec(
  name: 'echo',
  description: 'Echo',
  parameters: <String, dynamic>{
    'type': 'object',
    'properties': <String, dynamic>{
      'text': <String, dynamic>{'type': 'string'}
    },
  },
);

Future<List<LlmEvent>> _collect(Stream<LlmEvent> s) => s.toList();

void main() {
  group('provider settings', () {
    test('the protocol and the test marker survive JSON, old data defaults to Chat Completions', () {
      final p = _cfg('https://jarvisai.to/v1');
      p.verified = p.fingerprint;
      final back = ProviderConfig.fromJson(jsonDecode(jsonEncode(p.toJson())) as Map<String, dynamic>);
      expect(back.apiProtocol, ApiProtocol.responses);
      expect(back.isVerified, isTrue);
      final old = ProviderConfig.fromJson(<String, dynamic>{'id': 'x', 'name': 'Old', 'kind': 'openai', 'baseUrl': 'https://api.openai.com/v1'});
      expect(old.apiProtocol, ApiProtocol.chat);
      expect(old.isVerified, isFalse);
    });

    test('changing the address, key, model or protocol cancels the "connected" state', () {
      final p = _cfg('https://jarvisai.to/v1');
      p.verified = p.fingerprint;
      expect(p.isVerified, isTrue);
      p.model = 'other';
      expect(p.isVerified, isFalse);
      p.model = 'gpt-5';
      expect(p.isVerified, isTrue);
      p.apiProtocol = ApiProtocol.chat;
      expect(p.isVerified, isFalse);
    });

    test('the right client is made for each protocol and the Jarvis preset uses Responses', () {
      expect(createClient(_cfg('https://x/v1')), isA<OpenAiResponsesClient>());
      expect(createClient(_cfg('https://x/v1')..apiProtocol = ApiProtocol.chat), isA<OpenAiCompatClient>());
      final jarvis = providerPresets.firstWhere((p) => p.name == 'Jarvis AI');
      expect(jarvis.baseUrl, 'https://jarvisai.to/v1');
      expect(jarvis.protocol, ApiProtocol.responses);
      expect(providerPresets.where((p) => p.name != 'Jarvis AI' && !p.name.contains('Responses')).every((p) => p.protocol == ApiProtocol.chat), isTrue);
    });
  });

  group('request encoding', () {
    test('messages, tool calls and results become input items', () async {
      final c = OpenAiResponsesClient(_cfg('https://x/v1'));
      final history = <ChatMessage>[
        ChatMessage(role: 'user', text: 'run it'),
        ChatMessage(role: 'assistant', text: 'ok', toolCalls: [ToolCall(id: 'call_1', name: 'echo', args: {'text': 'a'})]),
        ChatMessage(role: 'tool', text: 'a!', toolCallId: 'call_1', toolName: 'echo'),
        ChatMessage(role: 'assistant', text: 'done'),
      ];
      final input = await c.encodeInput(_req(messages: history));
      expect(input[0], {
        'type': 'message',
        'role': 'user',
        'content': [
          {'type': 'input_text', 'text': 'run it'}
        ],
      });
      expect(input[1]['role'], 'assistant');
      expect((input[1]['content'] as List).single, {'type': 'output_text', 'text': 'ok'});
      expect(input[2], {'type': 'function_call', 'call_id': 'call_1', 'name': 'echo', 'arguments': '{"text":"a"}'});
      expect(input[3], {'type': 'function_call_output', 'call_id': 'call_1', 'output': 'a!'});
      expect(input[4]['role'], 'assistant');
      expect(input.length, 5);
    });

    test('a call without its result, and a result without its call, are left out', () async {
      final c = OpenAiResponsesClient(_cfg('https://x/v1'));
      final history = <ChatMessage>[
        ChatMessage(role: 'user', text: 'x'),
        ChatMessage(role: 'assistant', toolCalls: [ToolCall(id: 'lonely', name: 'echo', args: {})]),
        ChatMessage(role: 'tool', text: 'orphan', toolCallId: 'nobody', toolName: 'echo'),
      ];
      final input = await c.encodeInput(_req(messages: history));
      expect(input.length, 1);
    });

    test('the body is stateless, has instructions and flat function tools, and maps the reasoning effort', () async {
      final c = OpenAiResponsesClient(_cfg('https://x/v1'));
      final r = _req(tools: const [_tool], effort: 'max');
      final b = c.buildBody(r, await c.encodeInput(r));
      expect(b['store'], false);
      expect(b['stream'], true);
      expect(b['instructions'], 'be brief');
      expect(b['model'], 'gpt-5');
      expect((b['tools'] as List).single, {
        'type': 'function',
        'name': 'echo',
        'description': 'Echo',
        'parameters': _tool.parameters,
      });
      expect((b['reasoning'] as Map)['effort'], 'high');
      expect(b.containsKey('messages'), isFalse);
      final plain = OpenAiResponsesClient(_cfg('https://x/v1', tools: false));
      expect(plain.buildBody(r, const []).containsKey('tools'), isFalse);
      expect(c.buildBody(_req(), const []).containsKey('reasoning'), isFalse);
    });
  });

  group('against a server', () {
    test('streams text to /v1/responses with the key, and reports usage', () async {
      final s = _Server((n, body, req) => _events(req, [
            {'type': 'response.created', 'response': {'status': 'in_progress'}},
            {'type': 'response.output_item.added', 'output_index': 0, 'item': {'type': 'message', 'id': 'msg_1', 'content': []}},
            _delta('Hel'),
            _delta('lo'),
            {'type': 'response.output_text.done', 'output_index': 0, 'text': 'Hello'},
            {'type': 'response.output_item.done', 'output_index': 0, 'item': {'type': 'message', 'content': [{'type': 'output_text', 'text': 'Hello'}]}},
            _completed(),
          ]));
      await s.start();
      addTearDown(s.stop);
      final ev = await _collect(createClient(_cfg(s.base)).stream(_req(), AbortHandle()));
      expect(ev.whereType<TextDelta>().map((e) => e.text).join(), 'Hello');
      final u = ev.whereType<UsageEvent>().single;
      expect(u.inputTokens, 7);
      expect(u.outputTokens, 3);
      expect(ev.last, isA<LlmDone>());
      expect(s.paths.single, '/v1/responses');
      expect(s.auth.single, 'Bearer sk-test');
      expect(s.bodies.single['stream'], true);
      expect(s.bodies.single['input'], isA<List>());
    });

    test('a tool call is assembled from the streamed arguments and keeps the call_id', () async {
      final s = _Server((n, body, req) => _events(req, [
            {'type': 'response.output_item.added', 'output_index': 0, 'item': {'type': 'reasoning', 'id': 'rs_1'}},
            {'type': 'response.reasoning_summary_text.delta', 'output_index': 0, 'summary_index': 0, 'delta': 'Thinking it over'},
            {'type': 'response.output_item.added', 'output_index': 1, 'item': {'type': 'function_call', 'id': 'fc_9', 'call_id': 'call_abc', 'name': 'echo', 'arguments': ''}},
            {'type': 'response.function_call_arguments.delta', 'output_index': 1, 'item_id': 'fc_9', 'delta': '{"te'},
            {'type': 'response.function_call_arguments.delta', 'output_index': 1, 'item_id': 'fc_9', 'delta': 'xt":"ping"}'},
            {'type': 'response.function_call_arguments.done', 'output_index': 1, 'item_id': 'fc_9', 'arguments': '{"text":"ping"}'},
            {'type': 'response.output_item.done', 'output_index': 1, 'item': {'type': 'function_call', 'id': 'fc_9', 'call_id': 'call_abc', 'name': 'echo', 'arguments': '{"text":"ping"}'}},
            _completed(),
          ]));
      await s.start();
      addTearDown(s.stop);
      final ev = await _collect(createClient(_cfg(s.base)).stream(_req(tools: const [_tool]), AbortHandle()));
      final call = ev.whereType<ToolCallDone>().single.call;
      expect(call.id, 'call_abc');
      expect(call.name, 'echo');
      expect(call.args, {'text': 'ping'});
      expect(ev.whereType<ToolArgsDelta>().map((e) => e.chunk).join(), '{"text":"ping"}');
      expect(ev.whereType<ReasoningDelta>().single.text, 'Thinking it over');
      expect((s.bodies.single['tools'] as List).single['name'], 'echo');
    });

    test('the tool result goes back as function_call_output and the answer follows', () async {
      final s = _Server((n, body, req) => _events(req, [_delta('Echo said pong'), _completed()]));
      await s.start();
      addTearDown(s.stop);
      final history = <ChatMessage>[
        ChatMessage(role: 'user', text: 'call echo'),
        ChatMessage(role: 'assistant', toolCalls: [ToolCall(id: 'call_abc', name: 'echo', args: {'text': 'ping'})]),
        ChatMessage(role: 'tool', text: 'pong', toolCallId: 'call_abc', toolName: 'echo'),
      ];
      final ev = await _collect(createClient(_cfg(s.base)).stream(_req(messages: history, tools: const [_tool]), AbortHandle()));
      expect(ev.whereType<TextDelta>().map((e) => e.text).join(), 'Echo said pong');
      final input = (s.bodies.single['input'] as List).cast<Map>();
      expect(input.map((e) => e['type']).toList(), ['message', 'function_call', 'function_call_output']);
      expect(input[2]['call_id'], 'call_abc');
    });

    test('a gateway that only sends the final object still gives text and tool calls', () async {
      final s = _Server((n, body, req) => _events(req, [
            {'type': 'response.created', 'response': {}},
            _completed(out: [
              {'type': 'message', 'content': [{'type': 'output_text', 'text': 'All at once'}]},
              {'type': 'function_call', 'call_id': 'call_z', 'name': 'echo', 'arguments': '{"text":"q"}'},
            ]),
          ]));
      await s.start();
      addTearDown(s.stop);
      final ev = await _collect(createClient(_cfg(s.base)).stream(_req(), AbortHandle()));
      expect(ev.whereType<TextDelta>().single.text, 'All at once');
      expect(ev.whereType<ToolCallDone>().single.call.id, 'call_z');
    });

    test('a server that ignores stream=true and answers with JSON is understood', () async {
      final s = _Server((n, body, req) => _json(req, 200, {
            'object': 'response',
            'status': 'completed',
            'output': [
              {'type': 'message', 'content': [{'type': 'output_text', 'text': 'plain json'}]}
            ],
            'usage': {'input_tokens': 4, 'output_tokens': 2},
          }));
      await s.start();
      addTearDown(s.stop);
      final ev = await _collect(createClient(_cfg(s.base)).stream(_req(), AbortHandle()));
      expect(ev.whereType<TextDelta>().single.text, 'plain json');
      expect(ev.whereType<UsageEvent>().single.outputTokens, 2);
    });

    test('a server that refuses streaming is asked again for the whole reply', () async {
      final s = _Server((n, body, req) async {
        if (body['stream'] == true) {
          await _json(req, 400, {'error': {'message': 'stream is not supported for this model'}});
        } else {
          await _json(req, 200, {
            'output': [
              {'type': 'message', 'content': [{'type': 'output_text', 'text': 'whole'}]}
            ]
          });
        }
      });
      await s.start();
      addTearDown(s.stop);
      final ev = await _collect(createClient(_cfg(s.base)).stream(_req(), AbortHandle()));
      expect(ev.whereType<TextDelta>().single.text, 'whole');
      expect(s.bodies.map((b) => b['stream']).toList(), [true, false]);
    });

    test('a rejected reasoning summary is dropped and the request repeated', () async {
      final s = _Server((n, body, req) async {
        final r = body['reasoning'];
        if (r is Map && r.containsKey('summary')) {
          await _json(req, 400, {'error': {'message': 'Your organization must be verified to generate reasoning summaries'}});
        } else {
          await _events(req, [_delta('ok'), _completed()]);
        }
      });
      await s.start();
      addTearDown(s.stop);
      final ev = await _collect(createClient(_cfg(s.base)).stream(_req(effort: 'high'), AbortHandle()));
      expect(ev.whereType<TextDelta>().single.text, 'ok');
      expect((s.bodies.last['reasoning'] as Map)['effort'], 'high');
      expect((s.bodies.last['reasoning'] as Map).containsKey('summary'), isFalse);
    });

    test('HTTP errors say what to check', () async {
      final s = _Server((n, body, req) async {
        if (n == 1) {
          await _json(req, 401, {'error': {'message': 'Invalid API key'}});
        } else if (n == 2) {
          await _json(req, 404, {'error': {'message': 'Invalid URL (POST /v1/responses)'}});
        } else {
          await _json(req, 429, {'error': {'message': 'quota exceeded'}});
        }
      });
      await s.start();
      addTearDown(s.stop);
      final c = createClient(_cfg(s.base));
      await expectLater(_collect(c.stream(_req(), AbortHandle())), throwsA(predicate((e) => e is LlmException && e.message.contains('HTTP 401') && e.message.contains('Invalid API key') && e.message.contains('API key'))));
      await expectLater(_collect(c.stream(_req(), AbortHandle())), throwsA(predicate((e) => e is LlmException && e.message.contains('HTTP 404') && e.message.contains('Chat Completions'))));
      await expectLater(_collect(c.stream(_req(), AbortHandle())), throwsA(predicate((e) => e is LlmException && e.message.contains('quota'))));
    });

    test('response.failed and error events raise the provider message', () async {
      final s = _Server((n, body, req) async {
        if (n == 1) {
          await _events(req, [
            {'type': 'response.failed', 'response': {'status': 'failed', 'error': {'code': 'server_error', 'message': 'The model is overloaded'}}},
          ]);
        } else {
          await _events(req, [
            {'type': 'error', 'code': 'invalid_prompt', 'message': 'Bad prompt', 'param': null},
          ]);
        }
      });
      await s.start();
      addTearDown(s.stop);
      final c = createClient(_cfg(s.base));
      await expectLater(_collect(c.stream(_req(), AbortHandle())), throwsA(predicate((e) => e is LlmException && e.message == 'The model is overloaded')));
      await expectLater(_collect(c.stream(_req(), AbortHandle())), throwsA(predicate((e) => e is LlmException && e.message == 'Bad prompt')));
    });

    test('a web page instead of the API is reported clearly', () async {
      final s = _Server((n, body, req) async {
        req.response.headers.contentType = ContentType.html;
        req.response.write('<html><title>Jarvis</title></html>');
        await req.response.close();
      });
      await s.start();
      addTearDown(s.stop);
      await expectLater(
          _collect(createClient(_cfg(s.base)).stream(_req(), AbortHandle())), throwsA(predicate((e) => e is LlmException && e.message.contains('web page') && e.message.contains('Base URL'))));
    });

    test('an empty stream and a cut stream are errors, not silent empty replies', () async {
      final s = _Server((n, body, req) async {
        if (n == 1) {
          await _events(req, []);
        } else {
          await _events(req, [_delta('half an answ')], end: true);
        }
      });
      await s.start();
      addTearDown(s.stop);
      final c = createClient(_cfg(s.base));
      await expectLater(_collect(c.stream(_req(), AbortHandle())), throwsA(predicate((e) => e is LlmException && e.message.contains('empty'))));
      await expectLater(_collect(c.stream(_req(), AbortHandle())), throwsA(isA<StreamDropped>()));
    });

    test('a connection that drops mid-reply is continued by the wrapper', () async {
      final s = _Server((n, body, req) async {
        if (n == 1) {
          await _cut(req, [_delta('The quick brown fox jumps')]);
        } else {
          await _events(req, [_delta(' over the lazy dog.'), _completed()]);
        }
      });
      await s.start();
      addTearDown(s.stop);
      final ev = await _collect(resilientStream(client: createClient(_cfg(s.base)), request: _req(), abort: AbortHandle(), backoff: (_) => Duration.zero));
      expect(ev.whereType<TextDelta>().map((e) => e.text).join(), 'The quick brown fox jumps over the lazy dog.');
      final input = (s.bodies[1]['input'] as List).cast<Map>();
      expect(input[input.length - 2]['role'], 'assistant');
      expect(((input.last['content'] as List).single as Map)['text'], kContinuePrompt);
    });

    test('ping succeeds only on a real Responses answer', () async {
      final s = _Server((n, body, req) async {
        if (n == 1) {
          await _json(req, 200, {'object': 'response', 'output': []});
        } else if (n == 2) {
          await _json(req, 200, {'choices': [{'message': {'content': 'chat style'}}]});
        } else {
          await _json(req, 401, {'error': {'message': 'bad key'}});
        }
      });
      await s.start();
      addTearDown(s.stop);
      final c = createClient(_cfg(s.base));
      expect((await c.ping('gpt-5')).ok, isTrue);
      final wrong = await c.ping('gpt-5');
      expect(wrong.ok, isFalse);
      expect(wrong.detail, contains('not like the Responses API'));
      final denied = await c.ping('gpt-5');
      expect(denied.status, 401);
      expect(denied.detail, contains('API key'));
      expect(s.bodies.first['max_output_tokens'], 16);
    });

    test('the model list is read from /v1/models', () async {
      final s = _Server((n, body, req) async {
        await _json(req, 200, {
          'data': [
            {'id': 'gpt-5'},
            {'id': 'gpt-4.1'}
          ]
        });
      });
      await s.start();
      addTearDown(s.stop);
      expect(await createClient(_cfg(s.base)).listModels(), ['gpt-4.1', 'gpt-5']);
      expect(s.paths.single, '/v1/models');
    });
  });

  test('Chat Completions providers are untouched: same endpoint and body shape', () async {
    final s = _Server((n, body, req) async {
      req.response.headers.contentType = ContentType('text', 'event-stream');
      req.response.write('data: ${jsonEncode({'choices': [{'delta': {'content': 'hi'}, 'finish_reason': 'stop'}]})}\n\ndata: [DONE]\n\n');
      await req.response.close();
    });
    await s.start();
    addTearDown(s.stop);
    final cfg = _cfg(s.base)..apiProtocol = ApiProtocol.chat;
    final ev = await _collect(createClient(cfg).stream(_req(), AbortHandle()));
    expect(ev.whereType<TextDelta>().single.text, 'hi');
    expect(s.paths.single, '/v1/chat/completions');
    expect(s.bodies.single.containsKey('messages'), isTrue);
    expect(s.bodies.single.containsKey('input'), isFalse);
  });

  test('hints are only added to HTTP errors', () {
    expect(withConnectionHint('Failed host lookup', responses: true), 'Failed host lookup');
    expect(withConnectionHint('HTTP 405: nope', responses: false), contains('Responses'));
    expect(withConnectionHint('HTTP 418: teapot', responses: true), 'HTTP 418: teapot');
  });
}
