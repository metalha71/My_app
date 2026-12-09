#!/usr/bin/env python3
"""Runs in CI after `flutter create`: adds permissions, Picture-in-Picture, and the call foreground service."""
import glob, os, re, sys, shutil

MANIFEST = "android/app/src/main/AndroidManifest.xml"
PERMS = [
    "INTERNET", "RECORD_AUDIO", "CAMERA", "MODIFY_AUDIO_SETTINGS", "ACCESS_NETWORK_STATE",
    "CHANGE_NETWORK_STATE", "VIBRATE", "POST_NOTIFICATIONS", "WAKE_LOCK", "BLUETOOTH", "BLUETOOTH_CONNECT",
    "FOREGROUND_SERVICE", "FOREGROUND_SERVICE_MICROPHONE", "FOREGROUND_SERVICE_MEDIA_PROJECTION",
    "USE_FULL_SCREEN_INTENT",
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

# Picture-in-Picture for the main activity
if "supportsPictureInPicture" not in m:
    m, n = re.subn(r'(android:name="\.MainActivity")', r'\1\n            android:supportsPictureInPicture="true"', m, count=1)
    if n == 0:
        sys.exit("MainActivity declaration not found in manifest")

# foreground service that keeps the microphone alive when the app is minimised
if ".CallService" not in m:
    svc = '        <service android:name=".CallService" android:exported="false" android:stopWithTask="false" android:foregroundServiceType="microphone|mediaProjection" />\n    '
    m = m.replace("</application>", svc + "</application>", 1)

# Keep the Flutter engine cached while the Activity is removed from Recents.
app_match = re.search(r"<application[^>]*>", m, re.S)
if not app_match:
    sys.exit("application declaration not found in manifest")
app_tag = app_match.group(0)
if re.search(r"android:name=", app_tag):
    app_tag = re.sub(r'android:name="[^"]+"', 'android:name=".CallApplication"', app_tag, count=1)
else:
    app_tag = app_tag[:-1] + ' android:name=".CallApplication">'
m = m[:app_match.start()] + app_tag + m[app_match.end():]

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
import android.media.AudioDeviceInfo
import android.os.Build
import android.util.Rational
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        super.onCreate(savedInstanceState)
        if (Build.VERSION.SDK_INT >= 27) {
            setShowWhenLocked(true)
            setTurnScreenOn(true)
        }
    }

    override fun provideFlutterEngine(context: Context): FlutterEngine? {
        return FlutterEngineCache.getInstance().get("fairy_tail_engine")
    }
    private var channel: MethodChannel? = null
    private var callActive = false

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
                        i.putExtra("mediaProjection", call.argument<Boolean>("mediaProjection") ?: false)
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
                "updateCallNotification" -> {
                    try {
                        CallService.updateNotification(
                            this,
                            call.argument<String>("title") ?: "FAIRY TAIL",
                            call.argument<String>("text") ?: ""
                        )
                        result.success(true)
                    } catch (e: Exception) {
                        result.success(false)
                    }
                }
                "setCallActive" -> {
                    callActive = call.argument<Boolean>("active") ?: false
                    result.success(true)
                }
                "setCallAudioRoute" -> {
                    result.success(setCallAudioRoute(call.argument<Boolean>("speaker") ?: false))
                }
                "resetCallAudioRoute" -> {
                    try {
                        val am = getSystemService(Context.AUDIO_SERVICE) as AudioManager
                        if (Build.VERSION.SDK_INT >= 31) am.clearCommunicationDevice()
                        @Suppress("DEPRECATION")
                        run { am.isSpeakerphoneOn = false }
                        am.mode = AudioManager.MODE_NORMAL
                        result.success(true)
                    } catch (e: Exception) { result.success(false) }
                }
                "getRingerMode" -> {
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

    private fun setCallAudioRoute(useSpeaker: Boolean): Boolean {
        val am = getSystemService(Context.AUDIO_SERVICE) as AudioManager
        am.mode = AudioManager.MODE_IN_COMMUNICATION
        if (Build.VERSION.SDK_INT >= 31) {
            val wantedType = if (useSpeaker) AudioDeviceInfo.TYPE_BUILTIN_SPEAKER else AudioDeviceInfo.TYPE_BUILTIN_EARPIECE
            val device = am.availableCommunicationDevices.firstOrNull { it.type == wantedType }
            if (device != null) return am.setCommunicationDevice(device)
        }
        @Suppress("DEPRECATION")
        run { am.isSpeakerphoneOn = useSpeaker }
        return true
    }

    private fun enterPip(): Boolean {
        if (Build.VERSION.SDK_INT < 26) return false
        return try {
            val params = PictureInPictureParams.Builder().setAspectRatio(Rational(9, 16)).build()
            enterPictureInPictureMode(params)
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

class CallService : Service() {
    private var wakeLock: PowerManager.WakeLock? = null
    private var mediaProjectionActive = false

    companion object {
        fun updateNotification(context: Context, title: String, text: String) {
            val channelId = "ft_active_call"
            val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            if (Build.VERSION.SDK_INT >= 26) {
                nm.createNotificationChannel(NotificationChannel(channelId, "Ongoing call", NotificationManager.IMPORTANCE_LOW))
            }
            val launch = context.packageManager.getLaunchIntentForPackage(context.packageName)
            val flagsPi = if (Build.VERSION.SDK_INT >= 23) PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE else PendingIntent.FLAG_UPDATE_CURRENT
            val pi = PendingIntent.getActivity(context, 0, launch, flagsPi)
            val builder = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(context, channelId) else Notification.Builder(context)
            val notification = builder
                .setContentTitle(title)
                .setContentText(text)
                .setSmallIcon(context.applicationInfo.icon)
                .setOngoing(true)
                .setContentIntent(pi)
                .build()
            nm.notify(4107, notification)
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val title = intent?.getStringExtra("title") ?: "FAIRY TAIL"
        val text = intent?.getStringExtra("text") ?: ""
        if (intent?.hasExtra("mediaProjection") == true) {
            mediaProjectionActive = intent.getBooleanExtra("mediaProjection", false)
        }
        val channelId = "ft_active_call"
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= 26) {
            nm.createNotificationChannel(NotificationChannel(channelId, "Ongoing call", NotificationManager.IMPORTANCE_LOW))
        }
        val launch = packageManager.getLaunchIntentForPackage(packageName)
        val flagsPi = if (Build.VERSION.SDK_INT >= 23) PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE else PendingIntent.FLAG_UPDATE_CURRENT
        val pi = PendingIntent.getActivity(this, 0, launch, flagsPi)
        val builder = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(this, channelId) else Notification.Builder(this)
        val notification = builder
            .setContentTitle(title)
            .setContentText(text)
            .setSmallIcon(applicationInfo.icon)
            .setOngoing(true)
            .setContentIntent(pi)
            .build()
        if (Build.VERSION.SDK_INT >= 29) {
            val serviceType = ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE or
                (if (mediaProjectionActive)
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION else 0)
            startForeground(4107, notification, serviceType)
        } else {
            startForeground(4107, notification)
        }
        if (wakeLock == null) {
            val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
            wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "fairytail:call").apply { acquire(4 * 60 * 60 * 1000L) }
        }
        return START_STICKY
    }

    override fun onDestroy() {
        try { wakeLock?.let { if (it.isHeld) it.release() } } catch (e: Exception) {}
        wakeLock = null
        super.onDestroy()
    }
}
'''.replace("PKG", pkg)

APPLICATION_KT = '''package PKG

import android.app.Application
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.embedding.engine.dart.DartExecutor

class CallApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        val engine = FlutterEngine(this)
        FlutterEngineCache.getInstance().put("fairy_tail_engine", engine)
        engine.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint.createDefault())
    }
}
'''.replace("PKG", pkg)

open(main_path, "w", encoding="utf-8").write(MAIN_KT)
open(os.path.join(folder, "CallService.kt"), "w", encoding="utf-8").write(SERVICE_KT)
open(os.path.join(folder, "CallApplication.kt"), "w", encoding="utf-8").write(APPLICATION_KT)
print("patched manifest + wrote cached Flutter engine, Activity and call service for package", pkg)


# Package the app-owned notification and ringtone WAV files as Android raw resources.
raw_dir = "android/app/src/main/res/raw"
os.makedirs(raw_dir, exist_ok=True)
for source_name, resource_name in (("msg_in.wav", "msg_in.wav"), ("ring_aurora.wav", "ring_aurora.wav")):
    source_path = os.path.join("assets", "sounds", source_name)
    if not os.path.isfile(source_path):
        raise SystemExit("Required notification sound is missing: " + source_path)
    shutil.copyfile(source_path, os.path.join(raw_dir, resource_name))
print("Installed app-owned notification sounds into Android raw resources.")
