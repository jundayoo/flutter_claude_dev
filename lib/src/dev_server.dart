import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io';
import 'dart:ui' show Offset;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart' show EditableText, WidgetsBinding;
import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:shelf_router/shelf_router.dart';
import 'package:shelf_web_socket/shelf_web_socket.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'action_registry.dart';
import 'annotation_store.dart';
import 'overlay_bridge.dart';
import 'baseline_store.dart';
import 'dashboard_html.dart';
import 'dev_inspector.dart';
import 'dev_logger.dart';
import 'gesture_simulator.dart';
import 'incident_tracker.dart';
import 'screenshotter.dart';
import 'state_observer.dart';
import 'text_input_helper.dart';
import 'usage_tracker.dart';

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

  /// アプリ名 (DevServer 自身ではなく、ホスティングする Flutter アプリの識別子)。
  /// [FlutterClaudeDev.init] で設定される。/health と /help に露出する。
  String appName = 'unknown';
  String appVersion = '0.0.0';

  /// パッケージ自身のバージョン (CHANGELOG と同期させる)
  static const String packageVersion = '1.8.8';

  /// `POST /restart-app` から呼ばれるアプリ側コールバック。
  ///
  /// **未登録なら /restart-app は 501 Not Implemented を返す**。
  ///
  /// 典型的な実装例 (UniqueKey 振り直しで MaterialApp 再構築):
  /// ```dart
  /// // main 直前
  /// final keyNotifier = ValueNotifier<UniqueKey>(UniqueKey());
  /// DevServer.instance.onRestartRequested = () async {
  ///   keyNotifier.value = UniqueKey();
  /// };
  /// runApp(
  ///   ValueListenableBuilder(
  ///     valueListenable: keyNotifier,
  ///     builder: (_, key, __) => KumaRoot(
  ///       key: key,
  ///       child: ProviderScope(observers: [KumaStateObserver.instance],
  ///                            child: const MyApp()),
  ///     ),
  ///   ),
  /// );
  /// ```
  ///
  /// 完全な force-stop が欲しい場合は MCP の `restart_app` tool が
  /// `adb shell am force-stop` 経由でやってくれる。
  Future<void> Function()? onRestartRequested;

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

    // ---- Web ダッシュボード (v0.6) ----
    // GET / でブラウザ向けの可視化 UI を返す
    router.get('/', (shelf.Request req) {
      return shelf.Response.ok(
        dashboardHtml,
        headers: {'Content-Type': 'text/html; charset=utf-8'},
      );
    });

    // ---- /recommend_next: AI が次にやるべき行動 TOP 3 (v1.2) ----
    //
    // 直近の使用履歴 + 未読 annotation/incident + 現在画面 を見て
    // 「次やるべき」をルールベースで返す。AI が迷子になった時の最終手段。
    router.get('/recommend_next', (shelf.Request req) {
      final rec = _recommendNext();
      return _json(rec);
    });

    // ---- /usage_stats: tool 使用統計 (v1.2) ----
    //
    // セッション中の API 呼び出し集計 + 「使われてない機能」のリマインダー。
    router.get('/usage_stats', (shelf.Request req) {
      return _json(_usageStats());
    });

    // ---- /help: 自己説明 (v0.8) ----
    // GET /help → 全 endpoint + best-practice cheatsheet を JSON で返す。
    // AI が「機能を忘れた」「使い分けが不明」な時の最終手段。
    router.get('/help', (shelf.Request req) {
      return _json(_helpJson());
    });

    // ---- 基本確認 ----
    router.get('/health', (shelf.Request req) {
      return _json({
        'ok': true,
        'app': appName,
        'appVersion': appVersion,
        'package': 'flutter_claude_dev',
        'packageVersion': packageVersion,
        'time': DateTime.now().toIso8601String(),
        'boundPort': boundPort,
        'actionCount': ActionRegistry.instance.count,
      });
    });

    // ---- アクション ----
    // v1.4: デフォルトは「現在の Route 配下のみ」を返す (裏画面残留対策)。
    //       `?all=true` で全件返す debug 用エスケープハッチ。
    router.get('/actions', (shelf.Request req) {
      final includeHidden = req.url.queryParameters['all'] == 'true';
      final visibleOnly = !includeHidden;
      return _json({
        'screen': ActionRegistry.instance.currentScreen,
        'route': ActionRegistry.instance.currentRoute,
        'count': visibleOnly
            ? ActionRegistry.instance.countVisible()
            : ActionRegistry.instance.count,
        'totalRegistered': ActionRegistry.instance.count,
        'visibleOnly': visibleOnly,
        'actions':
            ActionRegistry.instance.describeAll(visibleOnly: visibleOnly),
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

      // v0.8: 操作後の状態を自動で返す (`after`)。skip_after=true で OFF。
      final autoAfter = params['skip_after'] != true;

      // v0.9: 実行中に発生した Incident を追跡するため開始時点の id を記録
      final incidentsBefore = IncidentTracker.instance.all;
      final lastIncidentIdBefore =
          incidentsBefore.isEmpty ? -1 : incidentsBefore.last.id;

      // v1.4: 裏画面 (Navigator.push で隠された旧画面) の id を叩いた時の警告。
      //       実行自体はブロックせず (debug 用にあえて触る場合があるため) 注釈だけ返す。
      final wasHidden = ActionRegistry.instance.get(id) != null &&
          !ActionRegistry.instance.isVisible(id);

      try {
        final result =
            await ActionRegistry.instance.invoke(id, actionParams);
        final response = <String, dynamic>{'ok': true, 'result': result};
        if (wasHidden) {
          response['wasHiddenAtInvoke'] = true;
          response['hint'] =
              '⚠ "$id" は現在 active な Route 上に居ない (裏画面に残った widget の可能性)。'
              'GET /actions で visible な id を確認、または `?all=true` で全件確認。';
        }

        if (autoAfter) {
          try {
            await _waitFor({'idle': true, 'timeout': 800});
            final snap = DevInspector.instance.flatSnapshot();
            // v0.9: action 中に発生した Incident を取りこぼさない
            await IncidentTracker.instance.flush();
            final newIncidents = IncidentTracker.instance.all
                .where((i) => i.id > lastIncidentIdBefore)
                .map((i) => i.toListJson())
                .toList();
            response['after'] = {
              'screen': snap['screen'],
              'route': snap['route'],
              'elementCount': snap['elementCount'],
              'registeredActionCount':
                  (snap['registeredActions'] as List).length,
              if (newIncidents.isNotEmpty) 'newIncidents': newIncidents,
              if (newIncidents.isNotEmpty)
                'hint':
                    '⚠ ${newIncidents.length} new incident(s) during this action. '
                        'GET /incidents/{id} for full context.',
            };
          } catch (_) {
            // after 取得失敗は黙殺 (action 自体は成功してる)
          }
        }
        return _json(response);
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
      Offset? near;
      if (q['x'] != null && q['y'] != null) {
        final x = double.tryParse(q['x']!);
        final y = double.tryParse(q['y']!);
        if (x != null && y != null) near = Offset(x, y);
      }
      final limit = int.tryParse(q['limit'] ?? '') ?? 50;
      final hits = DevInspector.instance.find(
        text: q['text'],
        type: q['type'],
        keyContains: q['key'],
        intent: q['intent'],
        near: near,
        limit: limit,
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
    // POST /scenario (旧 /script、互換のため両方残す)
    // step バリエーション:
    //   {id: 'foo', params?: {...}}         登録 action 実行
    //   {wait: ms}                          指定 ms 待機
    //   {gesture: {type:'tap', x, y, ...}}  ジェスチャ実行
    //   {snapshot: true} / {screenshot: true} / {state: true} / {logs: true}
    Future<shelf.Response> runScenario(shelf.Request req) async {
      final body = await req.readAsString();
      Map<String, dynamic> spec;
      try {
        spec = (jsonDecode(body) as Map).cast<String, dynamic>();
      } catch (e) {
        return _error(400, 'Invalid JSON: $e');
      }
      final steps = (spec['steps'] as List?) ?? const [];
      final results = <Map<String, dynamic>>[];

      // v0.8: scenario 実行中に発生した Incident を自動で結果に含めるため、
      // 開始時の最大 id を覚えておく。
      final incidentsBefore = IncidentTracker.instance.all;
      final lastIncidentIdBefore =
          incidentsBefore.isEmpty ? -1 : incidentsBefore.last.id;
      for (final raw in steps) {
        final step = (raw as Map).cast<String, dynamic>();
        try {
          if (step.containsKey('wait')) {
            final ms = (step['wait'] as num).toInt();
            await Future.delayed(Duration(milliseconds: ms));
            results.add({'step': step, 'ok': true, 'waited': ms});
          } else if (step.containsKey('id')) {
            final id = step['id'] as String;
            final p = (step['params'] as Map?)?.cast<String, dynamic>() ?? {};
            final r = await ActionRegistry.instance.invoke(id, p);
            results.add({'step': step, 'ok': true, 'result': r});
          } else if (step.containsKey('gesture')) {
            final g = (step['gesture'] as Map).cast<String, dynamic>();
            final type = (g['type'] as String?) ?? 'tap';
            double? n(dynamic v) => v == null ? null : (v as num).toDouble();
            switch (type) {
              case 'tap':
                await GestureSimulator.instance
                    .tap(Offset(n(g['x'])!, n(g['y'])!));
                break;
              case 'double_tap':
                await GestureSimulator.instance
                    .doubleTap(Offset(n(g['x'])!, n(g['y'])!));
                break;
              case 'long_press':
                await GestureSimulator.instance.longPress(
                  Offset(n(g['x'])!, n(g['y'])!),
                  hold: Duration(
                      milliseconds:
                          (g['holdMs'] as num?)?.toInt() ?? 600),
                );
                break;
              case 'swipe':
              case 'drag':
                await GestureSimulator.instance.swipe(
                  from: Offset(n(g['fromX'])!, n(g['fromY'])!),
                  to: Offset(n(g['toX'])!, n(g['toY'])!),
                  duration: Duration(
                      milliseconds:
                          (g['durationMs'] as num?)?.toInt() ?? 300),
                  steps: (g['steps'] as num?)?.toInt() ?? 20,
                );
                break;
              default:
                throw StateError('unknown gesture type: $type');
            }
            results.add({'step': step, 'ok': true});
          } else if (step.containsKey('wait_for')) {
            final p = (step['wait_for'] as Map).cast<String, dynamic>();
            final r = await _waitFor(p);
            results.add({'step': step, ...r});
          } else if (step.containsKey('assert')) {
            final a = (step['assert'] as Map).cast<String, dynamic>();
            final r = _runAssertion(a);
            results.add({'step': step, ...r});
            if (r['ok'] != true && spec['failFast'] == true) {
              return _json({
                'ok': false,
                'count': results.length,
                'failedAt': results.length - 1,
                'steps': results,
              });
            }
          } else if (step['snapshot'] == true) {
            results.add({
              'step': step,
              'ok': true,
              'snapshot': DevInspector.instance.flatSnapshot(),
            });
          } else if (step['state'] == true) {
            results.add({
              'step': step,
              'ok': true,
              'state': {
                'providers': StateObserverRegistry.latest,
              },
            });
          } else if (step['logs'] == true) {
            final n = (step['n'] as num?)?.toInt() ?? 20;
            results.add({
              'step': step,
              'ok': true,
              'logs': DevLogger.instance
                  .getLast(n)
                  .map((e) => e.toJson())
                  .toList(),
            });
          } else {
            results.add({'step': step, 'ok': false, 'error': 'unknown step'});
          }
        } catch (e) {
          results.add({'step': step, 'ok': false, 'error': e.toString()});
        }
      }
      // v0.9: in-flight な capture() を待ってから取りこぼし防止
      await IncidentTracker.instance.flush();
      final newIncidents = IncidentTracker.instance.all
          .where((i) => i.id > lastIncidentIdBefore)
          .map((i) => i.toListJson())
          .toList();

      return _json({
        'ok': newIncidents.isEmpty,
        'count': results.length,
        'steps': results,
        if (newIncidents.isNotEmpty) 'newIncidents': newIncidents,
        if (newIncidents.isNotEmpty)
          'hint':
              '⚠ ${newIncidents.length} new incident(s) occurred during this scenario. '
                  'Inspect with GET /incidents/{id} for full context.',
      });
    }

    router.post('/scenario', runScenario);
    router.post('/script', runScenario); // 後方互換

    // ---- アプリ論理 restart (v0.7) ----
    //
    // POST /restart-app
    //   アプリ側で `DevServer.instance.onRestartRequested` を登録してあれば
    //   それを呼ぶ。未登録なら 501。完全 force-stop は MCP の restart_app tool
    //   (adb 経由) を使う。
    router.post('/restart-app', (shelf.Request req) async {
      final cb = onRestartRequested;
      if (cb == null) {
        return _error(
          501,
          'onRestartRequested is not registered. '
          'In your app code: `DevServer.instance.onRestartRequested = () async {...};` '
          'For a hard restart, use the MCP `restart_app` tool instead (adb-based).',
        );
      }
      try {
        await cb();
        return _json({'ok': true, 'kind': 'logical-restart'});
      } catch (e, st) {
        DevLogger.instance.error('onRestartRequested failed: $e',
            error: e, stackTrace: st, tag: 'DevServer');
        return _error(500, e.toString());
      }
    });

    // ---- テキスト入力 (v0.7) ----
    //
    // POST /input
    //   body:
    //     {text: "..."} は必須
    //     ターゲット指定 (いずれか 1 つ必須):
    //       focused: true      現在 focus 中の EditableText
    //       x, y               その座標を含む最初の EditableText
    //       index: N           画面上の N 番目 (0-indexed) の EditableText
    //     append: true         末尾追加 (default: 全置換)
    //
    // 戻り値: {ok, how, newText, bounds?}
    router.post('/input', (shelf.Request req) async {
      final body = await req.readAsString();
      Map<String, dynamic> p;
      try {
        p = (jsonDecode(body) as Map).cast<String, dynamic>();
      } catch (e) {
        return _error(400, 'Invalid JSON: $e');
      }
      final text = p['text'] as String?;
      if (text == null) return _error(400, '"text" is required');
      final append = p['append'] == true;

      EditableText? target;
      String how;
      if (p['focused'] == true) {
        target = TextInputHelper.focused();
        how = 'focused';
      } else if (p['x'] is num && p['y'] is num) {
        final off = Offset(
            (p['x'] as num).toDouble(), (p['y'] as num).toDouble());
        final list = TextInputHelper.findAll(at: off);
        target = list.isNotEmpty ? list.first : null;
        how = 'at(${off.dx},${off.dy})';
      } else if (p['index'] is num) {
        final idx = (p['index'] as num).toInt();
        final list = TextInputHelper.findAll();
        target = idx >= 0 && idx < list.length ? list[idx] : null;
        how = 'index($idx)/${TextInputHelper.findAll().length}';
      } else {
        return _error(
          400,
          'specify exactly one of: focused:true, x+y, index:N',
        );
      }

      if (target == null) {
        return _error(404, 'no EditableText found ($how)');
      }

      try {
        TextInputHelper.setText(target, text, append: append);
      } catch (e, st) {
        DevLogger.instance.error('setText failed: $e',
            error: e, stackTrace: st, tag: 'DevServer');
        return _error(500, e.toString());
      }
      final rect = TextInputHelper.boundsOf(target);
      return _json({
        'ok': true,
        'how': how,
        'newText': target.controller.text,
        if (rect != null)
          'bounds': [rect.left, rect.top, rect.width, rect.height],
      });
    });

    // ---- 賢い待ち (v0.7) ----
    //
    // POST /wait_for
    //   body:
    //     {text: "完了"}              snapshot 内に text を含む要素が出るまで
    //     {text: "完了", exact: true}  完全一致
    //     {type: "Text"}              指定 Widget type が出るまで
    //     {id: "new-song-card"}       登録 action ID が出現するまで
    //     {idle: true}                3 フレーム連続で transient コールバック空になるまで
    //     {timeout: 5000}             ms (default 5000)
    //     {interval: 100}             ポーリング間隔 ms (default 100)
    //
    // 戻り値:
    //   { ok: true, found: true,  matched: {...}, elapsed: <ms> }
    //   { ok: true, idle:  true,                  elapsed: <ms> }
    //   { ok: false, timeout: true, elapsed: <ms>, criteria: {...} }
    router.post('/wait_for', (shelf.Request req) async {
      final body = await req.readAsString();
      Map<String, dynamic> p;
      try {
        p = body.isEmpty
            ? <String, dynamic>{}
            : (jsonDecode(body) as Map).cast<String, dynamic>();
      } catch (e) {
        return _error(400, 'Invalid JSON: $e');
      }
      final result = await _waitFor(p);
      return _json(result);
    });

    // ---- ジェスチャ API (v0.3) ----
    // POST /gesture { type: tap|double_tap|long_press|swipe,
    //   x, y           (tap系)
    //   fromX,fromY,toX,toY,durationMs,steps (swipe)
    //   holdMs         (long_press) }
    router.post('/gesture', (shelf.Request req) async {
      final body = await req.readAsString();
      Map<String, dynamic> p;
      try {
        p = (jsonDecode(body) as Map).cast<String, dynamic>();
      } catch (e) {
        return _error(400, 'Invalid JSON: $e');
      }
      final type = (p['type'] as String?) ?? 'tap';
      double? toNum(dynamic v) => v == null ? null : (v as num).toDouble();
      try {
        switch (type) {
          case 'tap':
            final x = toNum(p['x']);
            final y = toNum(p['y']);
            if (x == null || y == null) return _error(400, 'tap requires x,y');
            await GestureSimulator.instance.tap(Offset(x, y));
            break;
          case 'double_tap':
            final x = toNum(p['x']);
            final y = toNum(p['y']);
            if (x == null || y == null) {
              return _error(400, 'double_tap requires x,y');
            }
            await GestureSimulator.instance.doubleTap(Offset(x, y));
            break;
          case 'long_press':
            final x = toNum(p['x']);
            final y = toNum(p['y']);
            final hold = (p['holdMs'] as num?)?.toInt() ?? 600;
            if (x == null || y == null) {
              return _error(400, 'long_press requires x,y');
            }
            await GestureSimulator.instance.longPress(
              Offset(x, y),
              hold: Duration(milliseconds: hold),
            );
            break;
          case 'swipe':
          case 'drag':
            final fx = toNum(p['fromX']);
            final fy = toNum(p['fromY']);
            final tx = toNum(p['toX']);
            final ty = toNum(p['toY']);
            final dur = (p['durationMs'] as num?)?.toInt() ?? 300;
            final steps = (p['steps'] as num?)?.toInt() ?? 20;
            if (fx == null || fy == null || tx == null || ty == null) {
              return _error(400, 'swipe requires fromX,fromY,toX,toY');
            }
            await GestureSimulator.instance.swipe(
              from: Offset(fx, fy),
              to: Offset(tx, ty),
              duration: Duration(milliseconds: dur),
              steps: steps,
            );
            break;
          default:
            return _error(400, 'unknown gesture type: $type');
        }
        return _json({'ok': true, 'type': type});
      } catch (e, st) {
        DevLogger.instance
            .error('gesture failed: $e', error: e, stackTrace: st, tag: 'DevServer');
        return _error(500, e.toString());
      }
    });

    // ---- 状態 dump (v0.2 / v0.9 で bridge 化) ----
    //
    // GET /state → 全 Provider の現在値を JSON で返す。
    // 本体は Riverpod に依存せず、`StateObserverRegistry.bridge` 経由で取得する。
    // Riverpod を使う場合は `flutter_claude_dev_riverpod` の
    // `KumaStateObserver()` を `FlutterClaudeDev.init(stateObserver: ...)`
    // に渡すこと。
    router.get('/state', (shelf.Request req) {
      final latest = StateObserverRegistry.latest;
      return _json({
        'count': latest.length,
        'providers': latest,
        if (StateObserverRegistry.bridge == null)
          'hint':
              'No StateObserverBridge registered. For Riverpod apps, add the '
                  'flutter_claude_dev_riverpod package and pass KumaStateObserver() '
                  'to FlutterClaudeDev.init(stateObserver: ...).',
      });
    });

    // ---- UI スナップショット API (v0.2) ----
    // GET /snapshot → 画面上の意味ある要素を 1 レスポンスで（AI 観測向け軽量サマリ）
    // v1.4: `?all=true` で裏画面の KumaInteractive も含める (debug用)。
    router.get('/snapshot', (shelf.Request req) async {
      final includeHidden = req.url.queryParameters['all'] == 'true';
      try {
        return _json(DevInspector.instance
            .flatSnapshot(includeHiddenActions: includeHidden));
      } catch (e, st) {
        DevLogger.instance.error('snapshot failed: $e',
            error: e, stackTrace: st, tag: 'DevServer');
        return _error(500, e.toString());
      }
    });

    // ---- スクショ API (v0.2 / v0.8 で auto-idle 内蔵) ----
    //
    // GET /screenshot?ratio=1.0&wait=auto&waitMs=800
    //   ratio:    pixel ratio (0.25-3.0, default 1.0)
    //   wait:     'auto' (default) = idle 待ち実施 / 'none' = 待たない
    //   waitMs:   idle 待ちの上限 (default 800)
    //
    // **Default で idle 待ちが入る**ので、AI が wait_for を忘れても
    // 半端なフレームを掴むことが減る。緊急で skip したい時は ?wait=none。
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
      final wait = req.url.queryParameters['wait'] ?? 'auto';
      final waitMs = int.tryParse(
            req.url.queryParameters['waitMs'] ?? '800',
          ) ??
          800;
      try {
        // v0.8/0.9: デフォで描画 idle を待つ + 1 フレーム持ち越し。
        // idle:true は「次フレーム未スケジュール」を見るだけで、
        // GPU/raster 完了は保証されないため、addPostFrameCallback で
        // もう 1 フレーム待って実際に描画されたフレームを掴む。
        if (wait != 'none' && waitMs > 0) {
          await _waitFor({'idle': true, 'timeout': waitMs});
          final c = Completer<void>();
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!c.isCompleted) c.complete();
          });
          // 安全弁: addPostFrameCallback が引数の制約で呼ばれない場合に備えて
          // 短いタイムアウトで諦める
          await c.future.timeout(
            const Duration(milliseconds: 200),
            onTimeout: () {},
          );
        }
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
            'X-Auto-Idle-Wait': wait,
          },
        );
      } catch (e, st) {
        DevLogger.instance.error('screenshot failed: $e',
            error: e, stackTrace: st, tag: 'DevServer');
        return _error(500, e.toString());
      }
    });

    // ---- デバッグ用: 任意のエラーを発火 (Incident の動作確認) ----
    router.post('/debug/raise', (shelf.Request req) async {
      final body = await req.readAsString();
      String message = 'manual test error';
      try {
        final j = jsonDecode(body) as Map;
        message = (j['message'] as String?) ?? message;
      } catch (_) {}
      // FlutterError ルートに流す
      FlutterError.reportError(FlutterErrorDetails(
        exception: Exception(message),
        library: 'flutter_claude_dev',
        context: ErrorDescription('POST /debug/raise'),
      ));
      return _json({'ok': true, 'raised': message});
    });

    // ---- Baseline (ビジュアル回帰テスト) (v0.7) ----
    //
    // POST  /baseline/save?name=foo&ratio=1.0    現在画面を baseline として保存
    // GET   /baseline                            登録済み一覧
    // GET   /baseline/get?name=foo               保存した PNG を返す
    // GET   /baseline/diff?name=foo[&threshold=30]
    //                                            現在画面との diff PNG (違う pixel 赤)
    //                                            ヘッダ X-Diff-* に統計を入れる
    // DELETE /baseline?name=foo                  1 件削除
    // POST  /baseline/clear                      全削除
    router.post('/baseline/save', (shelf.Request req) async {
      final name = req.url.queryParameters['name'];
      if (name == null || name.isEmpty) {
        return _error(400, 'query param "name" is required');
      }
      if (!Screenshotter.instance.isReady) {
        return _error(503,
            'Screenshotter not initialized. Wrap root with KumaRoot.');
      }
      final ratio = double.tryParse(
              req.url.queryParameters['ratio'] ?? '1.0') ??
          1.0;
      final png = await Screenshotter.instance
          .capturePng(pixelRatio: ratio.clamp(0.25, 3.0));
      if (png == null) {
        return _error(500, 'capturePng returned null');
      }
      BaselineStore.instance.save(name, png);
      return _json({
        'ok': true,
        'name': name,
        'bytes': png.length,
      });
    });

    router.get('/baseline', (shelf.Request req) {
      final list = BaselineStore.instance.listing();
      return _json({'count': list.length, 'baselines': list});
    });

    router.get('/baseline/get', (shelf.Request req) {
      final name = req.url.queryParameters['name'];
      if (name == null) return _error(400, '"name" required');
      final png = BaselineStore.instance.get(name);
      if (png == null) return _error(404, 'no baseline named "$name"');
      return shelf.Response.ok(png, headers: {
        'Content-Type': 'image/png',
        'Content-Length': png.length.toString(),
      });
    });

    router.get('/baseline/diff', (shelf.Request req) async {
      final name = req.url.queryParameters['name'];
      if (name == null) return _error(400, '"name" required');
      if (!Screenshotter.instance.isReady) {
        return _error(503, 'Screenshotter not initialized');
      }
      final ratio = double.tryParse(
              req.url.queryParameters['ratio'] ?? '1.0') ??
          1.0;
      final threshold = int.tryParse(
              req.url.queryParameters['threshold'] ?? '30') ??
          30;
      final current = await Screenshotter.instance
          .capturePng(pixelRatio: ratio.clamp(0.25, 3.0));
      if (current == null) return _error(500, 'capture failed');
      final sw = Stopwatch()..start();
      final res = await BaselineStore.instance.diffAsync(
        name,
        current,
        threshold: threshold,
      );
      sw.stop();
      if (res == null) return _error(404, 'no baseline named "$name"');
      final png = res['png'] as List<int>;
      return shelf.Response.ok(png, headers: {
        'Content-Type': 'image/png',
        'Content-Length': png.length.toString(),
        'X-Diff-Pixels': '${res['diffPixels']}',
        'X-Diff-Total': '${res['totalPixels']}',
        'X-Diff-Ratio': '${res['diffRatio']}',
        'X-Diff-SizeChanged': '${res['sizeChanged']}',
        'X-Diff-ComputedMs': '${sw.elapsedMilliseconds}',
      });
    });

    router.delete('/baseline', (shelf.Request req) {
      final name = req.url.queryParameters['name'];
      if (name == null) return _error(400, '"name" required');
      final ok = BaselineStore.instance.remove(name);
      return ok ? _json({'ok': true}) : _error(404, 'not found');
    });

    router.post('/baseline/clear', (shelf.Request req) {
      BaselineStore.instance.clear();
      return _json({'ok': true});
    });

    // ---- Annotation: 人間が画面に描いた指示 (v0.7) ----
    //
    // Web ダッシュボードのスクショ上にマウスで描いた矩形/矢印/自由線 +
    // テキスト注釈を保存する。AI が `mcp call get_annotations` で取得して、
    // UI 修正計画に反映する流れ。
    //
    // POST   /annotations             { shape, bounds:[x,y,w,h], path?, note?, color?, screen?, route? }
    // GET    /annotations             一覧
    // GET    /annotations/{id}        1 件
    // DELETE /annotations/{id}        1 件削除
    // POST   /annotations/clear       全消去
    router.post('/annotations', (shelf.Request req) async {
      final body = await req.readAsString();
      Map<String, dynamic> j;
      try {
        j = (jsonDecode(body) as Map).cast<String, dynamic>();
      } catch (e) {
        return _error(400, 'Invalid JSON: $e');
      }
      Annotation a;
      try {
        a = AnnotationStore.instance.add(j);
      } on ArgumentError catch (e) {
        return _error(400, 'invalid annotation: ${e.message}');
      }
      DevLogger.instance.info(
        '🖊 annotation #${a.id} ${a.shape} '
        'bounds=${a.bounds.map((v) => v.toStringAsFixed(0)).toList()} '
        'note=${a.note != null ? "\"${a.note}\"" : "—"}',
        tag: 'Annotation',
      );
      return _json({'ok': true, 'annotation': a.toJson()});
    });

    router.get('/annotations', (shelf.Request req) {
      final items = AnnotationStore.instance.all;
      return _json({
        'count': items.length,
        'annotations': items.map((a) => a.toJson()).toList(),
      });
    });

    router.get('/annotations/<id|[0-9]+>',
        (shelf.Request req, String id) {
      final a = AnnotationStore.instance.byId(int.parse(id));
      if (a == null) return _error(404, 'annotation $id not found');
      return _json(a.toJson());
    });

    router.delete('/annotations/<id|[0-9]+>',
        (shelf.Request req, String id) {
      final ok = AnnotationStore.instance.remove(int.parse(id));
      if (!ok) return _error(404, 'annotation $id not found');
      return _json({'ok': true});
    });

    router.post('/annotations/clear', (shelf.Request req) {
      AnnotationStore.instance.clear();
      return _json({'ok': true});
    });

    // ---- Incident (エラー現場保存) (v0.7) ----
    //
    // GET /incidents               一覧 (軽量、スクショ抜き)
    // GET /incidents/{id}          詳細 (snapshot + state + ログ全部)
    // GET /incidents/{id}/screenshot  PNG をそのまま返す
    // POST /incidents/clear        全消去
    router.get('/incidents', (shelf.Request req) {
      final list = IncidentTracker.instance.all;
      return _json({
        'count': list.length,
        'incidents': list.map((i) => i.toListJson()).toList(),
      });
    });

    router.get('/incidents/<id|[0-9]+>', (shelf.Request req, String id) {
      final inc = IncidentTracker.instance.byId(int.parse(id));
      if (inc == null) return _error(404, 'incident $id not found');
      final includePng =
          req.url.queryParameters['screenshot'] == 'base64';
      return _json(inc.toDetailJson(includeScreenshotBase64: includePng));
    });

    router.get('/incidents/<id|[0-9]+>/screenshot',
        (shelf.Request req, String id) {
      final inc = IncidentTracker.instance.byId(int.parse(id));
      if (inc == null) return _error(404, 'incident $id not found');
      final png = inc.screenshotPng;
      if (png == null) {
        return _error(404, 'no screenshot for incident $id');
      }
      return shelf.Response.ok(
        png,
        headers: {
          'Content-Type': 'image/png',
          'Content-Length': png.length.toString(),
        },
      );
    });

    router.post('/incidents/clear', (shelf.Request req) {
      IncidentTracker.instance.clear();
      return _json({'ok': true});
    });

    // ---- ホットリロード補助: VM Service URL を露出 (v0.5) ----
    // 外部 (Mac 側のスクリプト/MCP) がこの URL に WebSocket で繋いで
    // reloadSources を投げると、コード変更を再ビルドなしで反映できる。
    router.get('/vm-service', (shelf.Request req) async {
      try {
        final info = await developer.Service.getInfo();
        final uri = info.serverUri;
        if (uri == null) {
          return _error(503, 'VM Service not available (release build?)');
        }
        // ws:// 形式に変換
        final wsPath =
            uri.path.endsWith('/') ? '${uri.path}ws' : '${uri.path}/ws';
        final wsUri = uri.replace(scheme: 'ws', path: wsPath);
        return _json({
          'serverUri': uri.toString(),
          'wsUri': wsUri.toString(),
        });
      } catch (e, st) {
        DevLogger.instance.error('vm-service failed: $e',
            error: e, stackTrace: st, tag: 'DevServer');
        return _error(500, e.toString());
      }
    });

    // ---- Cross-engine bridge (v1.5) ----
    // 同一アプリ内の別 FlutterEngine (例: フローティングオーバーレイ) との
    // 双方向通信。`KumaOverlayBridge` がこの endpoint を叩く。
    // POST /bridge/<channel>     1-shot request → response
    // WS   /bridge/<channel>/ws  publish() された event を stream
    router.post('/bridge/<channel>', (shelf.Request req, String channel) async {
      final body = await req.readAsString();
      dynamic payload;
      try {
        if (body.isNotEmpty) {
          final data = jsonDecode(body) as Map<String, dynamic>;
          payload = data['payload'];
        }
      } catch (e) {
        return _error(400, 'Invalid JSON: $e');
      }
      try {
        final result = await KumaOverlayBridge.instance
            .handleIncomingRequest(channel, payload);
        return _json({'ok': true, 'result': result});
      } catch (e, st) {
        DevLogger.instance.error(
          'bridge handler failed: $channel',
          error: e,
          stackTrace: st,
          tag: 'OverlayBridge',
        );
        return shelf.Response(
          500,
          body: jsonEncode({'ok': false, 'error': e.toString()}),
          headers: {'Content-Type': 'application/json; charset=utf-8'},
        );
      }
    });

    router.get('/bridge/<channel>/ws',
        (shelf.Request req, String channel) {
      final handler = webSocketHandler((WebSocketChannel ch, _) {
        DevLogger.instance.info(
          'bridge WS subscriber connected: $channel',
          tag: 'OverlayBridge',
        );
        final s = KumaOverlayBridge.instance.getOrCreatePublishStream(channel);
        final sub = s.stream.listen((event) {
          try {
            ch.sink.add(jsonEncode(event));
          } catch (_) {}
        });
        ch.stream.listen((_) {}, onDone: () {
          sub.cancel();
          DevLogger.instance.info(
            'bridge WS subscriber disconnected: $channel',
            tag: 'OverlayBridge',
          );
        }, onError: (_) {
          sub.cancel();
        });
      });
      return handler(req);
    });

    // ---- WebSocket: ログ realtime stream (v0.5) ----
    // ws://127.0.0.1:8765/ws/logs に接続すると、新ログが JSON line で push される
    router.get('/ws/logs', webSocketHandler((WebSocketChannel ch, _) {
      DevLogger.instance.info('WS log subscriber connected', tag: 'DevServer');
      final sub = DevLogger.instance.stream.listen((entry) {
        try {
          ch.sink.add(jsonEncode(entry.toJson()));
        } catch (_) {}
      });
      ch.stream.listen((_) {}, onDone: () {
        sub.cancel();
        DevLogger.instance
            .info('WS log subscriber disconnected', tag: 'DevServer');
      }, onError: (_) {
        sub.cancel();
      });
    }));

    // ---- 404 ----
    router.all('/<ignored|.*>', (shelf.Request req) {
      return _error(404, 'Not found: ${req.url}');
    });

    return router;
  }

  /// `/recommend_next` のロジック。状況を見てルールベースで提案。
  Map<String, dynamic> _recommendNext() {
    final suggestions = <Map<String, dynamic>>[];
    final tracker = UsageTracker.instance;

    // 1. annotation (人間が描いた指示) 未読
    final annCount = AnnotationStore.instance.all.length;
    if (annCount > 0) {
      // 直近 annotation 取得していない場合は最優先
      if (!tracker.calledRecently('/annotations', withinSec: 600)) {
        suggestions.add({
          'priority': 'high',
          'reason': '🖊 人間が画面上に描いた指示が $annCount 件保留中',
          'action': 'GET /annotations',
          'mcp': 'mcp call flutter-claude-dev/get_annotations',
        });
      }
    }

    // 2. incident (エラー) 未確認
    final incCount = IncidentTracker.instance.all.length;
    if (incCount > 0) {
      if (!tracker.calledRecently('/incidents', withinSec: 300)) {
        suggestions.add({
          'priority': 'high',
          'reason': '⚠ Incident が $incCount 件 (FlutterError 自動凍結済)',
          'action': 'GET /incidents',
          'mcp': 'mcp call flutter-claude-dev/get_incidents',
        });
      }
    }

    // 3. 直近 screenshot 大量 + snapshot/find 少ない → 「画像だけ見てる」アンチ
    final recentSshot = tracker.recent(20)
        .where((e) => e.path == '/screenshot')
        .length;
    final recentSnap = tracker.recent(20)
        .where((e) => e.path == '/snapshot')
        .length;
    if (recentSshot >= 5 && recentSnap == 0) {
      suggestions.add({
        'priority': 'medium',
        'reason': 'screenshot $recentSshot 回呼んでるが snapshot 未使用。'
            'AI は座標より「画面に何があるか」を知る方が確実',
        'action': 'GET /snapshot',
        'mcp': 'mcp call flutter-claude-dev/snapshot',
      });
    }

    // 4. tap 連発 + scenario 0 → 「バラ操作」アンチ
    final recentTap = tracker.recent(20)
        .where((e) => e.path == '/action' && e.method == 'POST')
        .length;
    final recentScenario = tracker.recent(20)
        .where((e) => e.path == '/scenario' || e.path == '/script')
        .length;
    if (recentTap >= 4 && recentScenario == 0) {
      suggestions.add({
        'priority': 'medium',
        'reason': 'tap を $recentTap 回バラで呼んでる。複数操作は scenario で'
            'まとめると assert + wait_for + snapshot まで 1 リクエストで済む',
        'action': 'POST /scenario',
        'mcp': 'mcp call flutter-claude-dev/scenario',
      });
    }

    // 5. baseline 系 0 回 → 視覚回帰未活用
    if (tracker.countOf('/baseline/save') == 0 &&
        tracker.countOf('/baseline/diff') == 0 &&
        tracker.all.length > 20) {
      suggestions.add({
        'priority': 'low',
        'reason': 'baseline 系まだ未使用。UI 変更前に save → 後で diff '
            'で視覚回帰を pixel 単位検知できる',
        'action': 'POST /baseline/save?name=...',
        'mcp': 'mcp call flutter-claude-dev/baseline_save',
      });
    }

    // 6. wait_for 未使用 + sleep 系痕跡 (まあ tracker からは見えないが念のため)
    if (tracker.all.length > 10 && tracker.countOf('/wait_for') == 0) {
      suggestions.add({
        'priority': 'low',
        'reason': 'wait_for 未使用。Future.delayed / sleep より精度高い',
        'action': 'POST /wait_for',
        'mcp': 'mcp call flutter-claude-dev/wait_for',
      });
    }

    // 7. annotation 0 + 何も発見できない → ユーザーに聞け
    if (suggestions.isEmpty) {
      suggestions.add({
        'priority': 'info',
        'reason': '特に緊急の推奨なし。状態は健全',
        'action': 'continue current work or ask the user for next step',
      });
    }

    return {
      'top3': suggestions.take(3).toList(),
      'allSuggestions': suggestions,
      'session': {
        'totalApiCalls': tracker.all.length,
        'pendingAnnotations': annCount,
        'incidents': incCount,
      },
    };
  }

  /// `/usage_stats` の中身。ツール使用回数 + 未使用機能リマインダー。
  Map<String, dynamic> _usageStats() {
    final agg = UsageTracker.instance.aggregate();
    final sorted = agg.entries.toList()
      ..sort((a, b) => b.value.count.compareTo(a.value.count));

    // 主要 endpoint で使われてないもの
    const featureEndpoints = {
      '/screenshot': '画像取得',
      '/snapshot': '画面要素一覧',
      '/state': 'Provider 値',
      '/actions': '登録 KumaInteractive 一覧',
      '/action': 'ID 経由タップ',
      '/gesture': '座標タップ',
      '/input': 'TextField 直書き',
      '/wait_for': '賢い待ち',
      '/scenario': 'バッチ実行',
      '/find': '要素検索',
      '/incidents': 'エラー凍結',
      '/annotations': '人間の指示',
      '/baseline/save': '基準保存',
      '/baseline/diff': '視覚回帰',
      '/tree': 'Widget 階層',
      '/restart-app': 'アプリ再起動',
    };
    final neverUsed = <String>[];
    for (final entry in featureEndpoints.entries) {
      if (UsageTracker.instance.countOf(entry.key) == 0) {
        neverUsed.add('${entry.key} (${entry.value})');
      }
    }

    return {
      'totalCalls': UsageTracker.instance.all.length,
      'topUsed': sorted.take(8).map((e) => {
            'path': e.key,
            'count': e.value.count,
            'lastUsed': e.value.last?.toIso8601String(),
          }).toList(),
      'neverUsedFeatures': neverUsed,
      'tip': neverUsed.length > 5
          ? '⚠ ${neverUsed.length}/${featureEndpoints.length} feature 未使用。'
              '/help と AGENTS.md で機能カタログを確認推奨'
          : null,
    };
  }

  /// `/help` の中身。「忘れさせない」ための自己説明。
  /// AGENTS.md と同じ情報を機械可読 JSON で返す。
  Map<String, dynamic> _helpJson() {
    return {
      'package': 'flutter_claude_dev',
      'packageVersion': packageVersion,
      'app': appName,
      'appVersion': appVersion,
      'tagline':
          'AI と一緒に Flutter アプリを開発するための神経系。25 MCP tools + Web ダッシュボード',
      'cheatsheet': {
        'observation': {
          'screenshot': 'GET /screenshot?ratio=N. 画面を PNG で返す。事前に wait_for {idle:true} 推奨。',
          'snapshot': 'GET /snapshot. 画面要素の flat list (bounds + text)。AI 観測用。',
          'tree': 'GET /tree?depth=N. 全 Widget 階層 (リッチだが重い)。',
          'state': 'GET /state. Riverpod Provider 値 dump。',
          'list_actions': 'GET /actions. 押せる KumaInteractive 一覧。',
          'find_elements':
              'GET /find?intent=送信. **intent パラメータが最強**。同義語辞書 (送信/追加/保存/削除/再生/停止 ...) で意味検索。',
        },
        'input': {
          'tap': 'POST /action {id}. 登録 action を押す。',
          'gesture':
              'POST /gesture {type:tap|swipe|drag|long_press|double_tap, x, y, ...}. 座標は find_elements の bounds 中心を使え。',
          'input_text':
              'POST /input {text, focused:true | x,y | index:N, append?}. TextField に直接書き込み。',
        },
        'flow_control': {
          'wait_for':
              'POST /wait_for {text|type|id|idle:true, timeout, interval, exact?}. **sleep の代わり、絶対これ使え**。',
          'scenario':
              'POST /scenario {steps:[...]}. **複数操作はバラさず必ずまとめる**。step shapes: {id,params?} / {wait:ms} / {wait_for:{...}} / {gesture:{...}} / {snapshot:true} / {state:true} / {logs:true,n?} / {assert:{...}}',
        },
        'quality_assurance': {
          'incidents':
              'GET /incidents. **エラー時の現場凍結**: スクショ + snapshot + state + 直近50ログ。FlutterError 自動キャプチャ。',
          'baseline_diff':
              'POST /baseline/save?name= → GET /baseline/diff?name= で違う pixel を赤くハイライトした PNG。X-Diff-* ヘッダで定量比較。',
          'assert in scenario':
              'scenario の step として {assert: {text_present, screen, state, action_exists, ...}}',
        },
        'human_to_ai': {
          'annotations':
              'GET /annotations. **人間がダッシュボード上にスクショに描いた指示**を取得。新セッション開始時に必ずチェック。',
        },
        'app_control': {
          'restart_app':
              'POST /restart-app (アプリ側コールバック登録要) or MCP tool restart_app (adb 経由 hard restart)',
          'hot_reload':
              'GET /vm-service → MCP tool hot_reload。`flutter run` 起動時のみ動作。',
        },
        'realtime': {
          'ws_logs':
              'ws://127.0.0.1:8765/ws/logs. ログ realtime push (ポーリング不要)。',
        },
      },
      'principles': [
        'sleep/Future.delayed の代わりに wait_for を使う',
        'adb shell screencap の代わりに /screenshot を使う (10倍速い)',
        'adb shell input tap の代わりに /gesture を使う',
        '操作と確認をバラさず scenario でまとめる (1往復で全部)',
        'エラー出たら必ず /incidents を見る (もう凍結済み)',
        '新セッション開始時に /annotations をチェック (人間の絵指示)',
        'find_elements は intent パラメータを最優先',
        'screenshot の前に wait_for {idle:true} を入れる',
      ],
      'session_checklist': [
        'GET /health で疎通確認',
        'GET /annotations で人間の指示確認 (あれば最優先)',
        'GET /incidents で過去のクラッシュ確認',
      ],
      'mcp_server': {
        'name': 'flutter-claude-dev',
        'tools_count': 25,
        'install':
            "claude mcp add flutter-claude-dev -- python /path/to/mcp/server.py",
      },
      'dashboard': 'open http://127.0.0.1:8765/ in browser',
      'docs': 'AGENTS.md in the package root',
    };
  }

  /// scenario の `{assert: {...}}` step を評価する。
  ///
  /// サポートする assertion (複数同時指定 OK、すべて満たした場合のみ ok=true):
  ///   text_present:  String  — snapshot 内の text にこの文字列が含まれる
  ///   text_absent:   String  — 含まれない
  ///   text_equals:   String  — 完全一致する text 要素がある
  ///   screen:        String  — 現在 screen 名が一致
  ///   route:         String  — 現在 route が一致
  ///   element_count_min: int — snapshot.elementCount 以上
  ///   element_count_max: int — snapshot.elementCount 以下
  ///   action_exists: String  — 登録 action ID が存在
  ///   state:         Map     — 指定キーすべての値が一致
  ///                            (key は Provider 名、value は文字列か number)
  ///
  /// 戻り値: { ok: bool, checks: [{name, ok, reason?}], failed?: [...] }
  Map<String, dynamic> _runAssertion(Map<String, dynamic> a) {
    final checks = <Map<String, dynamic>>[];

    Map<String, dynamic>? snap;
    bool needSnap = a.containsKey('text_present') ||
        a.containsKey('text_absent') ||
        a.containsKey('text_equals') ||
        a.containsKey('screen') ||
        a.containsKey('route') ||
        a.containsKey('element_count_min') ||
        a.containsKey('element_count_max');
    if (needSnap) {
      try {
        snap = DevInspector.instance.flatSnapshot();
      } catch (e) {
        return {'ok': false, 'error': 'snapshot failed: $e'};
      }
    }

    void add(String name, bool ok, [String? reason]) {
      checks.add({
        'name': name,
        'ok': ok,
        if (!ok && reason != null) 'reason': reason,
      });
    }
    final providerState = StateObserverRegistry.latest;

    // text_present
    if (a['text_present'] is String) {
      final needle = a['text_present'] as String;
      final hit = _findText(snap, contains: needle);
      add('text_present:$needle', hit != null,
          hit == null ? 'not found in any element' : null);
    }
    // text_absent
    if (a['text_absent'] is String) {
      final needle = a['text_absent'] as String;
      final hit = _findText(snap, contains: needle);
      add('text_absent:$needle', hit == null,
          hit != null ? 'found unexpectedly: ${hit['text']}' : null);
    }
    // text_equals
    if (a['text_equals'] is String) {
      final needle = a['text_equals'] as String;
      final hit = _findText(snap, equals: needle);
      add('text_equals:$needle', hit != null,
          hit == null ? 'no exact match' : null);
    }
    // screen
    if (a['screen'] is String) {
      final want = a['screen'] as String;
      final got = snap?['screen'];
      add('screen=$want', got == want,
          got != want ? 'got "$got"' : null);
    }
    // route
    if (a['route'] is String) {
      final want = a['route'] as String;
      final got = snap?['route'];
      add('route=$want', got == want,
          got != want ? 'got "$got"' : null);
    }
    // element_count_min
    if (a['element_count_min'] is num) {
      final min = (a['element_count_min'] as num).toInt();
      final got = (snap?['elementCount'] as num?)?.toInt() ?? 0;
      add('element_count>=$min', got >= min, 'got $got');
    }
    // element_count_max
    if (a['element_count_max'] is num) {
      final max = (a['element_count_max'] as num).toInt();
      final got = (snap?['elementCount'] as num?)?.toInt() ?? 0;
      add('element_count<=$max', got <= max, 'got $got');
    }
    // action_exists
    if (a['action_exists'] is String) {
      final id = a['action_exists'] as String;
      final exists = ActionRegistry.instance.get(id) != null;
      add('action_exists:$id', exists, exists ? null : 'not registered');
    }
    // state
    if (a['state'] is Map) {
      final wants = (a['state'] as Map).cast<String, dynamic>();
      final current = providerState;
      wants.forEach((k, want) {
        final got = current[k];
        // 緩い比較: 値 or toString() 一致
        final match = got == want || got?.toString() == want?.toString();
        add('state[$k]=${jsonEncode(want)}', match,
            match ? null : 'got ${jsonEncode(got)}');
      });
    }

    if (checks.isEmpty) {
      return {
        'ok': false,
        'error': 'empty assertion (no keys recognized)',
      };
    }
    final failed = checks.where((c) => c['ok'] != true).toList();
    return {
      'ok': failed.isEmpty,
      'checks': checks,
      if (failed.isNotEmpty) 'failedCount': failed.length,
    };
  }

  /// snapshot から最初にマッチする要素を返す
  Map<String, dynamic>? _findText(
    Map<String, dynamic>? snap, {
    String? contains,
    String? equals,
  }) {
    if (snap == null) return null;
    final elements = (snap['elements'] as List?) ?? const [];
    for (final raw in elements) {
      final e = raw as Map;
      final t = e['text']?.toString() ?? '';
      if (contains != null && t.isNotEmpty && t.contains(contains)) {
        return e.cast<String, dynamic>();
      }
      if (equals != null && t == equals) {
        return e.cast<String, dynamic>();
      }
    }
    return null;
  }

  /// 条件付きで待機 (POST /wait_for と scenario の {wait_for:...} step 共通実装)
  Future<Map<String, dynamic>> _waitFor(Map<String, dynamic> p) async {
    final timeoutMs = (p['timeout'] as num?)?.toInt() ?? 5000;
    final intervalMs = (p['interval'] as num?)?.toInt() ?? 100;
    final sw = Stopwatch()..start();

    // idle 待ち: 「次フレーム未スケジュール」+「フェーズが idle」を
    // 連続 N 回観測したら idle とみなす
    if (p['idle'] == true) {
      final binding = SchedulerBinding.instance;
      var idleFrames = 0;
      const requiredIdleFrames = 3;
      while (sw.elapsedMilliseconds < timeoutMs &&
          idleFrames < requiredIdleFrames) {
        await binding.endOfFrame;
        final isIdle = !binding.hasScheduledFrame &&
            binding.schedulerPhase == SchedulerPhase.idle;
        if (isIdle) {
          idleFrames++;
        } else {
          idleFrames = 0;
        }
      }
      sw.stop();
      return {
        'ok': idleFrames >= requiredIdleFrames,
        'idle': true,
        'idleFrames': idleFrames,
        'elapsed': sw.elapsedMilliseconds,
        if (idleFrames < requiredIdleFrames) 'timeout': true,
      };
    }

    final text = p['text'] as String?;
    final type = p['type'] as String?;
    final id = p['id'] as String?;
    final exact = p['exact'] == true;

    if (text == null && type == null && id == null) {
      return {
        'ok': false,
        'error': 'wait_for requires one of {text, type, id, idle:true}',
      };
    }

    while (sw.elapsedMilliseconds < timeoutMs) {
      // id (registered action) チェック
      if (id != null && ActionRegistry.instance.get(id) != null) {
        sw.stop();
        return {
          'ok': true,
          'found': true,
          'matched': {'kind': 'action', 'id': id},
          'elapsed': sw.elapsedMilliseconds,
        };
      }

      // snapshot から text/type マッチ
      if (text != null || type != null) {
        Map<String, dynamic>? snap;
        try {
          snap = DevInspector.instance.flatSnapshot();
        } catch (_) {}
        if (snap != null) {
          final elements = (snap['elements'] as List?) ?? const [];
          for (final raw in elements) {
            final e = raw as Map;
            if (text != null) {
              final t = e['text']?.toString() ?? '';
              if (t.isNotEmpty && (exact ? t == text : t.contains(text))) {
                sw.stop();
                return {
                  'ok': true,
                  'found': true,
                  'matched': e,
                  'elapsed': sw.elapsedMilliseconds,
                };
              }
            }
            if (type != null && e['type'] == type) {
              sw.stop();
              return {
                'ok': true,
                'found': true,
                'matched': e,
                'elapsed': sw.elapsedMilliseconds,
              };
            }
          }
        }
      }

      await Future.delayed(Duration(milliseconds: intervalMs));
    }

    sw.stop();
    return {
      'ok': false,
      'timeout': true,
      'elapsed': sw.elapsedMilliseconds,
      'criteria': p,
    };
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
        final origin = req.headers['origin'];
        if (req.method == 'OPTIONS') {
          return shelf.Response.ok('', headers: _corsHeaders(origin));
        }
        final resp = await inner(req);
        return resp.change(headers: {...resp.headers, ..._corsHeaders(origin)});
      };
    };
  }

  /// v0.9: CORS 許可は localhost / 127.0.0.1 / null (file://) のみ。
  ///
  /// `*` を返してた v0.8 までは、ユーザーがブラウザで悪意ある HTML を開いただけで
  /// `fetch('http://127.0.0.1:8765/gesture', ...)` で任意操作される可能性があった
  /// (Mac から adb forward 中に特に危険)。
  ///
  /// CSRF: POST には事前 preflight が要るが GET screenshot/snapshot は
  /// preflight 不要なので情報漏洩のリスクは残る。完全防御はトークンが必要だが、
  /// debug-only パッケージとしてはこれで十分。
  Map<String, String> _corsHeaders(String? origin) {
    final allowed = _isOriginAllowed(origin);
    return {
      if (allowed) 'Access-Control-Allow-Origin': origin ?? 'null',
      'Access-Control-Allow-Methods': 'GET, POST, OPTIONS, DELETE',
      'Access-Control-Allow-Headers': 'Content-Type',
      'Vary': 'Origin',
    };
  }

  static bool _isOriginAllowed(String? origin) {
    if (origin == null) return true; // 同一オリジン or curl
    if (origin == 'null') return true; // file:// (sandbox)
    final low = origin.toLowerCase();
    return low.startsWith('http://localhost') ||
        low.startsWith('https://localhost') ||
        low.startsWith('http://127.0.0.1') ||
        low.startsWith('https://127.0.0.1');
  }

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
        // v1.2: 使用履歴を残して /recommend_next で参照
        UsageTracker.instance.record(
          method: req.method,
          path: '/${req.url.path}',
          statusCode: resp.statusCode,
          durationMs: sw.elapsedMilliseconds,
        );
        return resp;
      };
    };
  }
}
