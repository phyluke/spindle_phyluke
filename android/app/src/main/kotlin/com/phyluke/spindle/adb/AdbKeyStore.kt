package com.phyluke.spindle.adb

import android.content.Context
import android.content.SharedPreferences
import android.util.Base64
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.math.BigInteger
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.security.KeyFactory
import java.security.KeyPair
import java.security.KeyPairGenerator
import java.security.MessageDigest
import java.security.interfaces.RSAPrivateCrtKey
import java.security.interfaces.RSAPublicKey
import java.security.spec.PKCS8EncodedKeySpec
import java.security.spec.RSAPublicKeySpec
import java.util.UUID

class AdbKeyStore(private val context: Context) {

    private val activeKeyFile = File(context.filesDir, "adbkey")
    private val deviceKeyFile = File(context.filesDir, "device_adbkey")
    private val generatedKeyFile = File(context.filesDir, "generated_adbkey")
    private val importedDir = File(context.filesDir, "imported_keys").apply { mkdirs() }
    private val importedIndexFile = File(importedDir, "index.json")
    private val prefs = migratePreferences(context)

    data class ImportedKeySummary(
        val id: String,
        val name: String,
        val fingerprint: String,
        val source: String = "imported",
    ) {
        fun toMap(): Map<String, Any> = mapOf(
            "id" to id,
            "name" to name,
            "fingerprint" to fingerprint,
            "source" to source,
        )

        val keyRef: String get() = "$source:$id"
    }

    fun hasKey(): Boolean = activeKeyFile.isFile || deviceKeyFile.isFile

    /** Ensures permanent device key exists once; activates it if no key is active yet. */
    fun ensureKey() {
        ensureDeviceKeyExists()
        if (!activeKeyFile.isFile) {
            copyPem(deviceKeyFile, activeKeyFile)
            prefs.edit().putString(PREF_SOURCE, SOURCE_DEVICE).remove(PREF_SELECTED_IMPORTED).apply()
        }
    }

    /** Switches active key to the permanent app-owned device key without overwriting it. */
    fun useDeviceKey() {
        ensureDeviceKeyExists()
        copyPem(deviceKeyFile, activeKeyFile)
        prefs.edit().putString(PREF_SOURCE, SOURCE_DEVICE).remove(PREF_SELECTED_IMPORTED).apply()
    }

    /** Generates a machine-selectable key with a stable id; it does not change the app-wide key. */
    fun generateStoredKey(name: String? = null): ImportedKeySummary {
        ensureDeviceKeyExists()
        val pem = generateRsaPem()
        val fp = fingerprintOfPem(pem)
        val id = UUID.randomUUID().toString()
        val cleanName = name?.trim().orEmpty().ifEmpty { "Generated (${fp.take(8)})" }
        File(importedDir, "$id.pem").writeText(pem)
        val entries = readImportedEntries()
        entries.put(
            JSONObject()
                .put("id", id)
                .put("name", cleanName)
                .put("fingerprint", fp)
                .put("source", SOURCE_GENERATED)
        )
        writeImportedEntries(entries)
        return ImportedKeySummary(id, cleanName, fp, SOURCE_GENERATED)
    }

    /** Generates a fresh app-wide key for legacy key-management callers. */
    fun generate() {
        ensureDeviceKeyExists()
        val pem = generateRsaPem()
        generatedKeyFile.writeText(pem)
        activeKeyFile.writeText(pem)
        prefs.edit().putString(PREF_SOURCE, SOURCE_GENERATED).remove(PREF_SELECTED_IMPORTED).apply()
    }

