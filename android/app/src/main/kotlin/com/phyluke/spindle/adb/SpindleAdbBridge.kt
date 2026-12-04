package com.phyluke.spindle.adb

import android.os.SystemClock
import android.util.Log
import android.content.Context
import android.os.Handler
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import io.github.muntashirakon.adb.AdbStream
import java.util.concurrent.CancellationException
import java.io.ByteArrayOutputStream
import java.io.DataInputStream
import java.io.InputStream
import java.io.InputStreamReader
import java.io.OutputStream
import java.nio.charset.StandardCharsets
import kotlin.math.min
import java.util.concurrent.Executor
import java.util.concurrent.Executors
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException
import java.util.concurrent.atomic.AtomicReference

class SpindleAdbBridge(private val context: Context) : EventChannel.StreamHandler {
private val keyExecutor = Executors.newSingleThreadExecutor()
private val netExecutor = Executors.newSingleThreadExecutor()
private val shellIoExecutor = Executors.newCachedThreadPool()
private val shellWriteExecutor = Executors.newSingleThreadExecutor()
private val healthExecutor = Executors.newSingleThreadScheduledExecutor()
private val healthTasks = ConcurrentHashMap<Long, ScheduledFuture<*>>()
private val probeFailureCounts = ConcurrentHashMap<Long, Int>()
private val recoveryRetryCounts = ConcurrentHashMap<Long, Int>()
private val recoveryTasks = ConcurrentHashMap<Long, ScheduledFuture<*>>()
private val connectionEndpoints = ConcurrentHashMap<Long, Triple<String, Int, String?>>()
private val mainHandler = Handler(context.mainLooper)
private val keyStore = AdbKeyStore(context)

private val connectionCoordinator = AdbConnectionCoordinator<AdbManager>()

private enum class CoreHealthAssessment {
    UNHEALTHY,
    INDICATORS_HEALTHY,
    UNKNOWN
}

private val activeShellOperation =
    AtomicReference<ShellCancellationToken<AdbStream>?>(null)
private val activeInteractiveShell = AtomicReference<InteractiveShellSession?>(null)
@Volatile private var shellEventSink: EventChannel.EventSink? = null

private class InteractiveShellSession(
    val stream: AdbStream,
    val output: OutputStream,
    val generation: Long,
    val shellV2: Boolean,
) {
    val closed = java.util.concurrent.atomic.AtomicBoolean(false)
    val writeLock = Any()
}

private class ShellV2OutputInputStream(
    input: InputStream,
    private val generation: Long,
) : InputStream() {
    private val source = DataInputStream(input)
    private var payload = ByteArray(0)
    private var payloadOffset = 0
    private var finished = false
    private var frameSequence = 0L

    override fun read(): Int {
        if (!ensurePayload()) return -1
        return payload[payloadOffset++].toInt() and 0xff
    }

    override fun read(buffer: ByteArray, offset: Int, length: Int): Int {
        if (length == 0) return 0
        if (!ensurePayload()) return -1
        val count = minOf(length, payload.size - payloadOffset)
        System.arraycopy(payload, payloadOffset, buffer, offset, count)
        payloadOffset += count
        return count
    }

    private fun ensurePayload(): Boolean {
        while (!finished && payloadOffset >= payload.size) {
            val id = source.read()
            if (id < 0) {
                Log.i(
                    "SPINDLE_ADB_SHELL_FRAME",
                    "STREAM_EOF generation=$generation afterFrame=$frameSequence"
                )
                finished = true
                return false
            }
            frameSequence += 1
            var headerBytesRead = 0
            val lengthBytes = ByteArray(4)
            while (headerBytesRead < lengthBytes.size) {
                val value = source.read()
                if (value < 0) {
                    throw java.io.EOFException(
                        "Truncated shell-v2 header generation=$generation " +
                            "frame=$frameSequence id=$id lengthBytesRead=$headerBytesRead"
                    )
                }
                lengthBytes[headerBytesRead++] = value.toByte()
            }
            val length = (lengthBytes[0].toInt() and 0xff) or
                ((lengthBytes[1].toInt() and 0xff) shl 8) or
                ((lengthBytes[2].toInt() and 0xff) shl 16) or
                ((lengthBytes[3].toInt() and 0xff) shl 24)
            Log.i(
                "SPINDLE_ADB_SHELL_FRAME",
                "FRAME_HEADER generation=$generation frame=$frameSequence id=$id length=$length"
            )
            if (length < 0 || length > 1_048_576) {
                throw java.io.IOException("Invalid ADB shell frame length: $length")
            }
            when (id) {
                1, 2 -> {
                    payload = ByteArray(length)
                    var payloadBytesRead = 0
                    while (payloadBytesRead < length) {
                        val count = source.read(payload, payloadBytesRead, length - payloadBytesRead)
                        if (count < 0) {
                            throw java.io.EOFException(
                                "Truncated shell-v2 payload generation=$generation " +
                                    "frame=$frameSequence id=$id expected=$length " +
                                    "received=$payloadBytesRead"
                            )
                        }
                        if (count == 0) continue
                        payloadBytesRead += count
                    }
                    payloadOffset = 0
                    Log.i(
                        "SPINDLE_ADB_SHELL_FRAME",
                        "FRAME_PAYLOAD_COMPLETE generation=$generation frame=$frameSequence " +
                            "id=$id length=$length"
                    )
                    if (payload.isNotEmpty()) return true
                }
                3 -> {
                    skipPayload(length)
                    Log.i(
                        "SPINDLE_ADB_SHELL_FRAME",
                        "FRAME_EXIT generation=$generation frame=$frameSequence length=$length"
                    )
                    finished = true
                }
                else -> {
                    skipPayload(length)
                    Log.i(
                        "SPINDLE_ADB_SHELL_FRAME",
                        "FRAME_SKIPPED generation=$generation frame=$frameSequence id=$id length=$length"
                    )
                }
            }
        }
        return !finished && payloadOffset < payload.size
    }

    private fun skipPayload(length: Int) {
        var remaining = length
        while (remaining > 0) {
            val skipped = source.skipBytes(remaining)
            if (skipped <= 0) {
                if (source.read() < 0) throw java.io.EOFException()
                remaining--
            } else {
                remaining -= skipped
            }
        }
    }
}

override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
    shellEventSink = events
}

