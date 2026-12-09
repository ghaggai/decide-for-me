package com.ghaggai.decideforme

import android.app.Activity
import android.app.AlertDialog
import android.app.TimePickerDialog
import android.content.pm.PackageManager
import android.os.Build
import android.text.format.DateFormat
import android.widget.Switch
import android.content.Context
import android.graphics.Color
import android.os.Bundle
import android.os.CountDownTimer
import android.text.Editable
import android.text.InputType
import android.text.TextWatcher
import android.text.format.DateUtils
import android.view.Gravity
import android.view.View
import android.view.ViewGroup.LayoutParams.MATCH_PARENT
import android.view.ViewGroup.LayoutParams.WRAP_CONTENT
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.Button
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import com.google.android.gms.ads.AdRequest
import com.google.android.gms.ads.AdSize
import com.google.android.gms.ads.AdView
import com.google.android.gms.ads.MobileAds
import com.google.android.ump.ConsentInformation
import com.google.android.ump.ConsentRequestParameters
import com.google.android.ump.UserMessagingPlatform
import java.security.SecureRandom
import kotlin.concurrent.thread

class MainActivity : Activity() {
    private lateinit var history: List<Decision>
    private lateinit var consent: ConsentInformation
    private lateinit var content: LinearLayout
    private lateinit var adHolder: FrameLayout
    private var adView: AdView? = null
    private var countdown: CountDownTimer? = null
    private var showingHistory = false
    private var busy = false
    private var current: Decision? = null
    private var draft = ""
    private var note = ""
    private var count = ""
    private var countLabel: TextView? = null

    private val prefs by lazy { getSharedPreferences("app", Context.MODE_PRIVATE) }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        history = Logic.fromJson(prefs.getString("history", "[]")!!)
        Notifier.scheduleNudge(this)