    /** Saves a named imported key without changing another machine's active key. */
    @Synchronized
    fun importPrivateKeyPem(pem: String, name: String? = null): ImportedKeySummary {
        ensureDeviceKeyExists()
        val normalizedPem = validateAndNormalizePem(pem)
        val identity = publicKeyIdentityOfPem(normalizedPem)
        val duplicatesSavedKey = listImportedKeys().any { entry ->
            val keyFile = File(importedDir, "${entry.id}.pem")
            keyFile.isFile && runCatching {
                publicKeyIdentityOfPem(keyFile.readText()) == identity
            }.getOrDefault(false)
        }
        val duplicatesExistingKey = listOf(deviceKeyFile, generatedKeyFile, activeKeyFile)
            .filter { it.isFile }
            .any { keyFile ->
                runCatching { publicKeyIdentityOfPem(keyFile.readText()) == identity }
                    .getOrDefault(false)
            }
        require(!duplicatesSavedKey && !duplicatesExistingKey) { "Key already exists" }

        val fp = fingerprintOfPem(normalizedPem)
        val id = UUID.randomUUID().toString()
        val cleanName = (name ?: "").trim().ifEmpty { "Imported (${fp.take(8)})" }
        val keyFile = File(importedDir, "$id.pem")
        keyFile.writeText(normalizedPem)

        val entries = readImportedEntries()
        entries.put(
            JSONObject()
                .put("id", id)
                .put("name", cleanName)
                .put("fingerprint", fp)
                .put("source", SOURCE_IMPORTED)
        )
        writeImportedEntries(entries)

        return ImportedKeySummary(
            id = id,
            name = cleanName,
            fingerprint = fp,
            source = SOURCE_IMPORTED,
        )
    }

    /** Selects a previously saved imported key by id and copies it into the active key slot. */
    fun selectImportedKey(id: String): Boolean {
        val cleanId = id.trim()
        if (cleanId.isEmpty()) return false
        val keyFile = File(importedDir, "$cleanId.pem")
        if (!keyFile.isFile) return false
        val normalized = validateAndNormalizePem(keyFile.readText())
        activeKeyFile.writeText(normalized)
        prefs.edit()
            .putString(PREF_SOURCE, SOURCE_IMPORTED)
            .putString(PREF_SELECTED_IMPORTED, cleanId)
            .apply()
        return true
    }

    /** Renames a saved imported key without changing its material or active selection. */
    fun renameImportedKey(id: String, name: String): Boolean {
        val cleanId = id.trim()
        val cleanName = name.trim()
        if (cleanId.isEmpty() || cleanName.isEmpty()) return false
        val entries = readImportedEntries()
        for (i in 0 until entries.length()) {
            val obj = entries.optJSONObject(i) ?: continue
            if (obj.optString("id") == cleanId) {
                obj.put("name", cleanName)
                writeImportedEntries(entries)
                return true
            }
        }
        return false
    }

    /** Deletes a saved imported key; if it was active, falls back to the permanent device key. */
    fun deleteImportedKey(id: String): Boolean {
        val cleanId = id.trim()
        if (cleanId.isEmpty()) return false
        val entries = readImportedEntries()
        val remaining = mutableListOf<JSONObject>()
        var removed = false
        for (i in 0 until entries.length()) {
            val obj = entries.optJSONObject(i) ?: continue
            if (obj.optString("id") == cleanId) {
                removed = true
            } else {
                remaining.add(obj)
            }
        }
        val keyFile = File(importedDir, "$cleanId.pem")
        if (keyFile.exists()) {
            keyFile.delete()
            removed = true
        }
        if (removed) {
            writeImportedEntries(JSONArray(remaining))
            val selectedId = prefs.getString(PREF_SELECTED_IMPORTED, null)
            if (selectedId == cleanId) {
                useDeviceKey()
            }
        }
        return removed
    }

    fun listImportedKeys(): List<ImportedKeySummary> {
        val entries = readImportedEntries()
        val out = mutableListOf<ImportedKeySummary>()
        for (i in 0 until entries.length()) {
            val obj = entries.optJSONObject(i) ?: continue
            val id = obj.optString("id").trim()
            if (id.isEmpty() || !File(importedDir, "$id.pem").isFile) continue
            val name = obj.optString("name").trim().ifEmpty { "Imported key" }
            val fp = obj.optString("fingerprint").trim()
            val source = obj.optString("source").trim().ifEmpty { SOURCE_IMPORTED }
            out.add(ImportedKeySummary(id = id, name = name, fingerprint = fp, source = source))
        }
        return out
    }

    fun activeSource(): String = prefs.getString(PREF_SOURCE, SOURCE_DEVICE) ?: SOURCE_DEVICE

    fun selectedImportedId(): String? = prefs.getString(PREF_SELECTED_IMPORTED, null)

