// 临时诊断工具（定位签名 URL / 媒体加载失败）。定位完成后整份删除。
//
// **脱敏要求**：签名 URL 的 query 里含 `sig`（媒体签名凭据），请求头里含
// `Authorization`（设备 Token）。这两类值一律不进日志，只留 scheme/host/
// port/path 与「有哪些头」。
import 'package:flutter/foundation.dart';

void diag(String tag, Object? data) {
  debugPrint('[DIAG] $tag :: $data');
}

/// 把 URL 脱敏成 `scheme://host:port/path`（丢掉 query 里的 sig/did/exp）。
String diagUrl(Uri? u) {
  if (u == null) return '<null>';
  final port = u.hasPort ? ':${u.port}' : '';
  return '${u.scheme}://${u.host}$port${u.path}';
}