override fun onCancel(arguments: Any?) {
    shellEventSink = null
    closeInteractiveShell()
}

fun handle(call: io.flutter.plugin.common.MethodCall, result: MethodChannel.Result) {
    when (call.method) {
        "ensureKey" -> runAsync(result, keyExecutor) {
            keyStore.ensureKey()
            keyStatePayload()
        }
        "useDeviceKey" -> runAsync(result, keyExecutor) {
            keyStore.useDeviceKey()
            keyStatePayload()
        }
        "generateKey" -> runAsync(result, keyExecutor) {
            keyStore.generate()
            keyStatePayload()
        }
        "importKey" -> {
            val pem = call.argument<String>("pem")?.trim().orEmpty()
            val name = call.argument<String>("name")?.trim()
            if (pem.isEmpty()) {
                result.error("bad_arguments", "Private key PEM is required.", null)
                return
            }
            runAsync(result, keyExecutor) {
                val imported = keyStore.importPrivateKeyPem(pem, name)
                keyStatePayload(imported.keyRef)
            }
        }
        "generateStoredKey" -> {
            val name = call.argument<String>("name")?.trim()
            runAsync(result, keyExecutor) {
                val generated = keyStore.generateStoredKey(name)
                keyStatePayload(generated.keyRef)
            }
        }
        "keyInfoFor" -> {
            val keyRef = call.argument<String>("keyRef")?.trim().orEmpty()
            if (keyRef.isEmpty()) {
                result.error("bad_arguments", "Key reference is required.", null)
                return
            }
            runAsync(result, keyExecutor) { keyStatePayload(keyRef) }
        }
        "selectImportedKey" -> {
            val id = call.argument<String>("id")?.trim().orEmpty()
            if (id.isEmpty()) {
                result.error("bad_arguments", "Key id is required.", null)
                return
            }
            runAsync(result, keyExecutor) {
                if (!keyStore.selectImportedKey(id)) {
                    throw IllegalArgumentException("Imported key not found.")
                }
                keyStatePayload()
            }
        }
        "renameImportedKey" -> {
            val id = call.argument<String>("id")?.trim().orEmpty()
            val keyRef = call.argument<String>("keyRef")?.trim()
                ?: "${AdbKeyStore.SOURCE_IMPORTED}:$id"
            val name = call.argument<String>("name")?.trim().orEmpty()
            if (id.isEmpty() || name.isEmpty()) {
                result.error("bad_arguments", "Key id and name are required.", null)
                return
            }
            runAsync(result, keyExecutor) {
                if (!keyStore.renameImportedKey(id, name)) {
                    throw IllegalArgumentException("Imported key not found.")
                }
                keyStatePayload(keyRef)
            }
        }
        "deleteImportedKey" -> {
            val id = call.argument<String>("id")?.trim().orEmpty()
            val keyRef = call.argument<String>("keyRef")?.trim()
                ?: "${AdbKeyStore.SOURCE_IMPORTED}:$id"
            if (id.isEmpty()) {
                result.error("bad_arguments", "Key id is required.", null)
                return
            }
            runAsync(result, keyExecutor) {
                keyStore.deleteImportedKey(id)
                val existingRef = runCatching { keyStore.fingerprint(keyRef); keyRef }
                    .getOrDefault(AdbKeyStore.SOURCE_DEVICE)
                keyStatePayload(existingRef)
            }
        }
        "publicKey" -> runAsync(result, keyExecutor) {
            val keyRef = call.argument<String>("keyRef")?.trim()
            if (keyRef == null) keyStore.ensureKey()
            keyStore.publicKeyAdbFormat("spindle@phyLuke", keyRef)
        }
        "privateKeyPem" -> runAsync(result, keyExecutor) {
            val keyRef = call.argument<String>("keyRef")?.trim()
            keyStore.privateKeyPem(keyRef)
        }
        "connect" -> {
            val host = call.argument<String>("host")?.trim().orEmpty()
            val port = call.argument<Int>("port") ?: 5555
            val keyRef = call.argument<String>("keyRef")?.trim()
            if (host.isEmpty()) {
                result.error("bad_arguments", "Host is required.", null)
                return
            }
            runAsync(result, netExecutor) {
                connectInternal(host, port, keyRef)
                mapOf(
                    "connected" to true,
                    "host" to host,
                    "port" to port,
                )
            }
        }
        "connectWithAuth" -> {
            val host = call.argument<String>("host")?.trim().orEmpty()
            val port = call.argument<Int>("port") ?: 5555
            val keyRef = call.argument<String>("keyRef")?.trim()
            if (host.isEmpty()) {
                result.error("bad_arguments", "Host is required.", null)
                return
            }
            runAsync(result, netExecutor) {
                lastHost = host
                lastPort = port
                lastKeyRef = keyRef
                val manager = AdbManager(keyStore, keyRef)
                val connected = manager.connectWithAuth(host, port)
                if (!connected) {
                    throw IllegalStateException("ADB connection failed: authorization required. Check target device for authorization popup.")
                }
                // Publish the connected manager
                val transitionStarted = connectionCoordinator.beginConnecting()
                if (!transitionStarted) {
                    throw IllegalStateException("ADB connection transition rejected.")
                }
                try {
                    val previousGeneration = connectionCoordinator.snapshot().generation
                    val previous = connectionCoordinator.publishConnected(manager)
                    val connectedGeneration = connectionCoordinator.snapshot().generation
                    connectionEndpoints[connectedGeneration] = Triple(host, port, keyRef)

                    startHealthMonitoring(manager, connectedGeneration)

                    if (previous != null && previous !== manager) {
                        stopHealthMonitoring(previousGeneration)
                        cancelRecovery(previousGeneration)
                        connectionEndpoints.remove(previousGeneration)
                        runCatching { previous.close() }
                    }
                } finally {
                    connectionCoordinator.failConnecting()
                }
                mapOf(
                    "connected" to true,
                    "host" to host,
                    "port" to port,
                )
            }
        }
        "testConnection" -> {
            val host = call.argument<String>("host")?.trim().orEmpty()
            val port = call.argument<Int>("port") ?: 5555
            val keyRef = call.argument<String>("keyRef")?.trim() ?: AdbKeyStore.SOURCE_DEVICE
            if (host.isEmpty()) {
                result.error("bad_arguments", "Host is required.", null)
                return
            }
            runAsync(result, netExecutor) {
                connectInternal(host, port, keyRef)
                val model = runShellInternal("getprop ro.product.model").trim()
                mapOf(
                    "connected" to true,
                    "host" to host,
                    "port" to port,
                    "fingerprint" to keyStore.fingerprint(keyRef),
                    "model" to model,
                )
            }
        }
        "shell" -> {
            val command = call.argument<String>("command")?.trim().orEmpty()
            if (command.isEmpty()) {
                result.error("bad_arguments", "Command is required.", null)
                return
            }
            val cancellation = ShellCancellationToken<AdbStream>(
                abandonStream = { it.abandon() },
                closeStream = { it.close() }
            )
            if (!activeShellOperation.compareAndSet(null, cancellation)) {
                result.error("shell_busy", "An interactive shell command is already running.", null)
                return
            }
            runAsync(result, netExecutor) {
                try {
                    runShellInternal(command, cancellation)
                } finally {
                    activeShellOperation.compareAndSet(cancellation, null)
                }
            }
        }
        "cancelShell" -> {
            activeShellOperation.get()?.cancel()
            result.success(true)
        }
        "openInteractiveShell" -> runAsync(result, netExecutor) {
            openInteractiveShell()
            true
        }
        "writeInteractiveShell" -> {
            val text = call.argument<String>("text").orEmpty()
            val session = activeInteractiveShell.get()
            if (session == null || session.closed.get()) {
                result.error("shell_not_open", "The interactive ADB shell is not open.", null)
                return
            }
            shellWriteExecutor.execute {
                try {
                    synchronized(session.writeLock) {
                        if (session.closed.get() || activeInteractiveShell.get() !== session) {
                            throw IllegalStateException("The interactive ADB shell is closed.")
                        }
                        val bytes = text.toByteArray(StandardCharsets.UTF_8)
                        if (session.shellV2) {
                            writeShellFrame(session, 0, bytes)
                        } else {
                            session.output.write(bytes)
                            session.output.flush()
                        }
                    }
                    mainHandler.post { result.success(true) }
                } catch (error: Throwable) {
                    mainHandler.post {
                        result.error("shell_write_failed", error.message, null)
                    }
                }
            }
        }
        "resizeInteractiveShell" -> {
            val columns = call.argument<Int>("columns") ?: 80
            val rows = call.argument<Int>("rows") ?: 24
            val pixelWidth = call.argument<Int>("pixelWidth") ?: 0
            val pixelHeight = call.argument<Int>("pixelHeight") ?: 0
            val session = activeInteractiveShell.get()
            if (session == null || session.closed.get()) {
                result.success(false)
                return
            }
            shellWriteExecutor.execute {
                try {
                    if (session.shellV2) {
                        val size = "${rows}x${columns},${pixelWidth}x${pixelHeight}\u0000"
                            .toByteArray(StandardCharsets.US_ASCII)
                        synchronized(session.writeLock) {
                            if (session.closed.get() || activeInteractiveShell.get() !== session) {
                                throw IllegalStateException("The interactive ADB shell is closed.")
                            }
                            writeShellFrame(session, 5, size)
                        }
                    }
                    mainHandler.post { result.success(true) }
                } catch (error: Throwable) {
                    mainHandler.post {
                        result.error("shell_resize_failed", error.message, null)
                    }
                }
            }
        }
        "closeInteractiveShell" -> {
            closeInteractiveShell()
            result.success(true)
        }
        "startScrcpy" -> {
            val host = call.argument<String>("host")?.trim().orEmpty()
            val port = call.argument<Int>("port") ?: 5555
            val keyRef = call.argument<String>("keyRef")?.trim() ?: AdbKeyStore.SOURCE_DEVICE
            val maxSize = call.argument<Int>("maxSize") ?: 1024
            val bitRate = call.argument<Int>("bitRate") ?: 2_500_000
            val maxFps = call.argument<Int>("maxFps") ?: 60
            val screenOff = call.argument<Boolean>("screenOff") ?: false
            if (host.isEmpty()) {
                result.error("bad_arguments", "Host is required.", null)
                return
            }
            runAsync(result, netExecutor) {
                closeInteractiveShell()
                // Release the standalone connection and its health monitor before scrcpy handoff.
                val previousGeneration = connectionCoordinator.snapshot().generation
                val previousManager = connectionCoordinator.removeCurrentManager()
                stopHealthMonitoring(previousGeneration)
                cancelRecovery(previousGeneration)
            connectionEndpoints.remove(previousGeneration)
                runCatching { previousManager?.close() }
                val intent = ScrcpyStreamActivity.createIntent(
                    context = context,
                    host = host,
                    port = port,
                    maxSize = maxSize,
                    bitRate = bitRate,
                    maxFps = maxFps,
                    screenOff = screenOff,
                    keyRef = keyRef,
                )
                mainHandler.post {
                    context.startActivity(intent)
                }
                true
            }
        }
        "disconnect" -> runAsync(result, netExecutor) {
            closeInteractiveShell()
            val previousGeneration = connectionCoordinator.snapshot().generation
            val previousManager = connectionCoordinator.removeCurrentManager()
            stopHealthMonitoring(previousGeneration)
            cancelRecovery(previousGeneration)
            connectionEndpoints.remove(previousGeneration)
            previousManager?.close()
            true
        }
        else -> result.notImplemented()
    }
}

