package com.ghaggai.decideforme

import android.animation.ObjectAnimator
import android.app.Activity
import android.app.AlertDialog
import android.app.TimePickerDialog
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.ColorStateList
import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.os.Build
import android.os.Bundle
import android.os.CountDownTimer
import android.os.SystemClock
import android.text.Editable
import android.text.InputType
import android.text.TextWatcher
import android.text.format.DateFormat
import android.text.format.DateUtils
import android.view.Gravity
import android.view.HapticFeedbackConstants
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
import android.widget.Switch
import android.widget.TextView
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import com.google.android.gms.ads.AdRequest
import com.google.android.gms.ads.AdSize
import com.google.android.gms.ads.AdView
import com.google.android.gms.ads.FullScreenContentCallback
import com.google.android.gms.ads.LoadAdError
import com.google.android.gms.ads.MobileAds
import com.google.android.gms.ads.rewarded.RewardedAd
import com.google.android.gms.ads.rewarded.RewardedAdLoadCallback
import com.google.android.ump.ConsentInformation
import com.google.android.ump.ConsentRequestParameters
import com.google.android.ump.UserMessagingPlatform
import java.security.SecureRandom
import kotlin.concurrent.thread
import kotlin.math.sqrt

class MainActivity : Activity() {
    private enum class Screen { DECIDE, HISTORY, THEMES }

    private lateinit var history: List<Decision>
    private lateinit var consent: ConsentInformation
    private lateinit var content: LinearLayout
    private lateinit var adHolder: FrameLayout
    private lateinit var rootView: LinearLayout
    private var adView: AdView? = null
    private var countdown: CountDownTimer? = null
    private var timer: CountDownTimer? = null
    private var timerText = ""
    private var timerLabel: TextView? = null
    private var screen = Screen.DECIDE
    private var mode = "yesno"
    private var busy = false
    private var current: Decision? = null
    private var draft = ""
    private var optionsDraft = ""
    private var note = ""
    private var themeMsg = ""
    private var count = ""
    private var countLabel: TextView? = null
    private var animateNext = false
    private var adsReady = false
    private var palette = Logic.THEMES[0]
    private var lastShake = 0L

    private val prefs by lazy { getSharedPreferences("app", Context.MODE_PRIVATE) }