        content = column().apply { setPadding(dp(20), dp(12), dp(20), dp(12)) }
        adHolder = FrameLayout(this)
        val scroll = ScrollView(this).apply { addView(content) }
        val root = column().apply {
            setBackgroundColor(Color.WHITE)
            addView(scroll, LinearLayout.LayoutParams(MATCH_PARENT, 0, 1f))
            addView(adHolder, LinearLayout.LayoutParams(MATCH_PARENT, WRAP_CONTENT))
        }
        ViewCompat.setOnApplyWindowInsetsListener(root) { view, insets ->
            val bars = insets.getInsets(
                WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.ime()
            )
            view.setPadding(bars.left, bars.top, bars.right, bars.bottom)
            insets
        }
        setContentView(root)
        // Needs the window's view to exist, so it must come after setContentView.
        WindowCompat.getInsetsController(window, root).isAppearanceLightStatusBars = true
        askConsent()
        render()
    }

    // Ads are requested only after Google's consent flow allows it.
    private fun askConsent() {
        consent = UserMessagingPlatform.getConsentInformation(this)
        consent.requestConsentInfoUpdate(this, ConsentRequestParameters.Builder().build(), {
            UserMessagingPlatform.loadAndShowConsentFormIfRequired(this) { startAds() }
        }, { startAds() })
        startAds()
    }

    private var adsStarted = false

    private fun startAds() {
        if (adsStarted || !consent.canRequestAds()) return
        adsStarted = true
        thread {
            MobileAds.initialize(this)
            runOnUiThread { if (showingHistory) render() }
        }
    }

    /** The banner lives on the history screen only, never between a question and its answer. */
    private fun showBanner(visible: Boolean) {
        adHolder.visibility = if (visible) View.VISIBLE else View.GONE
        if (!visible || adView != null || !adsStarted) return
        val width = (resources.displayMetrics.widthPixels / resources.displayMetrics.density).toInt()
        adView = AdView(this).also {
            it.adUnitId = BuildConfig.BANNER_ID
            it.setAdSize(AdSize.getCurrentOrientationAnchoredAdaptiveBannerAdSize(this, width))
            adHolder.addView(it)
            it.loadAd(AdRequest.Builder().build())
        }
    }

    private fun render() {
        content.removeAllViews()
        if (showingHistory) renderHistory() else renderDecide()
        showBanner(showingHistory)
    }

    private fun renderDecide() {
        content.addView(label("Streak: ${Logic.streak(history)}", 16f))
        content.addView(label("Should I…", 28f, bold = true))
        val field = EditText(this).apply {
            hint = "skip breakfast"
            setText(draft)
            inputType = InputType.TYPE_CLASS_TEXT
            imeOptions = EditorInfo.IME_ACTION_GO
        }
        field.addTextChangedListener(object : TextWatcher {
            override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) {}
            override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {}
            override fun afterTextChanged(s: Editable?) { draft = s.toString() }
        })
        field.setOnEditorActionListener { _, _, _ -> decide(field); true }
        content.addView(field, full())
        content.addView(button(if (busy) "Asking the universe…" else "Decide") { decide(field) }.apply {
            isEnabled = !busy
        }, full())

        val decision = current
        if (decision != null) {
            content.addView(label(if (decision.yes) "YES" else "NO", 96f, bold = true).apply {
                setTextColor(Color.parseColor(if (decision.yes) "#15803D" else "#B91C1C"))
            })
            content.addView(label(if (decision.yes) "Do it." else "Don't. Do the other thing.", 20f))
            if (note.isNotEmpty()) content.addView(label(note, 16f))
            countLabel = label(count, 44f, bold = true)
            content.addView(countLabel)
            content.addView(label(decision.source, 12f))
            content.addView(button("Share") { ShareCard.share(this, decision) }, full())
        }

        // Give them time to act before asking whether they did.
        val pending = history.firstOrNull {
            it.followed == null && System.currentTimeMillis() - it.time > 5 * 60 * 1000
        }
        if (pending != null && countdown == null && !busy) {
            val word = if (pending.yes) "YES" else "NO"
            content.addView(label("\nCheck in: “${pending.question}” got $word. Did you follow it?", 16f))
            content.addView(button("I did") { checkIn(pending, true) }, full())
            content.addView(button("I didn't") { checkIn(pending, false) }, full())
        }
        content.addView(button("History") { showingHistory = true; render() }, full())
    }

    private fun renderHistory() {
        content.addView(button("Back") { showingHistory = false; render() }, full())
        val week = history.filter { System.currentTimeMillis() - it.time < 7 * DateUtils.DAY_IN_MILLIS }
        content.addView(label("Last 7 days: ${week.size} decided, ${week.count { it.followed == true }} followed", 18f))
        renderReminders()
        for (item in history) {
            val mark = when (item.followed) { true -> "followed"; false -> "not followed"; null -> "tap to check in" }
            val word = if (item.yes) "YES" else "NO"
            val row = label("${item.question}: $word\n${DateUtils.getRelativeTimeSpanString(item.time)} · $mark", 16f)
            row.setPadding(0, dp(12), 0, dp(12))
            if (item.followed == null) row.setOnClickListener {
                AlertDialog.Builder(this)
                    .setMessage("Did you follow “${item.question}: $word”?")
                    .setPositiveButton("I did") { _, _ -> checkIn(item, true) }
                    .setNegativeButton("I didn't") { _, _ -> checkIn(item, false) }
                    .show()
            }
            content.addView(row, full())
        }
        if (consent.privacyOptionsRequirementStatus ==
            ConsentInformation.PrivacyOptionsRequirementStatus.REQUIRED
        ) {
            content.addView(button("Ad privacy choices") {
                UserMessagingPlatform.showPrivacyOptionsForm(this) { }
            }, full())
        }
    }

    private fun renderReminders() {
        content.addView(label("\nReminders", 18f, bold = true))
        content.addView(Switch(this).apply {
            text = "Ask if I did it, 30 minutes later"
            isChecked = Notifier.checkInsOn(this@MainActivity)
            setOnCheckedChangeListener { _, on ->
                prefs.edit().putBoolean("checkins", on).apply()
                if (on) askNotificationPermission(force = true)
            }
        }, full())
        content.addView(Switch(this).apply {
            text = "Daily nudge"
            isChecked = Notifier.nudgeOn(this@MainActivity)
            setOnCheckedChangeListener { _, on ->
                prefs.edit().putBoolean("nudge", on).apply()
                Notifier.scheduleNudge(this@MainActivity)
                if (on) askNotificationPermission(force = true)
                render()
            }
        }, full())
        if (Notifier.nudgeOn(this)) {
            val minute = Notifier.nudgeMinute(this)
            val shown = DateFormat.getTimeFormat(this).format(
                java.util.Calendar.getInstance().apply { set(java.util.Calendar.HOUR_OF_DAY, minute / 60); set(java.util.Calendar.MINUTE, minute % 60) }.time
            )
            content.addView(button("Nudge time: $shown") {
                TimePickerDialog(this, { _, h, m ->
                    prefs.edit().putInt("nudgeMinute", h * 60 + m).apply()
                    Notifier.scheduleNudge(this)
                    render()
                }, minute / 60, minute % 60, DateFormat.is24HourFormat(this)).show()
            }, full())
        }
        content.addView(label("", 8f))
    }

    /** Android 13+ asks at runtime. Asked once automatically, again only when the person turns a reminder on. */
    private fun askNotificationPermission(force: Boolean = false) {
        if (Build.VERSION.SDK_INT < 33) return
        if (checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED) return
        if (!force && prefs.getBoolean("askedNotifications", false)) return
        prefs.edit().putBoolean("askedNotifications", true).apply()
        requestPermissions(arrayOf(android.Manifest.permission.POST_NOTIFICATIONS), 1)
    }

    private fun decide(field: EditText) {
        draft = field.text.toString().trim()
        val asked = draft
        if (Logic.normalize(asked).isEmpty() || busy) return
        (getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager)
            .hideSoftInputFromWindow(field.windowToken, 0)
        stopCountdown()
        note = ""

        val earlier = Logic.locked(history, asked, System.currentTimeMillis())
        if (earlier != null) {
            current = earlier
            note = "You already asked this. The first answer stands."
            render()
            return
        }

        busy = true
        current = null
        render()
        thread {
            val pulse = Beacon.fetch()
            val salt = ByteArray(32).also { SecureRandom().nextBytes(it) }
            val yes = Logic.answer(pulse?.value, salt, Logic.normalize(asked))
            val source = if (pulse == null) {
                "Beacon unreachable, used your phone's randomness only"
            } else {
                "CU Randomness Beacon" + (pulse.round?.let { " round $it" } ?: "") + " + your phone"
            }
            runOnUiThread {
                if (isDestroyed) return@runOnUiThread
                val decision = Decision(asked, yes, System.currentTimeMillis(), source)
                save((listOf(decision) + history).take(100))
                Notifier.scheduleCheckIn(this, decision)
                current = decision
                busy = false
                startCountdown()
            }
        }
    }

    private fun startCountdown() {
        countdown = object : CountDownTimer(5000, 1000) {
            override fun onTick(left: Long) {
                count = "Start in ${(left + 999) / 1000}"
                countLabel?.text = count
            }

            override fun onFinish() {
                count = "GO"
                countdown = null
                countLabel?.text = count
                askNotificationPermission()  // only after they have seen the answer
            }
        }
        render()
        countdown?.start()
    }

    private fun stopCountdown() {
        countdown?.cancel()
        countdown = null
        count = ""
    }

    private fun checkIn(decision: Decision, followed: Boolean) {
        Notifier.cancelCheckIn(this, decision.time)
        save(history.map { if (it.time == decision.time) it.copy(followed = followed) else it })
        if (current?.time == decision.time) current = null
        render()
    }

    private fun save(updated: List<Decision>) {
        history = updated
        prefs.edit().putString("history", Logic.toJson(updated)).apply()
    }

    override fun onPause() { adView?.pause(); super.onPause() }

    override fun onResume() {
        super.onResume()
        adView?.resume()
        if (countdown == null && !busy) render()
    }

    override fun onDestroy() {
        countdown?.cancel()
        adView?.destroy()
        super.onDestroy()
    }

    private fun dp(value: Int) = (value * resources.displayMetrics.density).toInt()

    private fun column() = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }

    private fun full() = LinearLayout.LayoutParams(MATCH_PARENT, WRAP_CONTENT)

    private fun label(value: String, size: Float, bold: Boolean = false) = TextView(this).apply {
        text = value
        textSize = size
        gravity = Gravity.CENTER_HORIZONTAL
        setTextColor(Color.parseColor("#111827"))
        if (bold) setTypeface(typeface, android.graphics.Typeface.BOLD)
    }

    private fun button(value: String, action: () -> Unit) = Button(this).apply {
        text = value
        setOnClickListener { action() }
    }
}
