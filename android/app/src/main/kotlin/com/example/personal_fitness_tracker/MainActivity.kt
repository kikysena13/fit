package com.example.personal_fitness_tracker

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    companion object {
        private const val CHANNEL = "personal_fitness_tracker/shared_storage"
        private const val REQUEST_FOLDER = 1701
        private const val DATA_FILE_NAME = "fittrack_data.json"
        private const val STORAGE_PREFS = "fittrack_shared_storage"
        private const val FOLDER_URI_KEY = "folder_uri"
    }

    private var pendingFolderResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                try {
                    when (call.method) {
                        "hasSelectedFolder" -> result.success(hasSelectedFolder())
                        "pickFolder" -> pickFolder(result)
                        "readData" -> result.success(readData())
                        "writeData" -> {
                            val data = call.arguments as? String
                                ?: throw IllegalArgumentException("Data penyimpanan kosong.")
                            writeData(data)
                            result.success(null)
                        }
                        else -> result.notImplemented()
                    }
                } catch (error: Exception) {
                    result.error("SHARED_STORAGE_ERROR", error.message, null)
                }
            }
    }

    private fun hasSelectedFolder(): Boolean {
        val uri = selectedFolderUri() ?: return false
        val hasPermission = contentResolver.persistedUriPermissions.any {
            it.uri == uri && it.isReadPermission && it.isWritePermission
        }
        if (!hasPermission) {
            getSharedPreferences(STORAGE_PREFS, MODE_PRIVATE)
                .edit()
                .remove(FOLDER_URI_KEY)
                .apply()
        }
        return hasPermission
    }

    private fun selectedFolderUri(): Uri? {
        val value = getSharedPreferences(STORAGE_PREFS, MODE_PRIVATE)
            .getString(FOLDER_URI_KEY, null) ?: return null
        return Uri.parse(value)
    }

    private fun pickFolder(result: MethodChannel.Result) {
        if (pendingFolderResult != null) {
            result.error("PICKER_BUSY", "Pemilih folder sedang terbuka.", null)
            return
        }
        pendingFolderResult = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
            addFlags(
                Intent.FLAG_GRANT_READ_URI_PERMISSION or
                    Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                    Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or
                    Intent.FLAG_GRANT_PREFIX_URI_PERMISSION
            )
        }
        try {
            startActivityForResult(intent, REQUEST_FOLDER)
        } catch (error: Exception) {
            pendingFolderResult = null
            throw error
        }
    }

    @Deprecated("Deprecated in Android")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != REQUEST_FOLDER) return

        val result = pendingFolderResult ?: return
        pendingFolderResult = null
        if (resultCode != Activity.RESULT_OK || data?.data == null) {
            result.success(false)
            return
        }

        try {
            val uri = data.data!!
            val permissionFlags = data.flags and
                (Intent.FLAG_GRANT_READ_URI_PERMISSION or
                    Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
            contentResolver.takePersistableUriPermission(uri, permissionFlags)
            getSharedPreferences(STORAGE_PREFS, MODE_PRIVATE)
                .edit()
                .putString(FOLDER_URI_KEY, uri.toString())
                .apply()
            result.success(true)
        } catch (error: Exception) {
            result.error("FOLDER_PERMISSION_ERROR", error.message, null)
        }
    }

    private fun readData(): String? {
        val folderUri = selectedFolderUri()
            ?: throw IllegalStateException("Folder penyimpanan belum dipilih.")
        val fileUri = findDataFile(folderUri) ?: return null
        return contentResolver.openInputStream(fileUri)
            ?.bufferedReader(Charsets.UTF_8)
            ?.use { it.readText() }
            ?: throw IllegalStateException("Berkas penyimpanan tidak dapat dibaca.")
    }

    private fun writeData(data: String) {
        val folderUri = selectedFolderUri()
            ?: throw IllegalStateException("Folder penyimpanan belum dipilih.")
        val fileUri = findDataFile(folderUri)
            ?: DocumentsContract.createDocument(
                contentResolver,
                folderDocumentUri(folderUri),
                "application/json",
                DATA_FILE_NAME
            )
            ?: throw IllegalStateException("Berkas penyimpanan tidak dapat dibuat.")
        contentResolver.openOutputStream(fileUri, "wt")
            ?.bufferedWriter(Charsets.UTF_8)
            ?.use { it.write(data) }
            ?: throw IllegalStateException("Berkas penyimpanan tidak dapat ditulis.")
    }

    private fun findDataFile(folderUri: Uri): Uri? {
        val treeDocumentId = DocumentsContract.getTreeDocumentId(folderUri)
        val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(
            folderUri,
            treeDocumentId
        )
        var fileUri: Uri? = null
        contentResolver.query(
            childrenUri,
            arrayOf(
                DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                OpenableColumns.DISPLAY_NAME
            ),
            null,
            null,
            null
        )?.use { cursor ->
            val idColumn = cursor.getColumnIndexOrThrow(
                DocumentsContract.Document.COLUMN_DOCUMENT_ID
            )
            val nameColumn = cursor.getColumnIndexOrThrow(OpenableColumns.DISPLAY_NAME)
            while (cursor.moveToNext()) {
                if (cursor.getString(nameColumn) == DATA_FILE_NAME) {
                    fileUri = DocumentsContract.buildDocumentUriUsingTree(
                        folderUri,
                        cursor.getString(idColumn)
                    )
                    break
                }
            }
        }
        return fileUri
    }

    private fun folderDocumentUri(treeUri: Uri): Uri {
        val documentId = DocumentsContract.getTreeDocumentId(treeUri)
        return DocumentsContract.buildDocumentUriUsingTree(treeUri, documentId)
    }
}
