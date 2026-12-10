#!/usr/bin/env python3
"""Runs in CI after `flutter create`: adds permissions, Picture-in-Picture, and the call foreground service."""
import glob, os, re, sys

MANIFEST = "android/app/src/main/AndroidManifest.xml"
PERMS = [
    "INTERNET", "RECORD_AUDIO", "CAMERA", "MODIFY_AUDIO_SETTINGS", "ACCESS_NETWORK_STATE",
    "CHANGE_NETWORK_STATE", "VIBRATE", "POST_NOTIFICATIONS", "WAKE_LOCK", "BLUETOOTH", "BLUETOOTH_CONNECT",
    "FOREGROUND_SERVICE", "FOREGROUND_SERVICE_MICROPHONE", "FOREGROUND_SERVICE_MEDIA_PROJECTION", "USE_FULL_SCREEN_INTENT",
]
FEATURES = ["android.hardware.camera", "android.hardware.camera.autofocus", "android.hardware.microphone"]

m = open(MANIFEST, encoding="utf-8").read()

add = ""
for p in PERMS:
    if f"android.permission.{p}\"" not in m:
        add += f'    <uses-permission android:name="android.permission.{p}" />\n'
for f in FEATURES:
    if f'android:name="{f}"' not in m:
        add += f'    <uses-feature android:name="{f}" android:required="false" />\n'
if add:
    m = re.sub(r"(<application\b)", lambda mo: add + "    " + mo.group(1), m, count=1)

# let Android's own backup bring app data back after a reinstall (our server copy is the main safety net)
if 'android:allowBackup' not in m:
    m = re.sub(r"(<application\b)", r'\1\n        android:allowBackup="true"', m, count=1)

# Picture-in-Picture for the main activity
if "supportsPictureInPicture" not in m:
    m, n = re.subn(r'(android:name="\.MainActivity")', r'\1\n            android:supportsPictureInPicture="true"', m, count=1)
    if n == 0:
        sys.exit("MainActivity declaration not found in manifest")

# foreground service that keeps the microphone alive when the app is minimised
if ".CallService" not in m:
    svc = '        <service android:name=".CallService" android:exported="false" android:foregroundServiceType="microphone|mediaProjection" />\n    '
    m = m.replace("</application>", svc + "</application>", 1)

open(MANIFEST, "w", encoding="utf-8").write(m)

# Kotlin sources
mains = glob.glob("android/app/src/main/kotlin/**/MainActivity.kt", recursive=True)
if not mains:
    sys.exit("MainActivity.kt not found")
main_path = mains[0]
pkg = re.search(r"^package\s+([\w.]+)", open(main_path, encoding="utf-8").read(), re.M).group(1)
folder = os.path.dirname(main_path)

