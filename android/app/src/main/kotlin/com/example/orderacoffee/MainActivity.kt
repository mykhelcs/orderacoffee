package com.example.orderacoffee

import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterFragmentActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "orderacoffee/smtp_config"
        ).setMethodCallHandler { call, result ->
            if (call.method == "getSmtpConfig") {
                result.success(
                    mapOf(
                        "host" to BuildConfig.SMTP_HOST,
                        "port" to BuildConfig.SMTP_PORT,
                        "ssl" to BuildConfig.SMTP_SSL,
                        "username" to BuildConfig.SMTP_USERNAME,
                        "password" to BuildConfig.SMTP_PASSWORD,
                        "senderEmail" to BuildConfig.SMTP_SENDER_EMAIL,
                        "senderName" to BuildConfig.SMTP_SENDER_NAME
                    )
                )
            } else {
                result.notImplemented()
            }
        }
    }
}
