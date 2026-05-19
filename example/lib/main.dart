// flutter_claude_dev 最小デモ:
//   - シンプルなカウンタ + テキスト入力
//   - FlutterClaudeDev.init() 1 行でセットアップ
//   - KumaRoot で包む → /screenshot が動く
//   - 起動後に Dashboard を `http://127.0.0.1:8765/` で開ける
//
// 試す:
//   flutter run -d <device>
//   # 別ターミナル:
//   adb forward tcp:8765 tcp:8765
//   curl http://127.0.0.1:8765/health
//   open http://127.0.0.1:8765/

import 'package:flutter/material.dart';
import 'package:flutter_claude_dev/flutter_claude_dev.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // 1 行統合 init: DevServer + DevLogger + IncidentTracker + ErrorHandlers
  await FlutterClaudeDev.init(
    appName: 'flutter_claude_dev_example',
    appVersion: '1.0.0+1',
  );

  // KumaRoot で包むと /screenshot が動く
  runApp(const KumaRoot(child: ExampleApp()));
}

class ExampleApp extends StatelessWidget {
  const ExampleApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'flutter_claude_dev example',
      theme: ThemeData(
        colorSchemeSeed: const Color(0xFF1F3A93),
        useMaterial3: true,
      ),
      home: const HomeScreen(),
    );
  }
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int _counter = 0;
  final _controller = TextEditingController();
  String _lastError = '';

  void _bumpCounter() => setState(() => _counter++);
  void _resetCounter() => setState(() => _counter = 0);

  void _raiseError() {
    FlutterError.reportError(FlutterErrorDetails(
      exception: Exception('manual demo error'),
      library: 'example',
    ));
    setState(() => _lastError = 'reported');
  }

  @override
  void initState() {
    super.initState();
    ActionRegistry.instance.register(_DemoAction(
      id: 'bump-counter',
      label: 'カウンタ +1',
      onInvoke: _bumpCounter,
    ));
    ActionRegistry.instance.register(_DemoAction(
      id: 'reset-counter',
      label: 'カウンタ 0 リセット',
      onInvoke: _resetCounter,
    ));
    ActionRegistry.instance.register(_DemoAction(
      id: 'raise-error',
      label: 'テストエラー発火',
      onInvoke: _raiseError,
    ));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ActionRegistry.instance.setCurrentScreen('HomeScreen', route: '/');
    });
  }

  @override
  void dispose() {
    ActionRegistry.instance.unregister('bump-counter');
    ActionRegistry.instance.unregister('reset-counter');
    ActionRegistry.instance.unregister('raise-error');
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('🧠 flutter_claude_dev example')),
      body: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('ターミナルから操作:',
                style: TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 4),
            const SelectableText(
              '  curl :8765/health\n'
              '  curl -X POST :8765/action -d \'{"id":"bump-counter"}\'\n'
              '  open http://127.0.0.1:8765/',
              style: TextStyle(fontFamily: 'monospace', fontSize: 12),
            ),
            const SizedBox(height: 32),
            Text('カウンタ: $_counter',
                style: Theme.of(context).textTheme.displaySmall),
            const SizedBox(height: 16),
            Wrap(spacing: 8, children: [
              FilledButton(onPressed: _bumpCounter, child: const Text('+1')),
              OutlinedButton(
                  onPressed: _resetCounter, child: const Text('Reset')),
              OutlinedButton(
                  onPressed: _raiseError,
                  child: const Text('テストエラー発火')),
            ]),
            if (_lastError.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text('エラー発火: $_lastError → curl :8765/incidents',
                  style: const TextStyle(color: Colors.deepOrange)),
            ],
            const SizedBox(height: 32),
            const Text('テキスト入力 (/input でも書き込める):',
                style: TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            TextField(
              controller: _controller,
              decoration: const InputDecoration(
                border: OutlineInputBorder(),
                hintText: '何か入力 / curl :8765/input -d ...',
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DemoAction implements KumaInteractive {
  _DemoAction({required this.id, required this.label, required this.onInvoke});
  @override
  final String id;
  @override
  final String label;
  final void Function() onInvoke;

  @override
  Map<String, dynamic> describe() =>
      {'id': id, 'label': label, 'type': 'demo-action'};

  @override
  Future<dynamic> invoke(Map<String, dynamic> params) async {
    onInvoke();
    return {'ok': true, 'action': id};
  }
}
