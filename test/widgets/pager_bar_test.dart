import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagopact/widgets/pager_bar.dart';

/// 分页条：页码胶囊要能说清「还剩多少页」，点开能输页码直达。
void main() {
  Future<void> pump(
    WidgetTester tester, {
    required int page,
    int? pageCount,
    int? total,
    int? pageSize,
    bool loading = false,
    Future<void> Function(int page)? onJump,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: PagerBar(
              page: page,
              pageCount: pageCount,
              total: total,
              pageSize: pageSize,
              loading: loading,
              onPrev: () {},
              onNext: () {},
              onJump: onJump,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('页码里同时给出总页数与剩余页数', (tester) async {
    await pump(tester, page: 2, pageCount: 5);
    expect(find.text('第 2 页 / 共 5 页 · 还剩 3 页'), findsOneWidget);
  });

  testWidgets('没有总页数时用 total / pageSize 推', (tester) async {
    await pump(tester, page: 1, total: 70, pageSize: 60);
    expect(find.text('第 1 页 / 共 2 页 · 还剩 1 页'), findsOneWidget);
  });

  testWidgets('末页显示「最后一页」而不是「还剩 0 页」', (tester) async {
    await pump(tester, page: 3, pageCount: 3);
    expect(find.text('第 3 页 / 共 3 页 · 最后一页'), findsOneWidget);
  });

  testWidgets('点页码输入目标页并回调', (tester) async {
    final jumps = <int>[];
    await pump(tester, page: 1, pageCount: 9, onJump: (p) async => jumps.add(p));

    await tester.tap(find.textContaining('第 1 页 / 共 9 页'));
    await tester.pumpAndSettle();
    expect(find.text('跳转到指定页'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '7');
    await tester.tap(find.text('跳转'));
    await tester.pumpAndSettle();

    expect(jumps, [7]);
  });

  testWidgets('越界页码给提示且不跳转', (tester) async {
    final jumps = <int>[];
    await pump(tester, page: 1, pageCount: 3, onJump: (p) async => jumps.add(p));

    await tester.tap(find.textContaining('第 1 页 / 共 3 页'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '9');
    await tester.tap(find.text('跳转'));
    await tester.pumpAndSettle();

    expect(find.text('请输入 1 – 3 之间的页码'), findsOneWidget);
    expect(jumps, isEmpty);
  });

  testWidgets('首页 / 末页快捷键', (tester) async {
    final jumps = <int>[];
    await pump(tester, page: 4, pageCount: 9, onJump: (p) async => jumps.add(p));

    await tester.tap(find.textContaining('第 4 页 / 共 9 页'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('末页'));
    await tester.pumpAndSettle();

    expect(jumps, [9]);
  });

  testWidgets('加载中不弹窗', (tester) async {
    final jumps = <int>[];
    await pump(
      tester,
      page: 1,
      pageCount: 3,
      loading: true,
      onJump: (p) async => jumps.add(p),
    );

    await tester.tap(find.textContaining('第 1 页 / 共 3 页'));
    await tester.pumpAndSettle();
    expect(find.text('跳转到指定页'), findsNothing);
    expect(jumps, isEmpty);
  });

  testWidgets('onJump 为 null 时页码只展示', (tester) async {
    await pump(tester, page: 1, pageCount: 3);
    await tester.tap(find.textContaining('第 1 页 / 共 3 页'));
    await tester.pumpAndSettle();
    expect(find.text('跳转到指定页'), findsNothing);
  });
}
