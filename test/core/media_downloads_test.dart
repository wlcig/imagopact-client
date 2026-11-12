import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:imagopact/core/media_downloads.dart';

/// 同一份媒体字节的并发下载去重（详情页主图 ↔ 设为壁纸）。
void main() {
  setUp(MediaDownloads.reset);
  tearDown(MediaDownloads.reset);

  test('同键并发只执行一次任务，两个调用方拿到同一份字节', () async {
    var runs = 0;
    final gate = Completer<void>();

    Future<Uint8List> task(MediaProgressSink report) async {
      runs++;
      await gate.future;
      return Uint8List.fromList([1, 2, 3]);
    }

    final first = MediaDownloads.fetch('file:7', task);
    final second = MediaDownloads.fetch('file:7', task);

    expect(MediaDownloads.inFlightCount, 1, reason: '同一张图在途时只该有一条登记');

    gate.complete();
    final a = await first;
    final b = await second;

    expect(runs, 1, reason: '第二个调用方不该再发一次请求');
    expect(a, equals(b));
    expect(MediaDownloads.inFlightCount, 0, reason: '结束后必须销号');
  });

  test('下载结束后再调用会重新发起', () async {
    var runs = 0;
    Future<Uint8List> task(MediaProgressSink report) async {
      runs++;
      return Uint8List.fromList([runs]);
    }

    await MediaDownloads.fetch('file:7', task);
    await MediaDownloads.fetch('file:7', task);

    expect(runs, 2, reason: '合并的是「在途请求」，不是缓存结果');
  });

  test('失败会销号，下一次可以重试', () async {
    var runs = 0;
    Future<Uint8List> task(MediaProgressSink report) async {
      runs++;
      if (runs == 1) throw StateError('boom');
      return Uint8List.fromList([7]);
    }

    await expectLater(MediaDownloads.fetch('file:7', task), throwsStateError);
    expect(MediaDownloads.inFlightCount, 0, reason: '失败不能把键永久占住');

    expect(await MediaDownloads.fetch('file:7', task), equals([7]));
    expect(runs, 2);
  });

  test('进度广播给所有订阅者，后订阅的只收到之后的进度', () async {
    final seenFirst = <int>[];
    final seenSecond = <int>[];
    final gate = Completer<void>();
    late MediaProgressSink report;

    final first = MediaDownloads.fetch('file:7', (sink) async {
      report = sink;
      sink(10, 100);
      await gate.future;
      return Uint8List.fromList([1]);
    }, onProgress: (received, total) => seenFirst.add(received));

    final second = MediaDownloads.fetch(
      'file:7',
      (_) async => Uint8List(0),
      onProgress: (received, total) => seenSecond.add(received),
    );

    report(60, 100);
    gate.complete();
    await first;
    await second;

    expect(seenFirst, [10, 60]);
    expect(seenSecond, [60], reason: '复用者补不了订阅之前的进度');
  });

  test('不同键各下各的', () async {
    final tasks = <String>[];
    Future<Uint8List> task(String key) async {
      tasks.add(key);
      return Uint8List.fromList([1]);
    }

    await Future.wait([
      MediaDownloads.fetch('file:7', (_) => task('file:7')),
      MediaDownloads.fetch('file:8', (_) => task('file:8')),
    ]);

    expect(tasks, ['file:7', 'file:8']);
  });
}