private fun connectInternal(
    host: String,
    port: Int,
    keyRef: String? = null,
    recoveryManager: AdbManager? = null,
    recoveryGeneration: Long? = null
) {
    closeInteractiveShell()
    val tag = "SPINDLE_ADB_DIAG"
    val startedAt = SystemClock.elapsedRealtime()

    fun logStage(stage: String) {
        val elapsed = SystemClock.elapsedRealtime() - startedAt
        Log.i(tag, "$stage | host=$host port=$port elapsed=${elapsed}ms")
    }

    fun logError(stage: String, error: Throwable) {
        val elapsed = SystemClock.elapsedRealtime() - startedAt
        Log.e(
            tag,
            "$stage | host=$host port=$port elapsed=${elapsed}ms " +
                "error=${error.javaClass.name}: ${error.message}",
            error
        )
    }
    fun logConnectionState(stage: String, target: AdbManager) {
        val diagnostics = target.getConnectionDiagnostics()
        Log.i(
            tag,
            "$stage | managerConnected=${target.isConnected} " +
                "socketConnected=${diagnostics?.socketConnected} " +
                "handshakeEstablished=${diagnostics?.handshakeEstablished} " +
                "readerThreadAlive=${diagnostics?.readerThreadAlive} " +
                "connectionException=${diagnostics?.connectionException}"
        )
    }

    lastHost = host
    lastPort = port
    lastKeyRef = keyRef

    val transitionStarted = when {
        recoveryManager != null && recoveryGeneration != null ->
            connectionCoordinator.beginRecoveryConnection(
                recoveryManager,
                recoveryGeneration
            )

        recoveryManager == null && recoveryGeneration == null ->
            connectionCoordinator.beginConnecting()

        else -> false
    }

    if (!transitionStarted) {
        throw IllegalStateException(
            "ADB connection transition rejected: state or recovery identity changed."
        )
    }

    var published = false
    var managerToClose: AdbManager? = null

    try {
        try {
            if (keyRef == null) keyStore.ensureKey()
            logStage("KEY_READY")
        } catch (error: Throwable) {
            logError("KEY_FAILED", error)
            throw error
        }

        val nextManager = try {
            AdbManager(keyStore, keyRef).also {
                logStage("MANAGER_CREATED")
            }
        } catch (error: Throwable) {
            logError("MANAGER_CREATION_FAILED", error)
            throw error
        }
        managerToClose = nextManager

        val connected = try {
            logStage("CONNECT_CALL_STARTED")

            nextManager.setTimeout(60, TimeUnit.SECONDS)
            val result = nextManager.connect(host, port)

            logStage("CONNECT_CALL_RETURNED connected=$result")
            logConnectionState("CONNECT_STATE", nextManager)

            result
        } catch (error: Throwable) {
            logError("CONNECT_CALL_FAILED", error)

            logConnectionState("CONNECT_FAILURE_STATE", nextManager)

            val detail = error.message
                ?.takeIf { it.isNotBlank() }
                ?: error.javaClass.simpleName

            throw IllegalStateException(
                "ADB connect failed for ${host}:${port}: $detail",
                error
            )
        }

        if (!connected) {
            logStage("CONNECT_CALL_RETURNED_FALSE")

            logConnectionState("CONNECT_REJECTED_STATE", nextManager)

            throw IllegalStateException(
                "ADB handshake rejected or timed out for ${host}:${port}"
            )
        }

        val previousGeneration = connectionCoordinator.snapshot().generation
        val previous = connectionCoordinator.publishConnected(nextManager)
        published = true

        val connectedGeneration = connectionCoordinator.snapshot().generation
        connectionEndpoints[connectedGeneration] = Triple(host, port, keyRef)

        startHealthMonitoring(nextManager, connectedGeneration)

        logStage("CONNECTION_ESTABLISHED")

        if (previous != null && previous !== nextManager) {
            stopHealthMonitoring(previousGeneration)
            cancelRecovery(previousGeneration)
            connectionEndpoints.remove(previousGeneration)
            runCatching { previous.close() }
        }
    } finally {
        if (!published) {
            runCatching { managerToClose?.close() }
            connectionCoordinator.failConnecting()
        }
    }

}

