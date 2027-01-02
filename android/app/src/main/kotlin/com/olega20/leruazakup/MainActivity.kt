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
import android.database.sqlite.SQLiteDatabase
import android.telephony.SubscriptionInfo
import android.telephony.SubscriptionManager
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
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
    private val smsSubscriptionsPermissionRequestCode = 4108
    private var permissionResult: MethodChannel.Result? = null
    private var backupFolderResult: MethodChannel.Result? = null
    private var backupFileResult: MethodChannel.Result? = null
    private var smsSubscriptionsResult: MethodChannel.Result? = null

    private var voice: VoiceBridge? = null

    override fun onResume() {
        super.onResume()
        voice?.resume()
    }

    override fun onPause() {
        voice?.pause()
        super.onPause()
    }

    override fun onDestroy() {
        voice?.destroy()
        super.onDestroy()
    }

    override fun onStop() {
        // Foreground-only capture; also stop while the model is loading.
        voice?.stop()
        super.onStop()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        voice = VoiceBridge(this, flutterEngine.dartExecutor.binaryMessenger)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, platformChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getAvailableStorageBytes" -> {
                        try {
                            val directory = File(filesDir, "backups").apply { mkdirs() }
                            result.success(StatFs(directory.absolutePath).availableBytes)
                        } catch (error: Exception) {
                            result.error("storage_unavailable", error.message, null)
                        }
                    }
                    "cleanSuccessfulApiTasks" -> {
                        Thread {
                            var deletedTasks = 0
                            var compacted = false
                            try {
                                val databaseFile = getDatabasePath("lerua_zakup.db")
                                val db = SQLiteDatabase.openDatabase(
                                    databaseFile.absolutePath,
                                    null,
                                    SQLiteDatabase.OPEN_READWRITE
                                )
                                try {
                                    // The Flutter sqflite connection and the API dispatcher may
                                    // briefly hold read/write locks while this native maintenance
                                    // connection is waiting to clean the large cascading history.
                                    // Wait for those short transactions instead of failing instantly
                                    // with SQLITE_BUSY.
                                    // Android treats this PRAGMA as a row-returning query.
                                    // Consume the cursor so the timeout is actually configured.
                                    db.rawQuery("PRAGMA busy_timeout = 60000", null).use { cursor ->
                                        cursor.moveToFirst()
                                    }
                                    db.setForeignKeyConstraintsEnabled(true)
                                    db.beginTransaction()
                                    try {
                                        deletedTasks = db.delete(
                                            "api_tasks",
                                            "status = ? AND task_type NOT IN (?, ?, ?, ?, ?)",
                                            arrayOf(
                                                "succeeded",
                                                "inventory_create",
                                                "inventory_recalculate_calculated_quantity",
                                                "inventory_position_update",
                                                "physicalInvoiceSupply",
                                                "physicalInvoiceMove"
                                            )
                                        )
                                        db.setTransactionSuccessful()
                                    } finally {
                                        db.endTransaction()
                                    }
                                    try {
                                        val checkpointSucceeded = db.rawQuery(
                                            "PRAGMA wal_checkpoint(TRUNCATE)",
                                            null
                                        ).use { cursor ->
                                            cursor.moveToFirst() && cursor.getInt(0) == 0
                                        }
                                        if (checkpointSucceeded) {
                                            db.execSQL("VACUUM")
                                            compacted = true
                                        }
                                    } catch (_: Exception) {
                                        // Rows are already deleted; a later backup/maintenance
                                        // pass can compact the database when no other connection is active.
                                    }
                                } finally {
                                    db.close()
                                }
                                val resultMap = mapOf(
                                    "deletedTasks" to deletedTasks,
                                    "compacted" to compacted
                                )
                                runOnUiThread { result.success(resultMap) }
                            } catch (error: Exception) {
                                runOnUiThread {
                                    result.error(
                                        "storage_cleanup_failed",
                                        error.message ?: error.javaClass.simpleName,
                                        null
                                    )
                                }
                            }
                        }.start()
                    }
                    "getStorageBreakdown" -> {
                        Thread {
                            try {
                                val backupDirectory = File(filesDir, "backups")
                                val databaseDirectory = getDatabasePath("lerua_zakup.db").parentFile
                                val databaseFile = getDatabasePath("lerua_zakup.db")
                                val databaseBytes = directorySize(databaseDirectory)
                                val tableBreakdown = databaseTableBreakdown(databaseFile)
                                val categories = listOf(
                                    mapOf("name" to "База данных", "description" to "SQLite, включая файлы WAL и SHM", "bytes" to databaseBytes, "tables" to tableBreakdown),
                                    mapOf("name" to "Резервные копии", "description" to "Локальные копии внутри приложения", "bytes" to directorySize(backupDirectory)),
                                    mapOf("name" to "Файлы приложения", "description" to "Внутренние документы и служебные файлы", "bytes" to directorySize(filesDir, setOf(backupDirectory.absolutePath))),
                                    mapOf("name" to "Настройки", "description" to "Shared Preferences", "bytes" to directorySize(File(applicationInfo.dataDir, "shared_prefs"))),
                                    mapOf("name" to "Кэш", "description" to "Временные файлы", "bytes" to directorySize(cacheDir) + directorySize(codeCacheDir)),
                                    mapOf("name" to "Служебные данные", "description" to "No-backup и файлы приложения на внешнем накопителе", "bytes" to directorySize(noBackupFilesDir) + (getExternalFilesDir(null)?.let { directorySize(it) } ?: 0L))
                                )
                                val total = categories.sumOf { (it["bytes"] as Number).toLong() }
                                runOnUiThread {
                                    result.success(mapOf("totalBytes" to total, "categories" to categories))
                                }
                            } catch (error: Exception) {
                                runOnUiThread {
                                    result.error("storage_scan_failed", error.message ?: error.javaClass.simpleName, null)
                                }
                            }
                        }.start()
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
                    "chooseSupplierLinksFile" -> {
                        if (backupFileResult != null) {
                            result.error("picker_busy", "Выбор файла уже открыт", null)
                        } else {
                            backupFileResult = result
                            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                                addCategory(Intent.CATEGORY_OPENABLE)
                                type = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                            }
                            startActivityForResult(intent, backupFileRequestCode)
                        }
                    }
                    "readSupplierLinksFile" -> {
                        val uri = Uri.parse(call.argument<String>("uri")!!)
                        Thread {
                            try {
                                if (uri.scheme != "content") throw IllegalArgumentException("Некорректный файл")
                                val input = contentResolver.openInputStream(uri)
                                    ?: throw IllegalStateException("Не удалось открыть Excel")
                                val bytes = input.use { source ->
                                    val output = java.io.ByteArrayOutputStream()
                                    val buffer = ByteArray(64 * 1024)
                                    var total = 0
                                    while (true) {
                                        val length = source.read(buffer)
                                        if (length < 0) break
                                        total += length
                                        if (total > 10 * 1024 * 1024) throw IllegalArgumentException("Файл больше 10 МБ")
                                        output.write(buffer, 0, length)
                                    }
                                    output.toByteArray()
                                }
                                runOnUiThread { result.success(bytes) }
                            } catch (error: Exception) {
                                runOnUiThread { result.error("supplier_links_read_failed", error.message, null) }
                            }
                        }.start()
                    }
                    "writeBackupFileFromPath" -> {
                        val folder = call.argument<String>("folderUri")!!
                        val name = call.argument<String>("fileName")!!
                        val sourcePath = call.argument<String>("sourcePath")!!
                        Thread {
                            var partialFile: File? = null
                            var createdDocument: Uri? = null
                            try {
                                val source = File(sourcePath)
                                if (!source.isFile) throw IllegalStateException("Файл базы данных не найден")
                                val destination: String
                                if (folder == "app://backups") {
                                    val directory = File(filesDir, "backups").apply { mkdirs() }
                                    val file = File(directory, name)
                                    partialFile = file
                                    FileInputStream(source).use { input ->
                                        FileOutputStream(file).use { output ->
                                            input.copyTo(output, 64 * 1024)
                                            output.fd.sync()
                                        }
                                    }
                                    destination = "app-backup:///" + Uri.encode(name)
                                } else {
                                    val tree = Uri.parse(folder)
                                    val treeId = DocumentsContract.getTreeDocumentId(tree)
                                    val parent = DocumentsContract.buildDocumentUriUsingTree(tree, treeId)
                                    val file = DocumentsContract.createDocument(contentResolver, parent,
                                        "application/octet-stream", name)
                                        ?: throw IllegalStateException("Не удалось создать файл резервной копии")
                                    createdDocument = file
                                    val output = contentResolver.openOutputStream(file, "w")
                                        ?: throw IllegalStateException("Хранилище не открыло файл для записи")
                                    FileInputStream(source).use { input ->                                        output.use { input.copyTo(it, 64 * 1024) }
                                    }
                                    destination = file.toString()
                                }
                                runOnUiThread { result.success(destination) }
                            } catch (error: Exception) {
                                partialFile?.delete()
                                createdDocument?.let {
                                    try { DocumentsContract.deleteDocument(contentResolver, it) }
                                    catch (_: Exception) { }
                                }
                                runOnUiThread {
                                    result.error("backup_write_failed", "${error.javaClass.simpleName}: ${error.message ?: "без описания"}", null)
                                }
                            }
                        }.start()
                    }
                    "verifyBackupFile" -> {
                        val uri = Uri.parse(call.argument<String>("uri")!!)
                        Thread {
                            try {
                                val expectedSchemaVersion = call.argument<Int>("expectedSchemaVersion")
                                    ?: throw IllegalArgumentException("Missing expected schema version")
                                val size = verifyBackupDatabase(uri, expectedSchemaVersion)
                                runOnUiThread { result.success(size) }
                            } catch (error: Exception) {
                                runOnUiThread {
                                    result.error("backup_verify_failed", "${error.javaClass.simpleName}: ${error.message ?: "без описания"}", null)
                                }
                            }
                        }.start()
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
                                val output = contentResolver.openOutputStream(file, "w")
                                    ?: throw IllegalStateException("Хранилище не открыло файл для записи")
                                output.use {
                                    it.write(bytes)
                                    it.flush()
                                }
                                result.success(file.toString())
                            }
                        } catch (error: Exception) {
                            result.error("backup_write_failed", "${error.javaClass.simpleName}: ${error.message ?: "без описания"}", null)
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
                            result.error("backup_list_failed", "${error.javaClass.simpleName}: ${error.message ?: "без описания"}", null)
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
                            result.error("backup_delete_failed", "${error.javaClass.simpleName}: ${error.message ?: "без описания"}", null)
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
                            result.error("backup_share_failed", "${error.javaClass.simpleName}: ${error.message ?: "без описания"}", null)
                        }
                    }
                    "readBackupFileToPath" -> {
                        val uri = Uri.parse(call.argument<String>("uri")!!)
                        val destinationPath = call.argument<String>("destinationPath")!!
                        Thread {
                            try {
                                val destination = File(destinationPath)
                                destination.parentFile?.mkdirs()
                                val input = if (uri.scheme == "app-backup") {
                                    val name = uri.lastPathSegment
                                        ?: throw IllegalArgumentException("Некорректное имя резервной копии")
                                    val source = File(File(filesDir, "backups"), name)
                                    if (!source.isFile) {
                                        throw IllegalStateException("Резервная копия не найдена")
                                    }
                                    FileInputStream(source)
                                } else {
                                    contentResolver.openInputStream(uri)
                                        ?: throw IllegalStateException("Не удалось открыть файл резервной копии")
                                }
                                input.use { source ->
                                    FileOutputStream(destination).use { output ->
                                        source.copyTo(output, 64 * 1024)
                                        output.fd.sync()
                                    }
                                }
                                val length = destination.length()
                                runOnUiThread { result.success(length) }
                            } catch (error: Exception) {
                                runOnUiThread {
                                    result.error("backup_read_failed", "${error.javaClass.simpleName}: ${error.message ?: "без описания"}", null)
                                }
                            }
                        }.start()
                    }
                    "getActiveSmsSubscriptions" -> {
                        if (ContextCompat.checkSelfPermission(this, Manifest.permission.READ_PHONE_STATE) !=
                            PackageManager.PERMISSION_GRANTED
                        ) {
                            if (smsSubscriptionsResult != null) {
                                result.error("sms_permission_in_progress", "Запрос разрешения уже выполняется", null)
                            } else {
                                smsSubscriptionsResult = result
                                ActivityCompat.requestPermissions(
                                    this,
                                    arrayOf(Manifest.permission.READ_PHONE_STATE),
                                    smsSubscriptionsPermissionRequestCode
                                )
                            }
                        } else {
                            try {
                                result.success(activeSmsSubscriptions())
                            } catch (error: Exception) {
                                result.error("sms_sim_unavailable", error.javaClass.simpleName, null)
                            }
                        }
                    }
                    "openSupplierDialer" -> {
                        try {
                            val phone = call.argument<String>("phone")?.trim().orEmpty()
                            if (phone.isBlank()) {
                                result.error("supplier_phone_missing", "Номер телефона не указан", null)
                            } else {
                                startActivity(Intent(Intent.ACTION_DIAL, Uri.fromParts("tel", phone, null)))
                                result.success(true)
                            }
                        } catch (error: Exception) {
                            result.error("supplier_dialer_unavailable", error.message, null)
                        }
                    }
                    "sendSupplierMessage" -> {
                        try {
                            val method = call.argument<String>("method") ?: "share"
                            val phone = call.argument<String>("phone") ?: ""
                            val message = call.argument<String>("message") ?: ""
                            if (method == "sms") {
                                val subscriptionId = call.argument<Int>("subscriptionId")
                                val slotIndex = call.argument<Int>("slotIndex")
                                if (subscriptionId == null || slotIndex == null) {
                                    result.error("sms_sim_not_configured", "Сначала выберите SIM-карту по умолчанию в настройках", null)
                                } else {
                                    openSmsWithSim(phone, message, subscriptionId, slotIndex, result)
                                }
                            } else {
                                if (method == "telegram") {
                                    val normalizedPhone = phone.filter { it.isDigit() }
                                    if (normalizedPhone.isBlank()) {
                                        result.error("supplier_phone_missing", "Для поиска в Telegram нужен номер телефона", null)
                                    } else {
                                        val intent = Intent(
                                            Intent.ACTION_VIEW,
                                            Uri.parse("tg://resolve?phone=$normalizedPhone&text=${Uri.encode(message)}")
                                        )
                                        try {
                                            startActivity(intent)
                                            result.success(true)
                                        } catch (_: Exception) {
                                            result.error("telegram_unavailable", "Не удалось открыть Telegram по номеру телефона", null)
                                        }
                                    }
                                } else {
                                    val intent = Intent(Intent.ACTION_SEND).apply {
                                        type = "text/plain"
                                        putExtra(Intent.EXTRA_TEXT, message)
                                    }
                                    startActivity(Intent.createChooser(intent, "Поделиться заявкой"))
                                    result.success(true)
                                }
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

    private fun databaseTableBreakdown(databaseFile: File): List<Map<String, Any>> {
        if (!databaseFile.isFile) return emptyList()
        val database = SQLiteDatabase.openDatabase(
            databaseFile.absolutePath,
            null,
            SQLiteDatabase.OPEN_READONLY
        )
        try {
            val tableNames = mutableListOf<String>()
            database.rawQuery(
                "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' ORDER BY name",
                null
            ).use { cursor ->
                while (cursor.moveToNext()) tableNames.add(cursor.getString(0))
            }

            val allocatedBytes = mutableMapOf<String, Long>()
            var hasDbstat = false
            try {
                database.rawQuery(
                    "SELECT s.tbl_name, SUM(d.pgsize) FROM dbstat d JOIN sqlite_master s ON s.name = d.name GROUP BY s.tbl_name",
                    null
                ).use { cursor ->
                    while (cursor.moveToNext()) {
                        allocatedBytes[cursor.getString(0)] = cursor.getLong(1)
                    }
                }
                hasDbstat = true
            } catch (_: Exception) {
                // Some Android SQLite builds do not include the optional dbstat module.
            }

            return tableNames.map { tableName ->
                val quotedTable = "\"" + tableName.replace("\"", "\"\"") + "\""
                var rowCount = 0L
                var payloadBytes = 0L
                database.rawQuery("SELECT COUNT(*) FROM $quotedTable", null).use { cursor ->
                    if (cursor.moveToFirst()) rowCount = cursor.getLong(0)
                }
                if (hasDbstat) {
                    payloadBytes = allocatedBytes[tableName] ?: 0L
                } else {
                    val columns = mutableListOf<String>()
                    database.rawQuery("PRAGMA table_info($quotedTable)", null).use { cursor ->
                        val nameIndex = cursor.getColumnIndex("name")
                        while (cursor.moveToNext()) {
                            if (nameIndex >= 0) columns.add(cursor.getString(nameIndex))
                        }
                    }
                    if (columns.isNotEmpty()) {
                        val expression = columns.joinToString(" + ") { column ->
                            "COALESCE(length(CAST(\"" + column.replace("\"", "\"\"") + "\" AS BLOB)), 0)"
                        }
                        database.rawQuery(
                            "SELECT COALESCE(SUM($expression), 0) FROM $quotedTable",
                            null
                        ).use { cursor ->
                            if (cursor.moveToFirst()) payloadBytes = cursor.getLong(0)
                        }
                    }
                }
                mapOf(
                    "name" to tableName,
                    "rows" to rowCount,
                    "bytes" to payloadBytes,
                    "isExact" to hasDbstat
                )
            }.sortedByDescending { (it["bytes"] as Number).toLong() }
        } finally {
            database.close()
        }
    }

    private fun directorySize(directory: File?, excludedPaths: Set<String> = emptySet()): Long {
        if (directory == null || !directory.exists()) return 0L
        if (directory.absolutePath in excludedPaths) return 0L
        if (directory.isFile) return directory.length()
        return directory.listFiles()?.sumOf { child ->
            if (child.absolutePath in excludedPaths) 0L
            else if (child.isDirectory) directorySize(child, excludedPaths)
            else child.length()
        } ?: 0L
    }

    private fun verifyBackupDatabase(uri: Uri, expectedSchemaVersion: Int): Long {
        if (uri.scheme == "app-backup") {
            val name = uri.lastPathSegment
                ?: throw IllegalArgumentException("Некорректное имя резервной копии")
            val file = File(File(filesDir, "backups"), name)
            if (!file.isFile || file.length() <= 0L) {
                throw IllegalStateException("Файл резервной копии отсутствует или пуст")
            }
            val database = SQLiteDatabase.openDatabase(
                file.absolutePath,
                null,
                SQLiteDatabase.OPEN_READONLY
            )
            try {
                validateBackupDatabase(database, expectedSchemaVersion)
            } finally {
                database.close()
            }
            return file.length()
        }

        // SAF providers may expose a pipe or a descriptor that SQLite cannot
        // seek/read through /proc/self/fd. Copy the document to a regular
        // temporary file first, then verify that file with Android SQLite.
        val temporaryFile = File.createTempFile("lerua_backup_verify_", ".db", cacheDir)
        try {
            val input = contentResolver.openInputStream(uri)
                ?: throw IllegalStateException("Не удалось открыть резервную копию для проверки")
            input.use { source ->
                FileOutputStream(temporaryFile).use { output ->
                    source.copyTo(output, 64 * 1024)
                    output.fd.sync()
                }
            }
            if (temporaryFile.length() <= 0L) {
                throw IllegalStateException("Файл резервной копии отсутствует или пуст")
            }
            val database = SQLiteDatabase.openDatabase(
                temporaryFile.absolutePath,
                null,
                SQLiteDatabase.OPEN_READONLY
            )
            try {
                validateBackupDatabase(database, expectedSchemaVersion)
            } finally {
                database.close()
            }
            return temporaryFile.length()
        } finally {
            temporaryFile.delete()
        }
    }

    private fun validateBackupDatabase(database: SQLiteDatabase, expectedSchemaVersion: Int) {
        database.rawQuery("PRAGMA integrity_check", null).use { cursor ->
            if (!cursor.moveToFirst() || cursor.getString(0) != "ok") {
                throw IllegalStateException("Проверка целостности SQLite не пройдена")
            }
            while (cursor.moveToNext()) {
                if (cursor.getString(0) != "ok") {
                    throw IllegalStateException("Проверка целостности SQLite не пройдена")
                }
            }
        }

        val requiredTables = listOf(
            "schema_migrations", "app_settings", "sync_runs", "products",
            "warehouses", "storage_locations", "product_storage_assignments",
            "product_warehouse_stock", "organizations", "payment_methods",
            "suppliers", "product_supplier_assignments", "inventory_sessions",
            "inventory_lines", "business_operations", "business_operation_lines",
            "custom_units", "product_custom_units",
            "product_transfer_source_preferences", "business_operation_supplier_cards",
            "warehouse_journal_entries", "warehouse_journal_events", "api_tasks",
            "api_task_attempts", "api_task_events", "api_queue_state",
            "journal_api_task_links", "warehouse_log"
        ) + if (expectedSchemaVersion >= 19) listOf("supplier_invoice_steps") else emptyList()
        val missing = requiredTables.filter { table ->
            database.rawQuery(
                "SELECT 1 FROM sqlite_master WHERE type='table' AND name=?",
                arrayOf(table)
            ).use { cursor -> !cursor.moveToFirst() }
        }
        if (missing.isNotEmpty()) {
            throw IllegalStateException(
                "В резервной копии отсутствуют обязательные таблицы: ${missing.joinToString(", ")}"
            )
        }

        database.rawQuery(
            "SELECT MAX(version), COUNT(*) FROM schema_migrations",
            null
        ).use { cursor ->
            if (!cursor.moveToFirst() || cursor.isNull(0) || cursor.getInt(1) == 0 ||
                cursor.getInt(0) != expectedSchemaVersion || database.version != expectedSchemaVersion) {
                throw IllegalStateException("Неподдерживаемая версия структуры базы данных")
            }
        }

        database.rawQuery("PRAGMA foreign_key_check", null).use { cursor ->
            if (cursor.moveToFirst()) {
                val table = cursor.getString(0)
                val parent = cursor.getString(2)
                throw IllegalStateException(
                    "В резервной копии нарушены связи SQLite: $table -> $parent"
                )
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

    private fun activeSmsSubscriptions(): List<Map<String, Any>> {
        val manager = getSystemService(SubscriptionManager::class.java)
        val subscriptions: List<SubscriptionInfo> =
            manager.activeSubscriptionInfoList ?: emptyList()
        return subscriptions.map { info ->
            mapOf(
                "subscriptionId" to info.subscriptionId,
                "slotIndex" to info.simSlotIndex,
                "carrierName" to (info.carrierName?.toString() ?: "")
            )
        }
    }

    private fun openSmsWithSim(
        phone: String,
        message: String,
        subscriptionId: Int,
        slotIndex: Int,
        result: MethodChannel.Result
    ) {
        if (ContextCompat.checkSelfPermission(this, Manifest.permission.READ_PHONE_STATE) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            result.error(
                "sms_permission_denied",
                "Разрешение на просмотр SIM-карт отозвано. Выберите SIM-карту заново в настройках.",
                null
            )
            return
        }
        val selected = try {
            activeSmsSubscriptions().firstOrNull {
                it["subscriptionId"] == subscriptionId && it["slotIndex"] == slotIndex
            }
        } catch (error: Exception) {
            result.error("sms_sim_unavailable", error.javaClass.simpleName, null)
            return
        }
        if (selected == null) {
            result.error(
                "sms_sim_unavailable",
                "Выбранная SIM-карта больше не активна. Выберите SIM-карту заново в настройках.",
                null
            )
            return
        }
        val intent = Intent(Intent.ACTION_SENDTO, Uri.parse("smsto:$phone")).apply {
            putExtra("sms_body", message)
            putExtra("subscription", subscriptionId)
            putExtra(SubscriptionManager.EXTRA_SUBSCRIPTION_INDEX, subscriptionId)
            putExtra(SubscriptionManager.EXTRA_SLOT_INDEX, slotIndex)
        }
        try {
            startActivity(intent)
            result.success(true)
        } catch (error: Exception) {
            result.error("supplier_message_failed", error.message, null)
        }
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
        if (requestCode == 4812) voice?.permissionResult()
        if (requestCode == permissionRequestCode) {
            permissionResult?.success(
                grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED
            )
            permissionResult = null
        } else if (requestCode == smsSubscriptionsPermissionRequestCode) {
            val callback = smsSubscriptionsResult
            smsSubscriptionsResult = null
            if (grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED && callback != null) {
                try {
                    callback.success(activeSmsSubscriptions())
                } catch (error: Exception) {
                    callback.error("sms_sim_unavailable", error.javaClass.simpleName, null)
                }
            } else {
                callback?.error(
                    "sms_permission_denied",
                    "Для выбора SIM требуется разрешение на просмотр установленных SIM-карт",
                    null
                )
            }
        }
    }
}