    companion object {
        const val ACTION_QUICK_FLIP = "com.ghaggai.decideforme.QUICK_FLIP"
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        history = Logic.fromJson(prefs.getString("history", "[]")!!)
        palette = Logic.themeNamed(prefs.getString("theme", null))
        Notifier.scheduleNudge(this)

        content = column().apply { setPadding(dp(20), dp(12), dp(20), dp(12)) }
        adHolder = FrameLayout(this)
        val scroll = ScrollView(this).apply { addView(content) }
        rootView = column().apply {
            addView(scroll, LinearLayout.LayoutParams(MATCH_PARENT, 0, 1f))
            addView(adHolder, LinearLayout.LayoutParams(MATCH_PARENT, WRAP_CONTENT))
        }
        ViewCompat.setOnApplyWindowInsetsListener(rootView) { view, insets ->
            val bars = insets.getInsets(
                WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.ime()
            )
            view.setPadding(bars.left, bars.top, bars.right, bars.bottom)
            insets
        }
        setContentView(rootView)
        askConsent()
        render()
        if (savedInstanceState == null) handleIntent(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handleIntent(intent)
    }

    /** The launcher shortcut "Quick flip" arrives as this action. */
    private fun handleIntent(intent: Intent?) {
        if (intent?.action == ACTION_QUICK_FLIP) {
            intent.action = null
            screen = Screen.DECIDE
            ask("quick")
        }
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
            runOnUiThread {
                adsReady = true
                if (screen == Screen.HISTORY) render()
            }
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

    private fun applyTheme() {
        rootView.setBackgroundColor(palette.bg)
        WindowCompat.getInsetsController(window, rootView).apply {
            isAppearanceLightStatusBars = !palette.dark
            isAppearanceLightNavigationBars = !palette.dark
        }
    }

    private fun render() {
        applyTheme()
        content.removeAllViews()
        when (screen) {
            Screen.DECIDE -> renderDecide()
            Screen.HISTORY -> renderHistory()
            Screen.THEMES -> renderThemes()
        }
        showBanner(screen == Screen.HISTORY)
    }

    private fun renderDecide() {
        val streak = Logic.streak(history)
        content.addView(label("Streak: $streak", 16f))
        Logic.milestone(streak)?.let { content.addView(label(it, 15f, bold = true, color = palette.accent)) }

        content.addView(row(
            button("Yes or no", filled = mode == "yesno") { mode = "yesno"; render() },
            button("Pick one", filled = mode == "options") { mode = "options"; render() },
        ), full())

        if (mode == "yesno") {
            content.addView(label("Should I…", 28f, bold = true))
            content.addView(field("skip breakfast", draft, false) { draft = it }, full())
        } else {
            content.addView(label("Pick one of…", 28f, bold = true))
            content.addView(field("what for? (optional)", draft, false) { draft = it }, full())
            content.addView(field("rice, eggs, nothing", optionsDraft, true) { optionsDraft = it }, full())
        }
        content.addView(button(if (busy) "Asking the universe…" else "Decide") { ask(mode) }.apply {
            isEnabled = !busy
            alpha = if (busy) 0.5f else 1f
        }, full())
        content.addView(button("Quick flip", filled = false) { ask("quick") }.apply {
            isEnabled = !busy
            alpha = if (busy) 0.5f else 1f
        }, full())

        if (note.isNotEmpty()) content.addView(label(note, 16f))

        val decision = current
        if (decision != null) renderResult(decision)

        // Give them time to act before asking whether they did.
        val pending = history.firstOrNull {
            it.followed == null && System.currentTimeMillis() - it.time > 5 * 60 * 1000
        }
        if (pending != null && countdown == null && !busy) {
            content.addView(label("\nCheck in: “${Logic.labelOf(pending)}” got ${Logic.resultOf(pending)}. Did you follow it?", 16f))
            content.addView(button("I did") { checkIn(pending, true) }, full())
            content.addView(button("I didn't") { checkIn(pending, false) }, full())
        }
        content.addView(row(
            button("History", filled = false) { screen = Screen.HISTORY; render() },
            button("Themes", filled = false) { screen = Screen.THEMES; render() },
        ), full())
    }

    private fun renderResult(decision: Decision) {
        val isOptions = decision.kind == "options"
        val big = label(Logic.resultOf(decision), if (isOptions) 44f else 80f, bold = true,
            color = if (isOptions) palette.accent else if (decision.yes) palette.yes else palette.no)
        content.addView(big)
        content.addView(label(when {
            isOptions -> "The universe picked this."
            decision.yes -> "Do it."
            else -> "Don't. Do the other thing."
        }, 20f))
        if (animateNext) {
            animateNext = false
            big.cameraDistance = 12000f * resources.displayMetrics.density
            ObjectAnimator.ofFloat(big, "rotationX", -90f, 0f).setDuration(500).start()
            big.performHapticFeedback(HapticFeedbackConstants.CONTEXT_CLICK)
        }
        countLabel = label(count, 36f, bold = true)
        content.addView(countLabel)

        if (count == "GO") renderGutCheck(decision)

        val canTimer = isOptions || decision.yes
        if (canTimer && countdown == null && !busy) {
            if (timerText.isEmpty()) {
                content.addView(button("Start 2-minute timer", filled = false) { startTimer() }, full())
            } else {
                timerLabel = label(timerText, if (timer != null) 36f else 18f, bold = timer != null)
                content.addView(timerLabel)
                if (timer != null) content.addView(button("Stop", filled = false) { stopTimer(); render() }, full())
            }
        }
        content.addView(label(decision.source, 12f))
        content.addView(button("Share") {
            ShareCard.share(this, decision, palette.accent, palette.onAccent)
        }, full())
    }

    private fun renderGutCheck(decision: Decision) {
        when (decision.feeling) {
            null -> {
                content.addView(label("How do you feel about this answer?", 16f))
                content.addView(row(
                    button("Relieved", filled = false) { feel(decision, "relieved") },
                    button("Disappointed", filled = false) { feel(decision, "disappointed") },
                ), full())
            }
            else -> content.addView(label("You felt: ${decision.feeling}", 14f))
        }
    }

    private fun renderHistory() {
        content.addView(button("Back") { screen = Screen.DECIDE; render() }, full())
        val week = history.filter { System.currentTimeMillis() - it.time < 7 * DateUtils.DAY_IN_MILLIS }
        content.addView(label("Last 7 days: ${week.size} decided, ${week.count { it.followed == true }} followed", 18f))
        if (history.any { it.feeling != null }) content.addView(label(Logic.feelingSummary(history), 14f))
        val limit = prefs.getInt("dailyLimit", Logic.DEFAULT_LIMIT)
        content.addView(button("Daily limit: ${Logic.limitLabel(limit)}", filled = false) {
            prefs.edit().putInt("dailyLimit", Logic.nextLimit(limit)).apply()
            render()
        }, full())
        renderReminders()
        for (item in history) {
            val mark = when (item.followed) { true -> "followed"; false -> "not followed"; null -> "tap to check in" }
            val feeling = item.feeling?.let { " · felt $it" } ?: ""
            val result = Logic.resultOf(item)
            val row = label("${Logic.labelOf(item)}: $result\n${DateUtils.getRelativeTimeSpanString(item.time)} · $mark$feeling", 16f)
            row.setPadding(0, dp(12), 0, dp(12))
            if (item.followed == null) row.setOnClickListener {
                AlertDialog.Builder(this)
                    .setMessage("Did you follow “${Logic.labelOf(item)}: $result”?")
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
            setTextColor(palette.text)
            isChecked = Notifier.checkInsOn(this@MainActivity)
            setOnCheckedChangeListener { _, on ->
                prefs.edit().putBoolean("checkins", on).apply()
                if (on) askNotificationPermission(force = true)
            }
        }, full())
        content.addView(Switch(this).apply {
            text = "Daily nudge"
            setTextColor(palette.text)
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

    private fun unlocked(): Set<String> = prefs.getStringSet("unlockedThemes", emptySet()) ?: emptySet()

    private fun renderThemes() {
        content.addView(button("Back") { screen = Screen.DECIDE; render() }, full())
        content.addView(label("Themes", 28f, bold = true))
        content.addView(label("Watching one short ad unlocks a theme for good.", 14f))
        if (themeMsg.isNotEmpty()) content.addView(label(themeMsg, 16f, bold = true))
        val open = unlocked()
        for (t in Logic.THEMES) {
            val isOpen = Logic.isUnlocked(t.name, open)
            val text = when {
                t.name == palette.name -> "${t.name} (in use)"
                isOpen -> t.name
                else -> "${t.name}: locked, watch an ad"
            }
            content.addView(button(text, bg = t.accent, fg = t.onAccent) {
                if (isOpen) chooseTheme(t) else unlockTheme(t)
            }, full())
        }
    }

    private fun chooseTheme(t: Palette) {
        prefs.edit().putString("theme", t.name).apply()
        palette = t
        themeMsg = ""
        render()
    }

    /** Rewarded ad: the theme unlocks only when the viewer earns the reward. */
    private fun unlockTheme(t: Palette) {
        if (!adsReady) {
            themeMsg = "Ads are not available yet. Nothing was unlocked, try again in a moment."
            render()
            return
        }
        themeMsg = "Loading an ad…"
        render()
        RewardedAd.load(this, BuildConfig.REWARDED_ID, AdRequest.Builder().build(), object : RewardedAdLoadCallback() {
            override fun onAdLoaded(ad: RewardedAd) {
                if (isDestroyed) return
                ad.fullScreenContentCallback = object : FullScreenContentCallback() {
                    override fun onAdDismissedFullScreenContent() {
                        if (!isDestroyed) render()
                    }
                }
                ad.show(this@MainActivity) {
                    prefs.edit().putStringSet("unlockedThemes", unlocked() + t.name).apply()
                    chooseTheme(t)
                }
            }

            override fun onAdFailedToLoad(error: LoadAdError) {
                if (isDestroyed) return
                themeMsg = "Could not load an ad. Nothing was unlocked, try again later."
                render()
            }
        })
    }

    /** Android 13+ asks at runtime. Asked once automatically, again only when the person turns a reminder on. */
    private fun askNotificationPermission(force: Boolean = false) {
        if (Build.VERSION.SDK_INT < 33) return
        if (checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED) return
        if (!force && prefs.getBoolean("askedNotifications", false)) return
        prefs.edit().putBoolean("askedNotifications", true).apply()
        requestPermissions(arrayOf(android.Manifest.permission.POST_NOTIFICATIONS), 1)
    }

    /** kind is "yesno", "options" or "quick". */
    private fun ask(kind: String) {
        if (busy) return
        val question: String
        var options: List<String>? = null
        when (kind) {
            "yesno" -> {
                question = draft.trim()
                if (Logic.normalize(question).isEmpty()) return
            }
            "options" -> {
                question = draft.trim()
                val parsed = Logic.parseOptions(optionsDraft)
                if (parsed.size < 2 || parsed.size > 8) {
                    note = if (parsed.size > 8) "Use at most 8 options." else "Enter 2 to 8 options, separated by commas."
                    render()
                    return
                }
                options = parsed
            }
            else -> question = "Quick flip"
        }
        (getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager)
            .hideSoftInputFromWindow(content.windowToken, 0)
        stopCountdown()
        stopTimer()
        note = ""
        val now = System.currentTimeMillis()

        if (kind != "quick") {
            val earlier = Logic.lockedBy(history, Logic.lockKey(question, options), now)
            if (earlier != null) {
                current = earlier
                note = "You already asked this. The first answer stands."
                render()
                return
            }
        }
        if (Logic.limitReached(history, prefs.getInt("dailyLimit", Logic.DEFAULT_LIMIT), now)) {
            current = null
            note = Logic.LIMIT_MESSAGE
            render()
            return
        }

        busy = true
        current = null
        render()
        thread {
            val pulse = Beacon.fetch()
            val at = System.currentTimeMillis()
            val salt = ByteArray(32).also { SecureRandom().nextBytes(it) }
            var stale = false
            var firstSeen = at
            val round = pulse?.round
            if (round != null) {
                val storedRound = if (prefs.contains("beaconRound")) prefs.getInt("beaconRound", 0) else null
                val storedSeen = if (prefs.contains("beaconSeen")) prefs.getLong("beaconSeen", 0L) else null
                stale = Logic.isStale(storedRound, storedSeen, round, at)
                firstSeen = Logic.firstSeenFor(storedRound, storedSeen, round, at)
                prefs.edit().putInt("beaconRound", round).putLong("beaconSeen", firstSeen).apply()
            }
            val source = when {
                pulse == null -> "Beacon unreachable, used your phone's randomness only"
                stale -> Logic.staleSource(
                    DateUtils.formatDateTime(this, firstSeen,
                        DateUtils.FORMAT_SHOW_DATE or DateUtils.FORMAT_SHOW_TIME or DateUtils.FORMAT_ABBREV_MONTH)
                )
                else -> "CU Randomness Beacon" + (round?.let { " round $it" } ?: "") + " + your phone"
            }
            val result = when (kind) {
                "options" -> Decision(question, true, at, source, options = options,
                    chosen = Logic.answerOptions(pulse?.value, salt, question, options!!), kind = "options")
                "quick" -> Decision(question, Logic.answer(pulse?.value, salt, "quick flip"), at, source, kind = "quick")
                else -> Decision(question, Logic.answer(pulse?.value, salt, Logic.normalize(question)), at, source)
            }
            runOnUiThread {
                if (isDestroyed) return@runOnUiThread
                save((listOf(result) + history).take(100))
                Notifier.scheduleCheckIn(this, result)
                current = result
                if (stale) note = Logic.STALE_NOTE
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
                render()
                askNotificationPermission()  // only after they have seen the answer
            }
        }
        count = "Start in 5"
        animateNext = true
        render()
        countdown?.start()
    }

    private fun stopCountdown() {
        countdown?.cancel()
        countdown = null
        count = ""
    }

    private fun startTimer() {
        timer?.cancel()
        timerText = Logic.timerText(Logic.TIMER_MILLIS)
        timer = object : CountDownTimer(Logic.TIMER_MILLIS, 1000) {
            override fun onTick(left: Long) {
                timerText = Logic.timerText(left)
                timerLabel?.text = timerText
            }

            override fun onFinish() {
                timer = null
                timerText = Logic.TIMER_DONE
                Notifier.timerDone(this@MainActivity)
                if (screen == Screen.DECIDE) render()
            }
        }
        render()
        timer?.start()
    }

    private fun stopTimer() {
        timer?.cancel()
        timer = null
        timerText = ""
    }

    private fun feel(decision: Decision, feeling: String) {
        change(decision.time) { it.copy(feeling = feeling) }
        if (feeling == "disappointed") note = Logic.DISAPPOINTED_NOTE
        render()
    }

    private fun change(time: Long, f: (Decision) -> Decision) {
        save(history.map { if (it.time == time) f(it) else it })
        current = current?.let { if (it.time == time) f(it) else it }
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

    // Shake: asks the current question, or a Quick flip when the field is empty.
    private val shakeListener = object : SensorEventListener {
        override fun onSensorChanged(event: SensorEvent) {
            val g = sqrt(
                event.values[0] * event.values[0] + event.values[1] * event.values[1] + event.values[2] * event.values[2]
            ) / SensorManager.GRAVITY_EARTH
            if (g < 2.7f || busy || screen != Screen.DECIDE) return
            val now = SystemClock.elapsedRealtime()
            if (now - lastShake < 2000) return
            lastShake = now
            val hasQuestion = if (mode == "yesno") Logic.normalize(draft).isNotEmpty()
            else Logic.parseOptions(optionsDraft).size in 2..8
            ask(if (hasQuestion) mode else "quick")
        }

        override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}
    }

    override fun onPause() {
        adView?.pause()
        (getSystemService(Context.SENSOR_SERVICE) as SensorManager).unregisterListener(shakeListener)
        super.onPause()
    }

    override fun onResume() {
        super.onResume()
        adView?.resume()
        val sensors = getSystemService(Context.SENSOR_SERVICE) as SensorManager
        sensors.getDefaultSensor(Sensor.TYPE_ACCELEROMETER)?.let {
            sensors.registerListener(shakeListener, it, SensorManager.SENSOR_DELAY_UI)
        }
        if (countdown == null && !busy) render()
    }

    override fun onDestroy() {
        countdown?.cancel()
        timer?.cancel()
        adView?.destroy()
        super.onDestroy()
    }

    private fun dp(value: Int) = (value * resources.displayMetrics.density).toInt()

    private fun column() = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }

    private fun full() = LinearLayout.LayoutParams(MATCH_PARENT, WRAP_CONTENT).apply {
        topMargin = dp(4)
        bottomMargin = dp(4)
    }

    private fun row(vararg views: View) = LinearLayout(this).apply {
        orientation = LinearLayout.HORIZONTAL
        for (v in views) addView(v, LinearLayout.LayoutParams(0, WRAP_CONTENT, 1f).apply {
            marginStart = dp(4)
            marginEnd = dp(4)
        })
    }

    private fun label(value: String, size: Float, bold: Boolean = false, color: Int = palette.text) = TextView(this).apply {
        text = value
        textSize = size
        gravity = Gravity.CENTER_HORIZONTAL
        setTextColor(color)
        if (bold) setTypeface(typeface, android.graphics.Typeface.BOLD)
    }

    private fun field(hintText: String, value: String, multiline: Boolean, onChange: (String) -> Unit) = EditText(this).apply {
        hint = hintText
        setText(value)
        setTextColor(palette.text)
        setHintTextColor((palette.text and 0x00FFFFFF) or 0x99000000.toInt())
        backgroundTintList = ColorStateList.valueOf(palette.accent)
        if (multiline) {
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_MULTI_LINE
            minLines = 2
        } else {
            inputType = InputType.TYPE_CLASS_TEXT
            imeOptions = EditorInfo.IME_ACTION_GO
            setOnEditorActionListener { _, _, _ -> ask(mode); true }
        }
        addTextChangedListener(object : TextWatcher {
            override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) {}
            override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {}
            override fun afterTextChanged(s: Editable?) { onChange(s.toString()) }
        })
    }

    /** Filled buttons use the accent colour; outlined ones are accent text on the background. */
    private fun button(
        value: String,
        filled: Boolean = true,
        bg: Int = palette.accent,
        fg: Int = palette.onAccent,
        action: () -> Unit,
    ) = Button(this).apply {
        text = value
        isAllCaps = false
        stateListAnimator = null
        minHeight = dp(48)
        background = GradientDrawable().apply {
            cornerRadius = dp(12).toFloat()
            if (filled) setColor(bg) else { setColor(Color.TRANSPARENT); setStroke(dp(2), bg) }
        }
        setTextColor(if (filled) fg else if (bg == palette.accent) palette.text else bg)
        setOnClickListener { action() }
    }
}