@Volatile
private var lastHost: String? = null

@Volatile
private var lastPort: Int = 5555
@Volatile private var lastKeyRef: String? = null

private fun readShellStream(
    active: AdbManager,
    command: String,
    cancellation: ShellCancellationToken<AdbStream>? = null,
): String {
    val tag = "SPINDLE_ADB_SHELL_DIAG"
    val startedAt = SystemClock.elapsedRealtime()
    val commandLabel = command.take(100)

    fun logStage(stage: String, detail: String = "") {
        val elapsed = SystemClock.elapsedRealtime() - startedAt
        Log.i(tag, "$stage | command=$commandLabel elapsed=${elapsed}ms $detail")
    }

    fun logError(stage: String, error: Throwable) {
        val elapsed = SystemClock.elapsedRealtime() - startedAt
        Log.e(
            tag,
            "$stage | command=$commandLabel elapsed=${elapsed}ms " +
                "error=${error.javaClass.name}: ${error.message}",
            error
        )
    }

    fun logConnectionState(stage: String, target: AdbManager) {
        val diagnostics = target.getConnectionDiagnostics()
        logStage(
            stage,
            "managerConnected=${target.isConnected} " +
                "socketConnected=${diagnostics?.socketConnected} " +
                "handshakeEstablished=${diagnostics?.handshakeEstablished} " +
                "readerThreadAlive=${diagnostics?.readerThreadAlive} " +
                "connectionException=${diagnostics?.connectionException}"
        )
    }

    if (cancellation?.isCancelled() == true) {
        throw CancellationException("Shell command cancelled before stream opening.")
    }

    logStage("STREAM_OPEN_STARTED")

    val stream = try {
        active.openStream("shell:$command", 5, TimeUnit.SECONDS).also {
            logStage("STREAM_OPEN_SUCCEEDED")
        }
    } catch (error: Throwable) {
        if (cancellation?.isCancelled() == true) {
            logStage("STREAM_OPEN_CANCELLED")
            throw CancellationException("Shell command cancelled while opening its stream.")
        }
        logError("STREAM_OPEN_FAILED", error)
        logConnectionState("STREAM_OPEN_FAILURE_STATE", active)

        val detail = error.message?.takeIf { it.isNotBlank() } ?: error.javaClass.simpleName
        throw IllegalStateException("ADB shell stream open failed: $detail", error)
    }

    if (cancellation != null && !cancellation.attachStream(stream)) {
        logStage("STREAM_CANCELLED_AFTER_OPEN")
        throw CancellationException("Shell command cancelled.")
    }

    // Overall command timeout: 30 seconds default
    val overallTimeoutNanos = TimeUnit.SECONDS.toNanos(30)
    val overallDeadlineNanos = System.nanoTime() + overallTimeoutNanos
    val output = ByteArrayOutputStream()
    val buffer = ByteArray(4096)

    try {
        if (cancellation?.isCancelled() == true) {
            logStage("STREAM_CANCELLED_BEFORE_READ")
            throw CancellationException("Shell command cancelled.")
        }

        logStage("STREAM_READ_STARTED")

        val inputStream = stream.openInputStream()
        // Read with overall timeout - recalculate remaining time for each read
        while (true) {
            if (cancellation?.isCancelled() == true) {
                logStage("STREAM_READ_CANCELLED")
                throw CancellationException("Shell command cancelled.")
            }

            // Check overall timeout
            val remainingNanos = overallDeadlineNanos - System.nanoTime()
            if (remainingNanos <= 0) {
                logStage("STREAM_READ_OVERALL_TIMEOUT", "outputChars=${output.size()}")
                throw TimeoutException("Shell command timed out after 30 seconds")
            }

            // Read with remaining overall timeout (capped at 5s per read)
            val readTimeoutNanos = min(remainingNanos, TimeUnit.SECONDS.toNanos(5))
            val count = stream.read(buffer, 0, buffer.size, readTimeoutNanos, TimeUnit.NANOSECONDS)

            if (count < 0) {
                // EOF - stream closed by remote (command completed)
                break
            }
            if (count == 0) {
                // No data available yet, continue
                continue
            }

            output.write(buffer, 0, count)
        }

        val result = output.toString(StandardCharsets.UTF_8.name())

        if (cancellation?.isCancelled() == true) {
            logStage("STREAM_READ_CANCELLED")
            throw CancellationException("Shell command cancelled.")
        }

        logStage("STREAM_READ_COMPLETED", "outputChars=${result.length}")
        return result
    } catch (error: Throwable) {
        if (cancellation?.isCancelled() == true) {
            logStage("STREAM_READ_CANCELLED")
            throw CancellationException("Shell command cancelled.")
        }
        if (error is CancellationException) throw error
        if (error is TimeoutException) {
            // Overall timeout - return partial output
            val partial = output.toString(StandardCharsets.UTF_8.name())
            logStage("STREAM_READ_OVERALL_TIMEOUT", "outputChars=${partial.length}")
            return partial
        }

        logError("STREAM_READ_FAILED", error)
        logConnectionState("STREAM_READ_FAILURE_STATE", active)

        val detail = error.message?.takeIf { it.isNotBlank() } ?: error.javaClass.simpleName
        throw IllegalStateException("ADB shell stream read failed: $detail", error)
    } finally {
        if (cancellation == null) {
            runCatching { stream.close() }
        } else {
            cancellation.finishStream(stream)
        }
        logStage("STREAM_CLEANUP_COMPLETED")
    }
}