    fun loadKeyPair(keyRef: String? = null): KeyPair {
        val pem = if (keyRef == null) {
            ensureKey()
            activeKeyFile.readText()
        } else {
            val selectedFile = fileForKeyRef(keyRef)
                ?: throw IllegalArgumentException("ADB key '$keyRef' is no longer available.")
            validateAndNormalizePem(selectedFile.readText())
        }
        val der = pemToDer(pem)
        val priv = KeyFactory.getInstance("RSA").generatePrivate(PKCS8EncodedKeySpec(der)) as RSAPrivateCrtKey
        val pub = KeyFactory.getInstance("RSA").generatePublic(RSAPublicKeySpec(priv.modulus, priv.publicExponent))
        return KeyPair(pub, priv)
    }

    fun privateKeyPem(keyRef: String? = null): String {
        if (keyRef == null) {
            ensureKey()
            return activeKeyFile.readText()
        }
        val selectedFile = fileForKeyRef(keyRef)
            ?: throw IllegalArgumentException("ADB key '$keyRef' is no longer available.")
        return validateAndNormalizePem(selectedFile.readText())
    }

    fun publicKeyAdbFormat(
        comment: String = "scrcpy-client@android",
        keyRef: String? = null,
    ): String {
        val pub = loadKeyPair(keyRef).public as RSAPublicKey
        val b64 = Base64.encodeToString(encodeAdbPublicKey(pub), Base64.NO_WRAP)
        return "$b64 $comment\n"
    }

    fun fingerprint(keyRef: String? = null): String {
        val pub = loadKeyPair(keyRef).public as RSAPublicKey
        return fingerprintFromPublic(pub)
    }

    fun sourceForKeyRef(keyRef: String): String =
        if (keyRef == SOURCE_DEVICE) SOURCE_DEVICE else keyRef.substringBefore(':')

    private fun fileForKeyRef(keyRef: String): File? {
        if (keyRef == SOURCE_DEVICE) {
            ensureDeviceKeyExists()
            return deviceKeyFile
        }
        val source = keyRef.substringBefore(':')
        val id = keyRef.substringAfter(':', "").trim()
        if (id.isEmpty() || source !in setOf(SOURCE_IMPORTED, SOURCE_GENERATED)) return null
        val entry = listImportedKeys().firstOrNull { it.id == id && it.source == source }
            ?: return null
        return File(importedDir, "${entry.id}.pem").takeIf { it.isFile }
    }

    private fun ensureDeviceKeyExists() {
        if (!deviceKeyFile.isFile) {
            deviceKeyFile.writeText(generateRsaPem())
        }
    }

    private fun copyPem(src: File, dst: File) {
        dst.writeText(validateAndNormalizePem(src.readText()))
    }

    private fun generateRsaPem(): String {
        val kp = KeyPairGenerator.getInstance("RSA").apply { initialize(2048) }.generateKeyPair()
        val b64 = Base64.encodeToString(kp.private.encoded, Base64.NO_WRAP).chunked(64).joinToString("\n")
        return "-----BEGIN PRIVATE KEY-----\n$b64\n-----END PRIVATE KEY-----\n"
    }

    private fun validateAndNormalizePem(pem: String): String {
        require(!pem.contains("BEGIN RSA PRIVATE KEY")) {
            "Legacy PKCS#1 key format is not supported. Convert with: openssl pkcs8 -topk8 -nocrypt -in adbkey -out adbkey_pkcs8"
        }
        val der = pemToDer(pem)
        val key = KeyFactory.getInstance("RSA").generatePrivate(PKCS8EncodedKeySpec(der))
        require(key is RSAPrivateCrtKey) { "Not an RSA private key" }
        require(key.modulus.bitLength() in 2040..2048) { "ADB requires a 2048-bit RSA key" }
        val b64 = Base64.encodeToString(der, Base64.NO_WRAP).chunked(64).joinToString("\n")
        return "-----BEGIN PRIVATE KEY-----\n$b64\n-----END PRIVATE KEY-----\n"
    }

