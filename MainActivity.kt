package vn.garenachecker.garena_card_checker

import android.app.Activity
import android.content.Intent
import android.webkit.CookieManager
import android.webkit.WebView
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val channelName = "garena_checker/cookies"
    private val pickFileReqCode = 9401
    private var pendingPickResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                val cm = CookieManager.getInstance()
                when (call.method) {
                    "getCookies" -> {
                        val url = call.argument<String>("url") ?: "https://lienquan.hotro.garena.vn/"
                        cm.flush()
                        val raw = cm.getCookie(url) ?: ""
                        result.success(raw)
                    }
                    "clearCookies" -> {
                        cm.removeAllCookies { _ ->
                            cm.flush()
                            result.success(true)
                        }
                    }
                    "getUserAgent" -> {
                        try {
                            val ua = WebView(applicationContext).settings.userAgentString ?: ""
                            result.success(ua)
                        } catch (_: Throwable) {
                            result.success("")
                        }
                    }
                    "pickTextFile" -> {
                        if (pendingPickResult != null) {
                            result.error("BUSY", "Đang mở hộp thoại chọn tệp", null)
                            return@setMethodCallHandler
                        }
                        pendingPickResult = result
                        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = "*/*"
                        }
                        startActivityForResult(intent, pickFileReqCode)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == pickFileReqCode) {
            val cb = pendingPickResult
            pendingPickResult = null
            if (cb == null) return
            if (resultCode != Activity.RESULT_OK || data?.data == null) {
                cb.success(null)
                return
            }
            try {
                val uri = data.data!!
                val bytes = contentResolver.openInputStream(uri)?.use { it.readBytes() }
                if (bytes == null) {
                    cb.success(null)
                } else {
                    var text = bytes.toString(Charsets.UTF_8)
                    if (text.startsWith("\uFEFF")) text = text.substring(1)
                    cb.success(text)
                }
            } catch (e: Throwable) {
                cb.error("READ_ERR", e.message, null)
            }
        }
    }
}
