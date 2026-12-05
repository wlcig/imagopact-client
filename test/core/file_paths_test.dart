import 'package:flutter_test/flutter_test.dart';
import 'package:imagopact/core/file_paths.dart';

void main() {
  group('fileNameOf', () {
    test('取末段，兼容两种分隔符', () {
      expect(fileNameOf('/data/photos/a.jpg'), 'a.jpg');
      expect(fileNameOf(r'D:\photos\album\a.jpg'), 'a.jpg');
    });

    test('空路径 / 只有分隔符返回空串', () {
      expect(fileNameOf(''), '');
      expect(fileNameOf('/'), '');
    });

    test('Windows 盘根的末段就是盘符本身', () {
      // 真实场景不会拿盘根当文件名，这里只锁定行为，避免以后误改。
      expect(fileNameOf(r'D:\'), 'D:');
    });

    test('末尾带分隔符时忽略空段', () {
      expect(fileNameOf('/data/photos/'), 'photos');
    });
  });

  group('parentDirectoryOf', () {
    test('正常路径取父目录', () {
      expect(parentDirectoryOf('/data/photos/a.jpg'), '/data/photos');
      expect(parentDirectoryOf('/data/photos/deep/a.jpg'), '/data/photos/deep');
    });

    test('反斜杠路径归一化为正斜杠', () {
      expect(parentDirectoryOf(r'D:\photos\album\a.jpg'), 'D:/photos/album');
    });

    test('单段相对路径没有父目录', () {
      expect(parentDirectoryOf('a.jpg'), isNull);
      expect(parentDirectoryOf(''), isNull);
    });

    test('根目录与 Windows 盘根都返回 null（后端不接受）', () {
      expect(parentDirectoryOf('/a.jpg'), isNull);
      expect(parentDirectoryOf('D:/a.jpg'), isNull);
      expect(parentDirectoryOf(r'D:\a.jpg'), isNull);
    });

    test('末尾带分隔符的目录取其上一级', () {
      expect(parentDirectoryOf('/data/photos/'), '/data');
    });
  });
}
