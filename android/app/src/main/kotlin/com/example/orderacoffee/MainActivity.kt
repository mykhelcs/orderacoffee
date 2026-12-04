package com.example.orderacoffee

import android.content.Intent
import android.net.Uri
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

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "orderacoffee/stripe_config"
        ).setMethodCallHandler { call, result ->
            if (call.method == "getStripeConfig") {
                result.success(
                    mapOf(
                        "publicKey" to BuildConfig.STRIPE_PUBLIC_KEY,
                        "secretKey" to BuildConfig.STRIPE_SECRET_KEY
                    )
                )
            } else {
                result.notImplemented()
            }
        }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "orderacoffee/cloudinary_config"
        ).setMethodCallHandler { call, result ->
            if (call.method == "getCloudinaryConfig") {
                result.success(
                    mapOf(
                        "cloudName" to BuildConfig.CLOUDINARY_CLOUD_NAME,
                        "uploadPreset" to BuildConfig.CLOUDINARY_UPLOAD_PRESET,
                        "folder" to BuildConfig.CLOUDINARY_FOLDER
                    )
                )
            } else {
                result.notImplemented()
            }
        }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "orderacoffee/external_launcher"
        ).setMethodCallHandler { call, result ->
            if (call.method == "openExternalUrl") {
                val url = call.argument<String>("url")?.trim() ?: ""
                if (url.isEmpty()) {
                    result.success(false)
                    return@setMethodCallHandler
                }
                try {
                    val uri = Uri.parse(url)
                    val action = if (url.startsWith("tel:", ignoreCase = true)) {
                        Intent.ACTION_DIAL
                    } else {
                        Intent.ACTION_VIEW
                    }
                    val intent = Intent(action, uri).apply {
                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    }
                    startActivity(intent)
                    result.success(true)
                } catch (_: Exception) {
                    result.success(false)
                }
            } else {
                result.notImplemented()
            }
        }
    }
}
