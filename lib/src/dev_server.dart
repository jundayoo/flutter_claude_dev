import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:shelf_router/shelf_router.dart';

import 'action_registry.dart';
import 'dev_inspector.dart';
import 'dev_logger.dart';
import 'screenshotter.dart';
import 'state_observer.dart';

/// AI が外部から UI を完全に把握・操作するための HTTP サーバ。
///
/// `kDebugMode` でのみ起動。本番ビルドには影響しない。
class DevServer {
  DevServer._();
  static final DevServer instance = DevServer._();

  HttpServer? _server;
  int boundPort = 0;
  static const int defaultPort = 8765;
  static const int maxPortRetry = 10;

  Future<void> start() async {
    if (!kDebugMode) return;
    if (_server != null) return;

    final router = _buildRouter();
    final handler = const shelf.Pipeline()
        .addMiddleware(_corsMiddleware())
        .addMiddleware(_logMiddleware())
        .addHandler(router.call);

    for (var i = 0; i < maxPortRetry; i++) {
      final port = defaultPort + i;
      try {
        _server = await shelf_io.serve(handler, '127.0.0.1', port);
        boundPort = port;
        DevLogger.instance.info(
          '🧠 DevServer listening on http://127.0.0.1:$port',
          tag: 'DevServer',
        );
        return;
      } on SocketException catch (_) {
        // ポート使用中、次を試す
      } catch (e, st) {
        DevLogger.instance.error(
          'DevServer bind failed (non-SocketException): $e',
          error: e,
          stackTrace: st,
          tag: 'DevServer',
        );
        return;
      }
    }
    DevLogger.instance
        .error('DevServer failed to bind any port', tag: 'DevServer');
  }

  Future<void> stop() async {
    await _server?.close(force: true);
    _server = null;
  }

