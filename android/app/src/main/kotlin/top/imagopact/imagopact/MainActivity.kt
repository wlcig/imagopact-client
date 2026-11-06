package top.imagopact.imagopact

import android.content.Context
import android.net.wifi.WifiManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    /**
     * 局域网发现用的多播锁。
     *
     * Android 9（API 28）起，系统默认**丢弃**发给未持有 MulticastLock 的应用的
     * 多播包；即使声明了 `CHANGE_WIFI_MULTICAST_STATE`，不 acquire 这个锁，
     * mDNS（224.0.0.251:5353）的应答同样收不到——表现就是「电脑能发现、平板发现不了」。
     *
     * 锁在发现期间持有，结束后释放；`setReferenceCounted(false)` 保证
     * acquire/release 成对调用即可，不会因为重复 acquire 而一直不放。
     */
    private var multicastLock: WifiManager.MulticastLock? = null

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

        // 网络侧的原生通道：多播锁（局域网发现）。
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "imagopact/net",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "acquireMulticastLock" -> {
                    try {
                        val wifi = applicationContext
                            .getSystemService(Context.WIFI_SERVICE) as WifiManager
                        if (multicastLock?.isHeld != true) {
                            multicastLock = wifi.createMulticastLock("imagopact-mdns").apply {
                                setReferenceCounted(false)
                                acquire()
                            }
                        }
                        result.success(true)
                    } catch (e: Throwable) {
                        result.error("multicast_failed", e.message ?: "无法获取多播锁", null)
                    }
                }
                "releaseMulticastLock" -> {
                    try {
                        multicastLock?.let { lock ->
                            if (lock.isHeld) lock.release()
                        }
                        multicastLock = null
                        result.success(true)
                    } catch (e: Throwable) {
                        result.error("multicast_failed", e.message ?: "无法释放多播锁", null)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun onDestroy() {
        // 进程收尾时务必放锁，否则系统会记着这个应用持有过滤豁免。
        try {
            multicastLock?.let { lock ->
                if (lock.isHeld) lock.release()
            }
        } catch (_: Throwable) {
        }
        multicastLock = null
        super.onDestroy()
    }
}