private fun openInteractiveShell() {
    closeInteractiveShell()
    val snapshot = connectionCoordinator.snapshot()
    val manager = snapshot.manager
        ?.takeIf { snapshot.state == AdbConnectionCoordinator.State.CONNECTED }
        ?: throw IllegalStateException("Not connected to an ADB target.")

    if (!connectionCoordinator.beginShellOperation(manager, snapshot.generation)) {
        throw IllegalStateException("ADB connection changed before the shell could start.")
    }

    var operationActive = true
    try {
        val opened = try {
            manager.openStream("shell,v2,TERM=xterm-256color,pty:", 5, TimeUnit.SECONDS) to true
        } catch (_: Throwable) {
            manager.openStream("shell:", 5, TimeUnit.SECONDS) to false
        }
        val stream = opened.first
        val session = InteractiveShellSession(
            stream = stream,
            output = stream.openOutputStream(),
            generation = snapshot.generation,
            shellV2 = opened.second,
        )
        if (!activeInteractiveShell.compareAndSet(null, session)) {
            session.closed.set(true)
            runCatching { stream.close() }
            throw IllegalStateException("An interactive ADB shell is already open.")
        }
        // The coordinator protects stream creation; the persistent shell must not block recovery.
        connectionCoordinator.finishShellOperation(snapshot.generation)
        operationActive = false
        Log.i(
            "SPINDLE_ADB_INTERACTIVE_SHELL",
            "OPEN_SUCCEEDED generation=${session.generation} shellV2=${session.shellV2}"
        )
        shellIoExecutor.execute { readInteractiveShell(session) }
    } finally {
        if (operationActive) {
            connectionCoordinator.finishShellOperation(snapshot.generation)
        }
    }
}

