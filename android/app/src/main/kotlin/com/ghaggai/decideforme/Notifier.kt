package com.ghaggai.decideforme

import android.app.AlarmManager
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat

/** Local reminders only: nothing is sent to a server. */
object Notifier {
    const val ACTION_CHECKIN = "com.ghaggai.decideforme.CHECKIN"
    const val ACTION_NUDGE = "com.ghaggai.decideforme.NUDGE"
    private const val CHANNEL = "reminders"
    private const val NUDGE_CODE = 1

    private fun prefs(context: Context) = context.getSharedPreferences("app", Context.MODE_PRIVATE)

    fun checkInsOn(context: Context) = prefs(context).getBoolean("checkins", true)
    fun nudgeOn(context: Context) = prefs(context).getBoolean("nudge", false)
    fun nudgeMinute(context: Context) = prefs(context).getInt("nudgeMinute", 9 * 60)

    private fun pending(context: Context, action: String, code: Int, question: String? = null, yes: Boolean = true, answer: String? = null) =
        PendingIntent.getBroadcast(
            context, code,
            Intent(context, ReminderReceiver::class.java).setAction(action)
                .putExtra("question", question).putExtra("yes", yes).putExtra("answer", answer),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )

    private fun alarms(context: Context) = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager

    private fun code(time: Long) = (time % Int.MAX_VALUE).toInt() + 2

    fun scheduleCheckIn(context: Context, decision: Decision) {
        if (!checkInsOn(context)) return
        alarms(context).setAndAllowWhileIdle(
            AlarmManager.RTC_WAKEUP,
            decision.time + BuildConfig.CHECKIN_DELAY_MS,
            pending(context, ACTION_CHECKIN, code(decision.time), Logic.labelOf(decision), decision.yes, Logic.resultOf(decision)),
        )
    }

    fun cancelCheckIn(context: Context, time: Long) =
        alarms(context).cancel(pending(context, ACTION_CHECKIN, code(time)))

    /** Sets (or clears) the next daily nudge. The receiver sets the following one each time it fires. */
    fun scheduleNudge(context: Context) {
        val intent = pending(context, ACTION_NUDGE, NUDGE_CODE)
        alarms(context).cancel(intent)
        if (!nudgeOn(context)) return
        alarms(context).setAndAllowWhileIdle(
            AlarmManager.RTC_WAKEUP,
            Logic.nextNudge(System.currentTimeMillis(), nudgeMinute(context)),
            intent,
        )
    }

    fun timerDone(context: Context) =
        show(context, 3, "Two minutes done", "Keep going or stop, your call.")

    fun show(context: Context, id: Int, title: String, text: String) {
        val manager = NotificationManagerCompat.from(context)
        if (!manager.areNotificationsEnabled()) return
        if (Build.VERSION.SDK_INT >= 26) {
            context.getSystemService(NotificationManager::class.java).createNotificationChannel(
                NotificationChannel(CHANNEL, "Reminders", NotificationManager.IMPORTANCE_DEFAULT)
            )
        }
        val open = PendingIntent.getActivity(
            context, 0, Intent(context, MainActivity::class.java),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val notification = NotificationCompat.Builder(context, CHANNEL)
            .setSmallIcon(R.drawable.icon_mark)
            .setContentTitle(title)
            .setContentText(text)
            .setContentIntent(open)
            .setAutoCancel(true)
            .build()
        try {
            manager.notify(id, notification)
        } catch (e: SecurityException) {
            // Permission was withdrawn between the check and the call.
        }
    }
}

class ReminderReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            Intent.ACTION_BOOT_COMPLETED -> Notifier.scheduleNudge(context)
            Notifier.ACTION_CHECKIN -> {
                val word = intent.getStringExtra("answer") ?: if (intent.getBooleanExtra("yes", true)) "YES" else "NO"
                val question = intent.getStringExtra("question") ?: return
                Notifier.show(
                    context, (System.currentTimeMillis() % 100000).toInt() + 10,
                    "Did you do it?", "“$question” got $word. Tap to check in.",
                )
            }
            Notifier.ACTION_NUDGE -> {
                Notifier.show(context, 1, "What are you putting off?", "Ask the universe. It takes 10 seconds.")
                Notifier.scheduleNudge(context)
            }
        }
    }
}