MAIN_KT = '''package PKG

import android.app.PictureInPictureParams
import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.media.AudioManager
import android.os.Build
import android.os.Bundle
import android.util.Rational
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugins.GeneratedPluginRegistrant

/** One Flutter engine for the whole process: closing the window does not stop a running call. */
object FtEngine {
    private var engine: FlutterEngine? = null

    fun get(context: Context): FlutterEngine {
        var e = engine
        if (e == null) {
            e = FlutterEngine(context.applicationContext)
            GeneratedPluginRegistrant.registerWith(e)
            e.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint.createDefault())
            engine = e
        }
        return e
    }
}

class MainActivity : FlutterActivity() {
    private var channel: MethodChannel? = null
    private var callActive = false

    override fun provideFlutterEngine(context: Context): FlutterEngine? = FtEngine.get(context)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        showOverLockIfCall(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        showOverLockIfCall(intent)
    }

    // the incoming-call notification opens the app over the lock screen
    private fun showOverLockIfCall(i: Intent?) {
        val payload = i?.getStringExtra("payload") ?: return
        if (!payload.contains("incoming_call")) return
        if (Build.VERSION.SDK_INT >= 27) {
            setShowWhenLocked(true)
            setTurnScreenOn(true)
        } else {
            @Suppress("DEPRECATION")
            window.addFlags(WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON)
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val ch = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "ft/native")
        channel = ch
        ch.setMethodCallHandler { call, result ->
            when (call.method) {
                "startCallService" -> {
                    try {
                        val i = Intent(this, CallService::class.java)
                        i.putExtra("title", call.argument<String>("title") ?: "FAIRY TAIL")
                        i.putExtra("text", call.argument<String>("text") ?: "")
                        i.putExtra("when", (call.argument<Number>("when") ?: 0).toLong())
                        // Forward the MediaProjection foreground-service request from Flutter.
                        // Without this extra, CallService starts as microphone-only and screen
                        // capture can fail when getDisplayMedia() begins.
                        i.putExtra("screenProjection", call.argument<Boolean>("screenProjection") ?: false)
                        if (Build.VERSION.SDK_INT >= 26) startForegroundService(i) else startService(i)
                        result.success(true)
                    } catch (e: Exception) {
                        result.success(false)
                    }
                }
                "stopCallService" -> {
                    try { stopService(Intent(this, CallService::class.java)) } catch (e: Exception) {}
                    result.success(true)
                }
                "setCallActive" -> {
                    callActive = call.argument<Boolean>("active") ?: false
                    updatePipParams()
                    result.success(true)
                }
                "ringerMode" -> {
                    val am = getSystemService(Context.AUDIO_SERVICE) as AudioManager
                    result.success(am.ringerMode)
                }
                "enterPip" -> result.success(enterPip())
                "exitPip" -> {
                    try {
                        val i = Intent(this, MainActivity::class.java)
                        i.addFlags(Intent.FLAG_ACTIVITY_REORDER_TO_FRONT or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                        startActivity(i)
                    } catch (e: Exception) {}
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun updatePipParams() {
        if (Build.VERSION.SDK_INT < 26) return
        try {
            val builder = PictureInPictureParams.Builder().setAspectRatio(Rational(9, 16))
            if (Build.VERSION.SDK_INT >= 31) builder.setAutoEnterEnabled(callActive).setSeamlessResizeEnabled(true)
            setPictureInPictureParams(builder.build())
        } catch (e: Exception) {}
    }

    private fun enterPip(): Boolean {
        if (Build.VERSION.SDK_INT < 26) return false
        return try {
            updatePipParams()
            enterPictureInPictureMode(PictureInPictureParams.Builder().setAspectRatio(Rational(9, 16)).build())
        } catch (e: Exception) {
            false
        }
    }

    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        if (callActive) enterPip()
    }

    override fun onPictureInPictureModeChanged(isInPictureInPictureMode: Boolean, newConfig: Configuration) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        channel?.invokeMethod("pipChanged", isInPictureInPictureMode)
    }
}
'''.replace("PKG", pkg)

SERVICE_KT = '''package PKG

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.os.PowerManager

/** Keeps the call (and the microphone) alive in the background, with a live call timer in the notification. */
class CallService : Service() {
    private var wakeLock: PowerManager.WakeLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val title = intent?.getStringExtra("title") ?: "FAIRY TAIL"
        val text = intent?.getStringExtra("text") ?: ""
        val whenMs = intent?.getLongExtra("when", 0L) ?: 0L
        val screenProjection = intent?.getBooleanExtra("screenProjection", false) == true
        val channelId = "ft_active_call"
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= 26) {
            nm.createNotificationChannel(NotificationChannel(channelId, "Ongoing call", NotificationManager.IMPORTANCE_LOW))
        }
        val launch = packageManager.getLaunchIntentForPackage(packageName)
        val flagsPi = if (Build.VERSION.SDK_INT >= 23) PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE else PendingIntent.FLAG_UPDATE_CURRENT
        val pi = PendingIntent.getActivity(this, 0, launch, flagsPi)
        val builder = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(this, channelId) else Notification.Builder(this)
        builder
            .setContentTitle(title)
            .setContentText(text)
            .setSmallIcon(applicationInfo.icon)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .setCategory(Notification.CATEGORY_CALL)
            .setContentIntent(pi)
        if (whenMs > 0) {
            builder.setUsesChronometer(true).setWhen(whenMs).setShowWhen(true)
        }
        val notification = builder.build()
        if (Build.VERSION.SDK_INT >= 29) {
            val serviceType = ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE or
                (if (screenProjection) ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION else 0)
            startForeground(4107, notification, serviceType)
        } else {
            startForeground(4107, notification)
        }
        if (wakeLock == null) {
            val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
            wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "fairytail:call").apply { acquire(4 * 60 * 60 * 1000L) }
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        try { wakeLock?.let { if (it.isHeld) it.release() } } catch (e: Exception) {}
        wakeLock = null
        super.onDestroy()
    }
}
'''.replace("PKG", pkg)

folder = os.path.dirname(main_path)
open(main_path, "w", encoding="utf-8").write(MAIN_KT)
open(os.path.join(folder, "CallService.kt"), "w", encoding="utf-8").write(SERVICE_KT)
print("patched manifest + wrote Kotlin for package", pkg)

# notification sounds must live in res/raw
import shutil
raw = "android/app/src/main/res/raw"
os.makedirs(raw, exist_ok=True)
for name in ("ring_aurora", "ring_pulse", "ring_marimba", "msg_in"):
    src = f"assets/sounds/{name}.wav"
    if os.path.isfile(src):
        shutil.copy(src, f"{raw}/{name}.wav")
print("copied notification sounds")