private fun readInteractiveShell(session: InteractiveShellSession) {
    var failure: Throwable? = null
    try {
        val input = session.stream.openInputStream()
        val framedInput = if (session.shellV2) {
            ShellV2OutputInputStream(input, session.generation)
        } else input
        val reader = InputStreamReader(framedInput, StandardCharsets.UTF_8)
        val buffer = CharArray(4096)
        while (!session.closed.get()) {
            val count = reader.read(buffer)
            if (count < 0) {
                Log.i(
                    "SPINDLE_ADB_INTERACTIVE_SHELL",
                    "READ_EOF generation=${session.generation} shellV2=${session.shellV2}"
                )
                break
            }
            if (count == 0) continue
            val text = String(buffer, 0, count)
            mainHandler.post {
                if (activeInteractiveShell.get() === session) {
                    shellEventSink?.success(text)
                }
            }
        }
    } catch (error: Throwable) {
        if (!session.closed.get()) {
            failure = error
            Log.e(
                "SPINDLE_ADB_INTERACTIVE_SHELL",
                "READ_FAILED generation=${session.generation} shellV2=${session.shellV2}",
                error
            )
        }
    } finally {
        finishInteractiveShell(session, failure)
    }
}

private fun writeShellFrame(session: InteractiveShellSession, id: Int, payload: ByteArray) {
    var offset = 0
    if (payload.isEmpty()) {
        session.output.write(byteArrayOf(id.toByte(), 0, 0, 0, 0))
    } else {
        while (offset < payload.size) {
            val count = minOf(64 * 1024, payload.size - offset)
            val frame = ByteArray(5 + count)
            frame[0] = id.toByte()
            frame[1] = count.toByte()
            frame[2] = (count ushr 8).toByte()
            frame[3] = (count ushr 16).toByte()
            frame[4] = (count ushr 24).toByte()
            System.arraycopy(payload, offset, frame, 5, count)
            session.output.write(frame)
            offset += count
        }
    }
    session.output.flush()
}

private fun closeInteractiveShell() {
    val session = activeInteractiveShell.getAndSet(null) ?: return
    session.closed.set(true)
    runCatching { session.stream.close() }
}

private fun finishInteractiveShell(session: InteractiveShellSession, failure: Throwable?) {
    if (!activeInteractiveShell.compareAndSet(session, null)) return
    session.closed.set(true)
    runCatching { session.stream.close() }
    mainHandler.post {
        val sink = shellEventSink ?: return@post
        if (failure != null) {
            sink.error("shell_stream_failed", failure.message, null)
        } else {
            sink.success(null)
        }
    }
}

private fun runShellInternal(
    command: String,
    cancellation: ShellCancellationToken<AdbStream>? = null,
): String {
    if (cancellation?.isCancelled() == true) {
        throw CancellationException("Shell command cancelled.")
    }

    var snapshot = connectionCoordinator.snapshot()
    if (snapshot.state == AdbConnectionCoordinator.State.DISCONNECTED) {
        val host = lastHost
        if (!host.isNullOrBlank()) {
            connectInternal(host, lastPort, lastKeyRef)
            snapshot = connectionCoordinator.snapshot()
        }
    }

    if (cancellation?.isCancelled() == true) {
        throw CancellationException("Shell command cancelled.")
    }

    val current = snapshot.manager
        ?.takeIf { snapshot.state == AdbConnectionCoordinator.State.CONNECTED }
        ?: throw IllegalStateException("Not connected to an ADB target.")

    if (!connectionCoordinator.beginShellOperation(current, snapshot.generation)) {
        throw IllegalStateException("ADB connection changed before shell operation could start.")
    }

    return try {
        readShellStream(current, command, cancellation)
    } finally {
        connectionCoordinator.finishShellOperation(snapshot.generation)
    }
}
private fun startHealthMonitoring(manager: AdbManager, generation: Long) {
    synchronized(healthTasks) {
        if (healthTasks.containsKey(generation)) return

        val task = healthExecutor.scheduleWithFixedDelay(
            { runHealthProbe(manager, generation) },
            2,
            2,
            TimeUnit.SECONDS
        )

        healthTasks[generation] = task
    }
}

