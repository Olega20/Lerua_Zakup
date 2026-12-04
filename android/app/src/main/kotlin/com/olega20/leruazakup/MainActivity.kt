package com.olega20.leruazakup

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationChannelGroup
import android.app.NotificationManager
import android.content.pm.PackageManager
import android.content.Intent
import android.net.Uri
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import android.media.AudioAttributes
import android.media.RingtoneManager
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.os.Build
import android.os.StatFs
import android.telephony.SubscriptionInfo
import android.telephony.SubscriptionManager
import java.io.File
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.EventChannel

class MainActivity : FlutterActivity() {
    private val channelName = "lerua_zakup/notifications"
    private val platformChannelName = "lerua_zakup/platform"
    private val connectivityChannelName = "lerua_zakup/connectivity"
    private val permissionRequestCode = 4107
    private val backupFolderRequestCode = 6101
    private val backupFileRequestCode = 6102
    private val smsPermissionRequestCode = 4108
    private var permissionResult: MethodChannel.Result? = null
    private var backupFolderResult: MethodChannel.Result? = null
    private var backupFileResult: MethodChannel.Result? = null
    private var smsPermissionResult: MethodChannel.Result? = null
    private var pendingSms: Pair<String, String>? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, platformChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getAvailableStorageBytes" -> {
                        try {
                            result.success(StatFs(filesDir.absolutePath).availableBytes)
                        } catch (error: Exception) {
                            result.error("storage_unavailable", error.message, null)
                        }
                    }
                    "chooseBackupFolder" -> {
                        backupFolderResult = result
                        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE)
                        intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or
                            Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                            Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
                        startActivityForResult(intent, backupFolderRequestCode)
                    }
                    "chooseBackupFile" -> {
                        backupFileResult = result
                        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = "*/*"
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or
                                Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
                        }
                        startActivityForResult(intent, backupFileRequestCode)
                    }
                    "writeBackupFile" -> {
                        try {
                            val folder = call.argument<String>("folderUri")!!
                            val name = call.argument<String>("fileName")!!
                            val bytes = call.argument<ByteArray>("bytes")!!
                            if (folder == "app://backups") {
                                val directory = File(filesDir, "backups").apply { mkdirs() }
                                val file = File(directory, name)
                                file.writeBytes(bytes)
                                result.success(file.absolutePath)
                            } else {
                                val tree = Uri.parse(folder)
                                val treeId = DocumentsContract.getTreeDocumentId(tree)
                                val parent = DocumentsContract.buildDocumentUriUsingTree(tree, treeId)
                                val file = DocumentsContract.createDocument(contentResolver, parent,
                                    "application/octet-stream", name)
                                    ?: throw IllegalStateException("Не удалось создать файл резервной копии")
                                contentResolver.openOutputStream(file, "wt")!!.use { it.write(bytes) }
                                result.success(file.toString())
                            }
                        } catch (error: Exception) {
                            result.error("backup_write_failed", error.javaClass.simpleName, null)
                        }
                    }
                    "listBackupFiles" -> {
                        try {
                            val folder = call.argument<String>("folderUri")!!
                            val files = mutableListOf<Map<String, Any?>>()
                            if (folder == "app://backups") {
                                val directory = File(filesDir, "backups")
                                directory.listFiles()?.filter { it.isFile }?.forEach { file ->
                                    files.add(mapOf(
                                        "name" to file.name,
                                        "modified" to file.lastModified(),
                                        "uri" to "app-backup:///" + Uri.encode(file.name)
                                    ))
                                }
                            } else {
                                val tree = Uri.parse(folder)
                                val treeId = DocumentsContract.getTreeDocumentId(tree)
                                val children = DocumentsContract.buildChildDocumentsUriUsingTree(tree, treeId)
                                contentResolver.query(children,
                                    arrayOf(DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                                        DocumentsContract.Document.COLUMN_DISPLAY_NAME,
                                        DocumentsContract.Document.COLUMN_LAST_MODIFIED),
                                    null, null, null)?.use { cursor ->
                                    while (cursor.moveToNext()) {
                                        val id = cursor.getString(0)
                                        files.add(mapOf(
                                            "name" to cursor.getString(1),
                                            "modified" to cursor.getLong(2),
                                            "uri" to DocumentsContract.buildDocumentUriUsingTree(tree, id).toString()
                                        ))
                                    }
                                }
                            }
                            result.success(files)
                        } catch (error: Exception) {
                            result.error("backup_list_failed", error.javaClass.simpleName, null)
                        }
                    }
                    "deleteBackupFile" -> {
                        try {
                            val uri = Uri.parse(call.argument<String>("uri")!!)
                            if (uri.scheme == "app-backup") {
                                val name = uri.lastPathSegment ?: throw IllegalArgumentException("Invalid backup name")
                                val file = File(File(filesDir, "backups"), name)
                                result.success(!file.exists() || file.delete())
                            } else {
                                result.success(DocumentsContract.deleteDocument(contentResolver, uri))
                            }
                        } catch (error: Exception) {
                            result.error("backup_delete_failed", error.javaClass.simpleName, null)
                        }
                    }
                    "shareBackupFile" -> {
                        try {
                            val name = call.argument<String>("fileName")!!
                            val selectedUri = call.argument<String>("uri")?.let { Uri.parse(it) }
                            val uri = if (selectedUri?.scheme == "app-backup") {
                                val file = File(File(filesDir, "backups"), name)
                                if (!file.isFile) throw IllegalStateException("Резервная копия не найдена")
                                FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
                            } else if (selectedUri != null) {
                                selectedUri
                            } else {
                                val file = File(File(filesDir, "backups"), name)
                                if (!file.isFile) throw IllegalStateException("Резервная копия не найдена")
                                FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
                            }
                            val sendIntent = Intent(Intent.ACTION_SEND).apply {
                                type = "application/octet-stream"
                                putExtra(Intent.EXTRA_STREAM, uri)
                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                            }
                            startActivity(Intent.createChooser(sendIntent, "Отправить резервную копию"))
                            result.success(true)
                        } catch (error: Exception) {
                            result.error("backup_share_failed", error.javaClass.simpleName, null)
                        }
                    }
                    "readBackupFile" -> {
                        try {
                            val uri = Uri.parse(call.argument<String>("uri")!!)
                            val bytes = contentResolver.openInputStream(uri)!!.use { it.readBytes() }
                            result.success(bytes)
                        } catch (error: Exception) {
                            result.error("backup_read_failed", error.javaClass.simpleName, null)
                        }
                    }
                    "sendSupplierMessage" -> {
                        try {
                            val method = call.argument<String>("method") ?: "share"
                            val phone = call.argument<String>("phone") ?: ""
                            val message = call.argument<String>("message") ?: ""
                            if (method == "sms") {
                                openSmsWithSim(phone, message, result)
                            } else {
                                val intent = when (method) {
                                    "telegram" -> Intent(Intent.ACTION_VIEW, Uri.parse("tg://resolve?phone=${Uri.encode(phone)}&text=${Uri.encode(message)}"))
                                    else -> Intent(Intent.ACTION_SEND).apply { type = "text/plain"; putExtra(Intent.EXTRA_TEXT, message) }
                                }
                                if (method == "share") startActivity(Intent.createChooser(intent, "Поделиться заявкой"))
                                else try { startActivity(intent) } catch (_: Exception) {
                                    startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("https://t.me/+$phone?text=${Uri.encode(message)}")))
                                }
                                result.success(true)
                            }
                        } catch (error: Exception) { result.error("supplier_message_failed", error.message, null) }
                    }
                    else -> result.notImplemented()
                }
            }
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, connectivityChannelName)
            .setStreamHandler(ConnectivityStreamHandler())
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "createChannels" -> {
                        createNotificationChannels()
                        result.success(null)
                    }
                    "requestPermission" -> requestNotificationPermission(result)
                    else -> result.notImplemented()
                }
            }
    }

    @Deprecated("Deprecated in Android")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == backupFolderRequestCode) {
            val callback = backupFolderResult
            backupFolderResult = null
            val uri = if (resultCode == RESULT_OK) data?.data else null
            if (uri != null) {
                try {
                    val flags = (data?.flags ?: 0) and
                        (Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
                    contentResolver.takePersistableUriPermission(uri, flags)
                    callback?.success(uri.toString())
                } catch (error: Exception) {
                    callback?.error("backup_permission_failed", error.javaClass.simpleName, null)
                }
            } else {
                callback?.success(null)
            }
        } else if (requestCode == backupFileRequestCode) {
            val callback = backupFileResult
            backupFileResult = null
            val uri = if (resultCode == RESULT_OK) data?.data else null
            if (uri != null) {
                try {
                    val flags = (data?.flags ?: 0) and Intent.FLAG_GRANT_READ_URI_PERMISSION
                    contentResolver.takePersistableUriPermission(uri, flags)
                } catch (_: Exception) { }
                callback?.success(uri.toString())
            } else {
                callback?.success(null)
            }
        }
    }

    private inner class ConnectivityStreamHandler : EventChannel.StreamHandler {
        private var callback: ConnectivityManager.NetworkCallback? = null
        private var sink: EventChannel.EventSink? = null

        override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
            onCancel(null)
            sink = events
            val manager = getSystemService(ConnectivityManager::class.java)
            val networkCallback = object : ConnectivityManager.NetworkCallback() {
                override fun onAvailable(network: Network) = emitCurrentStatus(manager)
                override fun onLost(network: Network) = emitCurrentStatus(manager)
                override fun onCapabilitiesChanged(
                    network: Network,
                    capabilities: NetworkCapabilities
                ) = emitCurrentStatus(manager)
            }
            callback = networkCallback
            try {
                manager.registerDefaultNetworkCallback(networkCallback)
                emitCurrentStatus(manager)
            } catch (error: Exception) {
                events.error("connectivity_unavailable", error.message, null)
            }
        }

        private fun emitCurrentStatus(manager: ConnectivityManager) {
            val network = manager.activeNetwork
            val capabilities = network?.let { manager.getNetworkCapabilities(it) }
            val hasValidatedInternet = capabilities != null &&
                capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) &&
                capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)
            runOnUiThread { sink?.success(hasValidatedInternet) }
        }

        override fun onCancel(arguments: Any?) {
            val current = callback
            if (current != null) {
                val manager = getSystemService(ConnectivityManager::class.java)
                try {
                    manager.unregisterNetworkCallback(current)
                } catch (_: Exception) {
                    // The callback may already have been unregistered by Android.
                }
            }
            callback = null
            sink = null
        }
    }

    private fun openSmsWithSim(phone: String, message: String, result: MethodChannel.Result) {
        if (ContextCompat.checkSelfPermission(this, Manifest.permission.READ_PHONE_STATE) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            if (smsPermissionResult != null) {
                result.error("sms_permission_in_progress", "Запрос разрешения уже выполняется", null)
                return
            }
            smsPermissionResult = result
            pendingSms = phone to message
            ActivityCompat.requestPermissions(
                this,
                arrayOf(Manifest.permission.READ_PHONE_STATE),
                smsPermissionRequestCode
            )
            return
        }
        showSmsSubscriptionPicker(phone, message, result)
    }

    private fun showSmsSubscriptionPicker(
        phone: String,
        message: String,
        result: MethodChannel.Result
    ) {
        val manager = getSystemService(SubscriptionManager::class.java)
        val subscriptions: List<SubscriptionInfo> =
            manager.activeSubscriptionInfoList ?: emptyList()
        if (subscriptions.isEmpty()) {
            result.error("sms_sim_unavailable", "Не удалось определить активные SIM-карты", null)
            return
        }
        val labels = subscriptions.map { info ->
            val slot = info.simSlotIndex + 1
            val carrier = info.carrierName?.toString()?.takeIf { it.isNotBlank() }
            if (carrier == null) "SIM $slot" else "SIM $slot — $carrier"
        }.toTypedArray()
        androidx.appcompat.app.AlertDialog.Builder(this)
            .setTitle("Выберите SIM-карту для SMS")
            .setItems(labels) { _, selectedIndex ->
                val selected = subscriptions[selectedIndex]
                val intent = Intent(Intent.ACTION_SENDTO, Uri.parse("smsto:$phone")).apply {
                    putExtra("sms_body", message)
                    putExtra("subscription", selected.subscriptionId)
                    putExtra(SubscriptionManager.EXTRA_SUBSCRIPTION_INDEX, selected.subscriptionId)
                    putExtra(SubscriptionManager.EXTRA_SLOT_INDEX, selected.simSlotIndex)
                }
                try {
                    startActivity(intent)
                    result.success(true)
                } catch (error: Exception) {
                    result.error("supplier_message_failed", error.message, null)
                }
            }
            .setOnCancelListener { result.success(false) }
            .show()
    }

    private fun createNotificationChannels() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(NotificationManager::class.java)
        manager.createNotificationChannelGroup(
            NotificationChannelGroup("lerua_updates", "Lerua Zakup")
        )
        val channel = NotificationChannel(
            "lerua_general",
            "Уведомления приложения",
            NotificationManager.IMPORTANCE_DEFAULT
        ).apply {
            description = "Уведомления Lerua Zakup"
            group = "lerua_updates"
            setSound(
                RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION),
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_NOTIFICATION)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                    .build()
            )
        }
        manager.createNotificationChannel(channel)
    }

    private fun requestNotificationPermission(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < 33 ||
            ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS) ==
            PackageManager.PERMISSION_GRANTED
        ) {
            result.success(true)
            return
        }
        if (permissionResult != null) {
            result.error("permission_in_progress", "Notification permission request is already active", null)
            return
        }
        permissionResult = result
        ActivityCompat.requestPermissions(
            this,
            arrayOf(Manifest.permission.POST_NOTIFICATIONS),
            permissionRequestCode
        )
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == permissionRequestCode) {
            permissionResult?.success(
                grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED
            )
            permissionResult = null
        } else if (requestCode == smsPermissionRequestCode) {
            val callback = smsPermissionResult
            smsPermissionResult = null
            val pending = pendingSms
            pendingSms = null
            if (grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED && pending != null && callback != null) {
                try {
                    showSmsSubscriptionPicker(pending.first, pending.second, callback)
                } catch (error: Exception) {
                    callback.error("sms_sim_unavailable", error.message, null)
                }
            } else {
                callback?.error("sms_permission_denied", "Для выбора SIM требуется разрешение на просмотр установленных SIM-карт", null)
            }
        }
    }
}