  Router _buildRouter() {
    final router = Router();

    // ---- 基本確認 ----
    router.get('/health', (shelf.Request req) {
      return _json({
        'ok': true,
        'app': 'kuma_note',
        'version': '1.0.0+1',
        'time': DateTime.now().toIso8601String(),
        'actionCount': ActionRegistry.instance.count,
      });
    });

    // ---- アクション ----
    router.get('/actions', (shelf.Request req) {
      return _json({
        'screen': ActionRegistry.instance.currentScreen,
        'route': ActionRegistry.instance.currentRoute,
        'count': ActionRegistry.instance.count,
        'actions': ActionRegistry.instance.describeAll(),
      });
    });

    router.post('/action', (shelf.Request req) async {
      final body = await req.readAsString();
      Map<String, dynamic> params;
      try {
        params = body.isEmpty
            ? <String, dynamic>{}
            : (jsonDecode(body) as Map).cast<String, dynamic>();
      } catch (e) {
        return _error(400, 'Invalid JSON: $e');
      }

      final id = params['id'] as String?;
      if (id == null) {
        return _error(400, '"id" is required');
      }
      final actionParams = params['params'] is Map
          ? (params['params'] as Map).cast<String, dynamic>()
          : <String, dynamic>{};

      try {
        final result =
            await ActionRegistry.instance.invoke(id, actionParams);
        return _json({'ok': true, 'result': result});
      } on ActionNotFound catch (e) {
        return _error(404, e.toString());
      } catch (e, st) {
        DevLogger.instance.error(
          'invoke failed: $id',
          error: e,
          stackTrace: st,
          tag: 'DevServer',
        );
        return _error(500, e.toString());
      }
    });

    // ---- Widget Tree / Inspector ----
    router.get('/tree', (shelf.Request req) {
      final depthRaw = req.url.queryParameters['depth'];
      final depth = depthRaw != null ? int.tryParse(depthRaw) ?? 32 : 32;
      return _json(DevInspector.instance.dumpTree(maxDepth: depth));
    });

    router.get('/find', (shelf.Request req) {
      final q = req.url.queryParameters;
      final hits = DevInspector.instance.find(
        text: q['text'],
        type: q['type'],
        keyContains: q['key'],
      );
      return _json({'count': hits.length, 'hits': hits});
    });

    // ---- ログ ----
    router.get('/logs', (shelf.Request req) {
      final q = req.url.queryParameters;
      final last = int.tryParse(q['last'] ?? '');
      final entries = last != null
          ? DevLogger.instance.getLast(last)
          : DevLogger.instance.getAll();
      return _json({
        'count': entries.length,
        'logs': entries.map((e) => e.toJson()).toList(),
      });
    });

    router.post('/logs/clear', (shelf.Request req) {
      DevLogger.instance.clear();
      return _json({'ok': true});
    });

    // ---- ルーティング情報 ----
    router.get('/route', (shelf.Request req) {
      return _json({
        'screen': ActionRegistry.instance.currentScreen,
        'route': ActionRegistry.instance.currentRoute,
      });
    });

    // ---- バッチ操作 ----
    router.post('/script', (shelf.Request req) async {
      final body = await req.readAsString();
      Map<String, dynamic> spec;
      try {
        spec = (jsonDecode(body) as Map).cast<String, dynamic>();
      } catch (e) {
        return _error(400, 'Invalid JSON: $e');
      }
      final steps = (spec['steps'] as List?) ?? const [];
      final results = <Map<String, dynamic>>[];
      for (final raw in steps) {
        final step = (raw as Map).cast<String, dynamic>();
        try {
          if (step.containsKey('wait')) {
            final ms = step['wait'] as int;
            await Future.delayed(Duration(milliseconds: ms));
            results.add({'step': step, 'ok': true, 'waited': ms});
          } else if (step.containsKey('id')) {
            final id = step['id'] as String;
            final p = (step['params'] as Map?)?.cast<String, dynamic>() ?? {};
            final r = await ActionRegistry.instance.invoke(id, p);
            results.add({'step': step, 'ok': true, 'result': r});
          } else {
            results.add({'step': step, 'ok': false, 'error': 'unknown step'});
          }
        } catch (e) {
          results.add({'step': step, 'ok': false, 'error': e.toString()});
        }
      }
      return _json({'ok': true, 'steps': results});
    });

    // ---- Riverpod 状態 dump (v0.2) ----
    // GET /state → 全 Provider の現在値を JSON で返す
    router.get('/state', (shelf.Request req) {
      final latest = KumaStateObserver.instance.latest;
      return _json({
        'count': latest.length,
        'providers': latest,
      });
    });

    // ---- UI スナップショット API (v0.2) ----
    // GET /snapshot → 画面上の意味ある要素を 1 レスポンスで（AI 観測向け軽量サマリ）
    router.get('/snapshot', (shelf.Request req) async {
      try {
        return _json(DevInspector.instance.flatSnapshot());
      } catch (e, st) {
        DevLogger.instance.error('snapshot failed: $e',
            error: e, stackTrace: st, tag: 'DevServer');
        return _error(500, e.toString());
      }
    });

    // ---- スクショ API (v0.2) ----
    // GET /screenshot?ratio=1.0 → 現在画面の PNG を返す
    router.get('/screenshot', (shelf.Request req) async {
      if (!Screenshotter.instance.isReady) {
        return _error(
          503,
          'Screenshotter not initialized. '
          'Wrap your root widget with `KumaRoot(child: ...)` '
          'or assign `Screenshotter.instance.rootKey = yourGlobalKey`.',
        );
      }
      final ratio = double.tryParse(
            req.url.queryParameters['ratio'] ?? '1.0',
          ) ??
          1.0;
      try {
        final png = await Screenshotter.instance.capturePng(
          pixelRatio: ratio.clamp(0.25, 3.0),
        );
        if (png == null) {
          return _error(500, 'capturePng returned null');
        }
        return shelf.Response.ok(
          png,
          headers: {
            'Content-Type': 'image/png',
            'Content-Length': png.length.toString(),
          },
        );
      } catch (e, st) {
        DevLogger.instance.error('screenshot failed: $e',
            error: e, stackTrace: st, tag: 'DevServer');
        return _error(500, e.toString());
      }
    });

    // ---- 404 ----
    router.all('/<ignored|.*>', (shelf.Request req) {
      return _error(404, 'Not found: ${req.url}');
    });

    return router;
  }

  shelf.Response _json(Object data) {
    return shelf.Response.ok(
      jsonEncode(data),
      headers: {'Content-Type': 'application/json; charset=utf-8'},
    );
  }

  shelf.Response _error(int code, String message) {
    return shelf.Response(
      code,
      body: jsonEncode({'ok': false, 'error': message}),
      headers: {'Content-Type': 'application/json; charset=utf-8'},
    );
  }

  shelf.Middleware _corsMiddleware() {
    return (shelf.Handler inner) {
      return (shelf.Request req) async {
        if (req.method == 'OPTIONS') {
          return shelf.Response.ok('', headers: _corsHeaders());
        }
        final resp = await inner(req);
        return resp.change(headers: {...resp.headers, ..._corsHeaders()});
      };
    };
  }

  Map<String, String> _corsHeaders() => {
        'Access-Control-Allow-Origin': '*',
        'Access-Control-Allow-Methods': 'GET, POST, OPTIONS',
        'Access-Control-Allow-Headers': 'Content-Type',
      };

  shelf.Middleware _logMiddleware() {
    return (shelf.Handler inner) {
      return (shelf.Request req) async {
        final sw = Stopwatch()..start();
        final resp = await inner(req);
        sw.stop();
        DevLogger.instance.debug(
          '${req.method} ${req.url} → ${resp.statusCode} (${sw.elapsedMilliseconds}ms)',
          tag: 'DevServer',
        );
        return resp;
      };
    };
  }
}