private fun cancelRecovery(generation: Long) {
    recoveryTasks.remove(generation)?.cancel(false)
    recoveryRetryCounts.remove(generation)
}
private fun stopHealthMonitoring(generation: Long) {
    synchronized(healthTasks) {
        healthTasks.remove(generation)?.cancel(false)

        if (!connectionCoordinator.hasActiveProbe(generation)) {
            probeFailureCounts.remove(generation)
        }
    }
}
private fun assessCoreHealth(
    diagnostics: AdbManager.ConnectionDiagnostics?
): CoreHealthAssessment {
    if (diagnostics == null) return CoreHealthAssessment.UNKNOWN

    return if (
        !diagnostics.socketConnected ||
        !diagnostics.handshakeEstablished ||
        !diagnostics.readerThreadAlive ||
        diagnostics.connectionException != null
    ) {
        CoreHealthAssessment.UNHEALTHY
    } else {
        CoreHealthAssessment.INDICATORS_HEALTHY
    }
}

private fun runHealthProbe(manager: AdbManager, generation: Long) {
    if (!connectionCoordinator.beginProbe(manager, generation)) return

    var shouldMarkSuspected = false

    try {
        if (performHealthProbe(manager)) {
            probeFailureCounts.remove(generation)
            Log.i("SPINDLE_ADB_HEALTH", "Probe succeeded for generation=$generation")
            return
        }

        val failures = (probeFailureCounts[generation] ?: 0) + 1
        probeFailureCounts[generation] = failures

        Log.w(
            "SPINDLE_ADB_HEALTH",
            "Probe failed: generation=$generation consecutiveFailures=$failures"
        )

        if (failures >= 3) {
            Log.w("SPINDLE_ADB_HEALTH", "Running final bounded verification for generation=$generation")

            if (performHealthProbe(manager)) {
                probeFailureCounts.remove(generation)
                Log.i("SPINDLE_ADB_HEALTH", "Final verification succeeded for generation=$generation")
            } else {
                shouldMarkSuspected = true
            }
        }
    } catch (error: Throwable) {
        Log.e("SPINDLE_ADB_HEALTH", "Health probe failed unexpectedly for generation=$generation", error)
    } finally {
        val isCurrent = connectionCoordinator.finishProbe(manager, generation)
        val snapshot = connectionCoordinator.snapshot()

        if (
            isCurrent &&
            shouldMarkSuspected &&
            snapshot.generation == generation
        ) {
            val diagnostics = manager.getConnectionDiagnostics()
            val assessment = assessCoreHealth(diagnostics)

            Log.e(
                "SPINDLE_ADB_HEALTH",
                "Connection health assessment=$assessment generation=$generation " +
                    "socketConnected=${diagnostics?.socketConnected} " +
                    "handshakeEstablished=${diagnostics?.handshakeEstablished} " +
                    "readerThreadAlive=${diagnostics?.readerThreadAlive} " +
                    "connectionException=${diagnostics?.connectionException}"
            )

            if (
                assessment == CoreHealthAssessment.UNHEALTHY &&
                connectionCoordinator.markSuspectedFailure(manager, generation)
            ) {
                stopHealthMonitoring(generation)
                Log.e(
                    "SPINDLE_ADB_HEALTH",
                    "Core connection marked suspected for generation=$generation"
                )

                val recoveryEndpoint = connectionEndpoints[generation]
                if (recoveryEndpoint != null) {
                    scheduleRecoveryAttempt(
                        manager,
                        generation,
                        recoveryEndpoint.first,
                        recoveryEndpoint.second,
                        recoveryEndpoint.third,
                    )
                } else {
                    Log.e(
                        "SPINDLE_ADB_HEALTH",
                        "Recovery cannot start: no previous ADB host is available."
                    )
                }
            } else {
                probeFailureCounts.remove(generation)
                Log.w(
                    "SPINDLE_ADB_HEALTH",
                    "Probe failed but core connection is not confirmed unhealthy; preserving it."
                )
            }
        } else if (
            !isCurrent ||
            snapshot.generation != generation
        ) {
            probeFailureCounts.remove(generation)
        }
    }
}