    private fun fingerprintOfPem(pem: String): String {
        val der = pemToDer(pem)
        val priv = KeyFactory.getInstance("RSA").generatePrivate(PKCS8EncodedKeySpec(der)) as RSAPrivateCrtKey
        val pub = KeyFactory.getInstance("RSA").generatePublic(RSAPublicKeySpec(priv.modulus, priv.publicExponent)) as RSAPublicKey
        return fingerprintFromPublic(pub)
    }

    private fun publicKeyIdentityOfPem(pem: String): String {
        val der = pemToDer(pem)
        val priv = KeyFactory.getInstance("RSA").generatePrivate(PKCS8EncodedKeySpec(der)) as RSAPrivateCrtKey
        val pub = KeyFactory.getInstance("RSA")
            .generatePublic(RSAPublicKeySpec(priv.modulus, priv.publicExponent))
        val digest = MessageDigest.getInstance("SHA-256").digest(pub.encoded)
        return Base64.encodeToString(digest, Base64.NO_WRAP)
    }

    private fun fingerprintFromPublic(pub: RSAPublicKey): String {
        val md = MessageDigest.getInstance("SHA-256").digest(pub.modulus.toByteArray())
        return md.take(8).joinToString(":") { "%02x".format(it) }
    }

    private fun readImportedEntries(): JSONArray {
        if (!importedIndexFile.isFile) return JSONArray()
        return runCatching { JSONArray(importedIndexFile.readText()) }.getOrElse { JSONArray() }
    }

    private fun writeImportedEntries(arr: JSONArray) {
        importedIndexFile.writeText(arr.toString(2))
    }

    private fun pemToDer(pem: String): ByteArray {
        val body = pem.lines().filter { it.isNotBlank() && !it.startsWith("-----") }.joinToString("")
        return Base64.decode(body, Base64.DEFAULT)
    }

    companion object {
        private const val KEY_BYTES = 256
        private val TWO_32 = BigInteger.ONE.shiftLeft(32)
        const val SOURCE_DEVICE = "device"
        const val SOURCE_GENERATED = "generated"
        const val SOURCE_IMPORTED = "imported"
        private const val PREF_SOURCE = "active_source"
        private const val PREF_SELECTED_IMPORTED = "selected_imported_id"

        private fun migratePreferences(context: Context): SharedPreferences {
            val legacy = context.getSharedPreferences(
                "nexus_adb_keystore",
                Context.MODE_PRIVATE
            )
            val current = context.getSharedPreferences(
                "spindle_adb_keystore",
                Context.MODE_PRIVATE
            )

            val editor = current.edit()
            var changed = false

            if (!current.contains(PREF_SOURCE) && legacy.contains(PREF_SOURCE)) {
                editor.putString(PREF_SOURCE, legacy.getString(PREF_SOURCE, SOURCE_DEVICE))
                changed = true
            }

            if (!current.contains(PREF_SELECTED_IMPORTED) &&
                legacy.contains(PREF_SELECTED_IMPORTED)
            ) {
                editor.putString(
                    PREF_SELECTED_IMPORTED,
                    legacy.getString(PREF_SELECTED_IMPORTED, null)
                )
                changed = true
            }

            return if (!changed || editor.commit()) current else legacy
        }
        fun encodeAdbPublicKey(pub: RSAPublicKey): ByteArray {
            val n = pub.modulus
            val n0inv = n.mod(TWO_32).modInverse(TWO_32).negate().mod(TWO_32).toLong().toInt()
            val rr = BigInteger.ONE.shiftLeft(KEY_BYTES * 8 * 2).mod(n)
            return ByteBuffer.allocate(4 + 4 + KEY_BYTES + KEY_BYTES + 4)
                .order(ByteOrder.LITTLE_ENDIAN)
                .putInt(KEY_BYTES / 4)
                .putInt(n0inv)
                .put(toLittleEndian(n))
                .put(toLittleEndian(rr))
                .putInt(pub.publicExponent.toInt())
                .array()
        }

        private fun toLittleEndian(v: BigInteger): ByteArray {
            val be = v.toByteArray().let { if (it.size > KEY_BYTES) it.copyOfRange(it.size - KEY_BYTES, it.size) else it }
            val out = ByteArray(KEY_BYTES)
            for (i in be.indices) out[i] = be[be.size - 1 - i]
            return out
        }
    }
}
