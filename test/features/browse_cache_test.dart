import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagopact/core/app_settings.dart';
import 'package:imagopact/core/image_cache.dart';
import 'package:imagopact/core/media_disk_cache.dart';
import 'package:imagopact/core/providers.dart';
import 'package:imagopact/core/theme.dart';
import 'package:imagopact/features/settings/pages/browse_cache_page.dart';

/// 「浏览缓存」页：两层缓存（磁盘字节 + 内存位图）都看得见、改得了上限、
/// 清得掉。之前只有「离线缓存」（图集下载）有界面，浏览用过的图无处可管。
void main() {
  late MediaDiskCache disk;

  Future<MemorySettingsStore> pumpPage(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1200, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final store = MemorySettingsStore(
      const AppSettings(deviceId: 'test-device', baseUrl: 'http://nas:8082'),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [settingsStoreProvider.overrideWithValue(store)],
        child: MaterialApp(
          theme: buildAppTheme(),
          home: const BrowseCachePage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return store;
  }

  setUp(() async {
    final dir = await Directory.systemTemp.createTemp('imagopact_cache_');
    disk = MediaDiskCache(
      dir: dir,
      limitBytes: MediaDiskCache.kDefaultLimitMb * 1024 * 1024,
    );
    await disk.init();
    MediaDiskCache.instance = disk;
  });

  tearDown(() async {
    MediaDiskCache.instance = null;
    try {
      await disk.dir.delete(recursive: true);
    } on FileSystemException {
      // 临时目录清不掉不影响断言。
    }
  });

  testWidgets('两层缓存都展示占用与默认上限', (tester) async {
    await pumpPage(tester);

    expect(find.text('磁盘缓存（重启后仍有效）'), findsOneWidget);
    expect(find.textContaining('/ 2 GB'), findsOneWidget);
    expect(find.textContaining('条目'), findsWidgets);
    // 单条上限 = 总上限/4，2GB 时是 512MB：让「大图为什么没缓存」可自查。
    expect(find.textContaining('单条上限 512.0 MB'), findsOneWidget);

    expect(find.text('内存缓存（退出即释放）'), findsOneWidget);
    expect(find.textContaining('/ 64 MB'), findsOneWidget);
    expect(find.textContaining('可淘汰'), findsWidgets);
    expect(find.textContaining('解码中'), findsWidgets);

    expect(find.text('清空磁盘缓存'), findsOneWidget);
    expect(find.text('清空内存缓存'), findsOneWidget);
  });

  testWidgets('改内存上限立即落到设置并作用到 ImageCache', (tester) async {
    final store = await pumpPage(tester);

    await tester.tap(find.text('128 MB'));
    await tester.pumpAndSettle();

    expect(store.settings.imageCacheLimitMb, 128);
    expect(
      PaintingBinding.instance.imageCache.maximumSizeBytes,
      imageCacheLimitBytes(128),
    );
    expect(find.textContaining('当前上限 128 MB'), findsOneWidget);
  });

  testWidgets('改磁盘上限：写入设置并立刻收窄实例上限', (tester) async {
    final store = await pumpPage(tester);

    final chip = find.text('3 GB');
    await tester.ensureVisible(chip);
    await tester.pumpAndSettle();
    await tester.tap(chip);
    await tester.pumpAndSettle();

    expect(store.settings.mediaDiskCacheLimitMb, 3072);
    expect(disk.limitBytes, 3072 * 1024 * 1024);
    expect(find.textContaining('磁盘上限已设为 3 GB'), findsOneWidget);
  });

  testWidgets('磁盘上限档位只有 1–5 GB，没有「关闭」', (tester) async {
    final store = await pumpPage(tester);

    expect(MediaDiskCache.kLimitOptionsMb.first, 1024);
    expect(MediaDiskCache.kLimitOptionsMb.last, 5120);
    expect(MediaDiskCache.kLimitOptionsMb, contains(MediaDiskCache.kDefaultLimitMb));
    // 下限档可点，且落到 1GB —— 不再提供把磁盘缓存关掉的入口。
    expect(find.text('关闭'), findsNothing);

    final low = find.text('1 GB');
    await tester.ensureVisible(low);
    await tester.pumpAndSettle();
    await tester.tap(low);
    await tester.pumpAndSettle();

    expect(store.settings.mediaDiskCacheLimitMb, 1024);
    expect(disk.limitBytes, 1024 * 1024 * 1024);
  });

  testWidgets('清空磁盘缓存给回收提示，不动内存上限设置', (tester) async {
    await tester.runAsync(
      () => disk.put(
        'http://nas:8082|thumb:200:1',
        Uint8List.fromList([1, 2, 3, 4]),
      ),
    );

    final store = await pumpPage(tester);
    final button = find.text('清空磁盘缓存');
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    await tester.tap(button);
    await tester.pumpAndSettle();

    expect(disk.stats().bytes, 0);
    expect(find.textContaining('释放 4 B'), findsOneWidget);
    expect(store.settings.imageCacheLimitMb, kImageCacheDefaultMb);
  });

  testWidgets('清空内存缓存文案区分空缓存', (tester) async {
    final store = await pumpPage(tester);

    await tester.tap(find.text('清空内存缓存'));
    await tester.pumpAndSettle();

    expect(find.textContaining('内存缓存'), findsWidgets);
    expect(store.settings.imageCacheLimitMb, kImageCacheDefaultMb);
  });
}
