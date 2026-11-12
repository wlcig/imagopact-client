package top.imagopact.imagopact

import android.app.WallpaperManager
import android.content.Context
import android.graphics.BitmapFactory
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.Looper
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

        // 壁纸侧的原生通道：详情页「设为桌面壁纸」。
        //
        // 图片字节由 Dart 侧下载好再传进来（签名 URL 只有 Dart 知道怎么归一），
        // 这里只负责解码 + 交给 WallpaperManager。解码几十 MB 的原图很慢，
        // 必须离开主线程；而 MethodChannel 的 result 只能在主线程回调。
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "imagopact/wallpaper",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "setWallpaper" -> {
                    val bytes = call.argument<ByteArray>("bytes")
                    if (bytes == null || bytes.isEmpty()) {
                        result.error("invalid_arg", "图片数据为空", null)
                        return@setMethodCallHandler
                    }
                    val target = call.argument<String>("target") ?: "home"
                    val main = Handler(Looper.getMainLooper())
                    Thread {
                        try {
                            val bitmap = decodeWallpaper(bytes)
                                ?: throw IllegalStateException("无法解码这张图片")
                            val manager = WallpaperManager.getInstance(applicationContext)
                            val which = when (target) {
                                "lock" -> WallpaperManager.FLAG_LOCK
                                "both" -> WallpaperManager.FLAG_LOCK or WallpaperManager.FLAG_SYSTEM
                                else -> WallpaperManager.FLAG_SYSTEM
                            }
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                                manager.setBitmap(bitmap, null, true, which)
                            } else {
                                // API 24 以下只有「设桌面」这一个入口。
                                manager.setBitmap(bitmap)
                            }
                            bitmap.recycle()
                            main.post { result.success(true) }
                        } catch (e: Throwable) {
                            main.post {
                                result.error(
                                    "wallpaper_failed",
                                    e.message ?: "设置壁纸失败",
                                    null,
                                )
                            }
                        }
                    }.start()
                }
                else -> result.notImplemented()
            }
        }
    }

    /**
     * 把原图字节解码成壁纸用的位图。
     *
     * 手机相机原图动辄 24MP，直接全尺寸解码要 96MB 起步，低端机必 OOM；
     * 而壁纸按屏幕高度裁切，长边超过屏幕两倍的部分只会被丢进垃圾桶。
     * 所以先只读尺寸算 `inSampleSize`，再按需解码。
     */
    private fun decodeWallpaper(bytes: ByteArray): android.graphics.Bitmap? {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
        val metrics = resources.displayMetrics
        val maxSide = maxOf(metrics.widthPixels, metrics.heightPixels) * 2
        var sample = 1
        while (maxSide > 0 && maxOf(bounds.outWidth, bounds.outHeight) / sample > maxSide) {
            sample *= 2
        }
        val opts = BitmapFactory.Options().apply { inSampleSize = sample }
        return BitmapFactory.decodeByteArray(bytes, 0, bytes.size, opts)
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
