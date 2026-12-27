package eu.matmoa.mont

import android.content.Context
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

class CallAlertsPlugin(private val context: Context) : MethodChannel.MethodCallHandler {
    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "status" -> result.success(
                mapOf(
                    "enabled" to CallAlertService.enabled(context),
                    "state" to CallAlertService.state,
                ),
            )
            "enable" -> {
                val mac: String = call.argument("mac")!!
                if (!CallAlertService.permitted(context)) {
                    result.error("permission", "Phone and Bluetooth permissions are needed", null)
                } else if (!CallAlertService.validMac(mac)) {
                    result.error("mac", "$mac is not a Bluetooth address", null)
                } else {
                    CallAlertService.enable(context, mac, call.argument("auth_key")!!)
                    result.success(null)
                }
            }
            "disable" -> {
                CallAlertService.disable(context)
                result.success(null)
            }
            "pause" -> result.success(CallAlertService.pause())
            "resume" -> {
                CallAlertService.resume()
                result.success(null)
            }
            "test" -> result.success(CallAlertService.test())
            else -> result.notImplemented()
        }
    }
}
