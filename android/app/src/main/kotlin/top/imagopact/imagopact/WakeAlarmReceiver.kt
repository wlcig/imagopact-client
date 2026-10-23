package top.imagopact.imagopact

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.os.Build
import android.os.PowerManager

/**
 * 定点亮屏（前端需求 8「早上亮屏」一类规则）：
 *
 * Flutter 侧的每分钟 Timer 在 Doze / 应用冻结时会被系统推迟，熄屏过夜后
 * 「7:00 亮屏」可能迟到甚至不触发。这里用系统精确闹钟兜底：
 * Dart 把下一次亮屏时间交给 [schedule]，到点系统唤醒本接收器，
 * 用屏幕级 WakeLock 把面板点亮——不依赖应用进程活着，也不需要 root。
 *
 * 时间同时落在 SharedPreferences 里，重启后由 [BootReceiver] 重新挂上闹钟。
 */
class WakeAlarmReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val pm = context.getSystemService(Context.POWER_SERVICE) as PowerManager
        @Suppress("DEPRECATION")
        val wake = pm.newWakeLock(
            PowerManager.SCREEN_BRIGHT_WAKE_LOCK
                or PowerManager.ACQUIRE_CAUSES_WAKEUP
                or PowerManager.ON_AFTER_RELEASE,
            "imagopact:schedule_wake",
        )
        // 亮 10 秒足够系统点亮面板、让 App 恢复前台并接管常亮。
        wake.acquire(10_000L)
    }

    companion object {
        const val PREFS = "imagopact_schedule"
        const val KEY_NEXT_WAKE = "next_wake_epoch_ms"
        private const val REQUEST_CODE = 1001

        private fun prefs(context: Context): SharedPreferences =
            context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

        private fun pendingIntent(context: Context): PendingIntent {
            val intent = Intent(context, WakeAlarmReceiver::class.java)
            var flags = PendingIntent.FLAG_UPDATE_CURRENT
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                flags = flags or PendingIntent.FLAG_IMMUTABLE
            }
            return PendingIntent.getBroadcast(context, REQUEST_CODE, intent, flags)
        }

        /** 登记并设置下一次定点亮屏（同一时刻只保留一个，新的覆盖旧的）。 */
        fun schedule(context: Context, epochMs: Long) {
            prefs(context).edit().putLong(KEY_NEXT_WAKE, epochMs).apply()
            val alarm = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
            val pi = pendingIntent(context)
            alarm.cancel(pi)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                try {
                    // Doze 里也要准时：亮屏错过了就没有意义。
                    alarm.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, epochMs, pi)
                } catch (_: SecurityException) {
                    // API 31+ 未授予精确闹钟时退化为窗口闹钟（1 分钟内送达）。
                    alarm.setWindow(AlarmManager.RTC_WAKEUP, epochMs, 60_000L, pi)
                }
            } else {
                alarm.setExact(AlarmManager.RTC_WAKEUP, epochMs, pi)
            }
        }

        fun cancel(context: Context) {
            prefs(context).edit().remove(KEY_NEXT_WAKE).apply()
            val alarm = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
            alarm.cancel(pendingIntent(context))
        }

        /** 重启 / 闹钟被系统清理后，把仍在未来的「下一次亮屏」重新挂上。 */
        fun rescheduleNext(context: Context) {
            val epoch = prefs(context).getLong(KEY_NEXT_WAKE, 0L)
            if (epoch <= System.currentTimeMillis()) return
            schedule(context, epoch)
        }
    }
}

/** 开机自启：把下一次定点亮屏重新挂上闹钟。 */
class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action == Intent.ACTION_BOOT_COMPLETED) {
            WakeAlarmReceiver.rescheduleNext(context)
        }
    }
}
