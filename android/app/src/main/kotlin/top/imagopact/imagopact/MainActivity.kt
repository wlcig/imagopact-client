package top.imagopact.imagopact

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    /**
     * 调度侧的原生通道：Dart 把「下一次定点亮屏」交给系统精确闹钟。
     * 只有 Android 上有效；其他平台不注册。
     */
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "imagopact/schedule",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "scheduleWake" -> {
                    val epochMs = (call.argument<Number>("epochMs"))?.toLong()
                    if (epochMs == null || epochMs <= System.currentTimeMillis()) {
                        result.error("invalid_arg", "epochMs 必须是未来的时间戳", null)
                    } else {
                        WakeAlarmReceiver.schedule(this, epochMs)
                        result.success(null)
                    }
                }
                "cancelWake" -> {
                    WakeAlarmReceiver.cancel(this)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }
}