private fun scheduleRecoveryAttempt(
    manager: AdbManager,
    generation: Long,
    host: String,
    port: Int,
    keyRef: String?,
    retryIndex: Int = 0
) {
    val delays = longArrayOf(1, 2, 4)
    if (retryIndex !in 0..3) return

    val delaySeconds = if (retryIndex == 0) 0L else delays[retryIndex - 1]

    synchronized(recoveryTasks) {
        val task = healthExecutor.schedule({
            // Ensure the scheduled Future is registered before this task proceeds.
            synchronized(recoveryTasks) { }

            netExecutor.execute {
                val snapshot = connectionCoordinator.snapshot()
                if (
                    snapshot.manager !== manager ||
                    snapshot.generation != generation
                ) {
                    recoveryRetryCounts.remove(generation)
                    recoveryTasks.remove(generation)
                    return@execute
                }

                if (!connectionCoordinator.beginRecovery(manager, generation)) {
                    recoveryRetryCounts.remove(generation)
                    recoveryTasks.remove(generation)
                    Log.w(
                        "SPINDLE_ADB_HEALTH",
                        "Recovery attempt rejected by coordinator for generation=$generation"
                    )
                    return@execute
                }

                try {
                    Log.w(
                        "SPINDLE_ADB_HEALTH",
                        "Starting recovery attempt ${retryIndex + 1}/4 " +
                            "for generation=$generation"
                    )

                    connectInternal(
                        host,
                        port,
                        keyRef = keyRef,
                        recoveryManager = manager,
                        recoveryGeneration = generation
                    )

                    recoveryRetryCounts.remove(generation)
                    recoveryTasks.remove(generation)
                    Log.i(
                        "SPINDLE_ADB_HEALTH",
                        "Recovery succeeded; replacement connection published."
                    )
                } catch (error: Throwable) {
                    val recoveryMarked =
                        connectionCoordinator.markRecoveryFailed(manager, generation)

                    Log.e(
                        "SPINDLE_ADB_HEALTH",
                        "Recovery attempt ${retryIndex + 1}/4 failed " +
                            "for generation=$generation",
                        error
                    )

                    if (!recoveryMarked) {
                        recoveryRetryCounts.remove(generation)
                        recoveryTasks.remove(generation)
                        Log.w(
                            "SPINDLE_ADB_HEALTH",
                            "Retry stopped because this recovery generation is no longer eligible."
                        )
                        return@execute
                    }

                    if (retryIndex < 3) {
                        recoveryRetryCounts[generation] = retryIndex + 1
                        scheduleRecoveryAttempt(
                            manager,
                            generation,
                            host,
                            port,
                            keyRef,
                            retryIndex + 1
                        )
                    } else {
                        recoveryRetryCounts.remove(generation)
                        recoveryTasks.remove(generation)
                        Log.e(
                            "SPINDLE_ADB_HEALTH",
                            "Recovery retries exhausted for generation=$generation"
                        )
                    }
                }
            }
        }, delaySeconds, TimeUnit.SECONDS)

        recoveryTasks.put(generation, task)?.cancel(false)
    }
}
private fun performHealthProbe(manager: AdbManager): Boolean {
    var stream: AdbStream? = null

    return try {
        val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(5)
        val remainingForOpen = deadline - System.nanoTime()
        if (remainingForOpen <= 0) return false

        stream = manager.openStream(
            "shell:echo SPINDLE_PROBE_OK",
            remainingForOpen,
            TimeUnit.NANOSECONDS
        )

        val expected = "SPINDLE_PROBE_OK"
        val response = ByteArrayOutputStream()
        val buffer = ByteArray(128)

        while (response.size() < 256) {
            val remainingNanos = deadline - System.nanoTime()
            if (remainingNanos <= 0) break

            val count = stream.read(
                buffer,
                0,
                buffer.size,
                remainingNanos,
                TimeUnit.NANOSECONDS
            )

            if (count < 0) break
            if (count == 0) continue

            response.write(buffer, 0, count)

            if (String(response.toByteArray(), Charsets.UTF_8).contains(expected)) {
                return true
            }
        }

        false
    } catch (error: Throwable) {
        Log.w("SPINDLE_ADB_HEALTH", "Probe stream failed: ${error.message}")
        false
    } finally {
        runCatching { stream?.abandon() }
    }
}
private fun keyStatePayload(keyRef: String? = null): Map<String, Any> {
    if (keyRef == null) keyStore.ensureKey()
    val imported = keyStore.listImportedKeys().map { it.toMap() }
    val selectedKeyRef = keyRef ?: when (keyStore.activeSource()) {
        AdbKeyStore.SOURCE_IMPORTED ->
            "${AdbKeyStore.SOURCE_IMPORTED}:${keyStore.selectedImportedId().orEmpty()}"
        AdbKeyStore.SOURCE_GENERATED -> AdbKeyStore.SOURCE_GENERATED
        else -> AdbKeyStore.SOURCE_DEVICE
    }
    val source = keyRef?.let(keyStore::sourceForKeyRef) ?: keyStore.activeSource()
    val fingerprint = if (keyRef == null) keyStore.fingerprint() else keyStore.fingerprint(keyRef)
    val selectedImportedId = if (source == AdbKeyStore.SOURCE_IMPORTED) {
        keyRef?.substringAfter(':') ?: keyStore.selectedImportedId().orEmpty()
    } else {
        ""
    }
    return mapOf(
        "hasKey" to true,
        "fingerprint" to fingerprint,
        "source" to source,
        "selectedImportedId" to selectedImportedId,
        "selectedKeyRef" to selectedKeyRef,
        "importedKeys" to imported,
    )
}

private fun <T> runAsync(
    result: MethodChannel.Result,
    executor: Executor,
    block: () -> T,
) {
    executor.execute {
        try {
            val value = block()
            mainHandler.post { result.success(value) }
        } catch (err: Throwable) {
            mainHandler.post {
                if (err is CancellationException) {
                    result.error(
                        "adb_cancelled",
                        err.message ?: "Shell command cancelled.",
                        null,
                    )
                } else {
                    result.error("adb_error", err.message ?: err.toString(), null)
                }
            }
        }
    }
}
}
