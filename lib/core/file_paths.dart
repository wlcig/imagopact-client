/// 文件路径小工具：同时兼容 `/` 与 `\` 两种分隔符。
///
/// 后端 `file_path`、`folders[].path` 通常用 `/`，但 Windows 采集端会带 `\`，
/// 两个来源都会流到界面层，所以这里统一归一化后再取段。
library;

final RegExp _separators = RegExp(r'[\\/]');

/// 文件名（末段）。路径为空、只有分隔符时返回空串。
String fileNameOf(String path) {
  final segments = path.split(_separators)..removeWhere((s) => s.isEmpty);
  return segments.isEmpty ? '' : segments.last;
}

/// 父目录（去掉末尾文件名后的部分）。
///
/// 没有父目录时返回 null：单段相对路径、根目录 `/`、Windows 盘根 `D:` 都算
/// 无父目录——这类值直接喂给 `GET /api/search/folder` 会被后端以「不能是根
/// 目录」400 拒掉，不如调用方提前拦下。
String? parentDirectoryOf(String path) {
  final normalized = path.replaceAll(r'\', '/');
  // 末尾的分隔符先去掉，否则 `/a/b/` 会被当成文件名「b/」而算出 `/a/b`。
  final trimmed = normalized.length > 1 && normalized.endsWith('/')
      ? normalized.substring(0, normalized.length - 1)
      : normalized;
  final idx = trimmed.lastIndexOf('/');
  if (idx < 0) return null;
  final dir = idx == 0 ? '/' : trimmed.substring(0, idx);
  if (dir.isEmpty || dir == '/') return null;
  // Windows 盘根：`D:` / `d:`，同样是根目录。
  if (RegExp(r'^[A-Za-z]:$').hasMatch(dir)) return null;
  return dir;
}
