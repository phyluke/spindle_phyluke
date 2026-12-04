package com.phyluke.spindle.adb

internal class AdbConnectionCoordinator<TManager : Any> {

    enum class State {
        DISCONNECTED,
        CONNECTING,
        CONNECTED,
        SUSPECTED_FAILURE,
        RECOVERING,
        RECOVERY_FAILED
    }

    data class Snapshot<TManager : Any>(
        val state: State,
        val manager: TManager?,
        val generation: Long,
        val activeShellOperations: Int,
        val activeProbe: Boolean
    )

    private var currentManager: TManager? = null
    private var currentState = State.DISCONNECTED
    private var connectionGeneration = 0L
    private var stateBeforeConnecting: State? = null
    private val activeShellOperationsByGeneration = mutableMapOf<Long, Int>()
    private val activeProbeGenerations = mutableSetOf<Long>()

    @Synchronized
    fun snapshot(): Snapshot<TManager> {
        return Snapshot(
            currentState,
            currentManager,
            connectionGeneration,
            activeShellOperationsByGeneration[connectionGeneration] ?: 0,
            connectionGeneration in activeProbeGenerations
        )
    }

    @Synchronized
    fun currentManager(): TManager? {
        return when (currentState) {
            State.CONNECTED, State.SUSPECTED_FAILURE -> currentManager
            else -> null
        }
    }

    @Synchronized
    fun beginShellOperation(
        expectedManager: TManager,
        expectedGeneration: Long
    ): Boolean {
        if (currentManager !== expectedManager ||
            connectionGeneration != expectedGeneration ||
            currentState != State.CONNECTED
        ) {
            return false
        }

        activeShellOperationsByGeneration[expectedGeneration] =
            (activeShellOperationsByGeneration[expectedGeneration] ?: 0) + 1
        return true
    }

    @Synchronized
    fun finishShellOperation(expectedGeneration: Long) {
        val activeCount = activeShellOperationsByGeneration[expectedGeneration] ?: 0

        check(activeCount > 0) {
            "No active shell operation to finish for generation $expectedGeneration."
        }

        if (activeCount == 1) {
            activeShellOperationsByGeneration.remove(expectedGeneration)
        } else {
            activeShellOperationsByGeneration[expectedGeneration] = activeCount - 1
        }
    }

    @Synchronized
    fun beginProbe(
        expectedManager: TManager,
        expectedGeneration: Long
    ): Boolean {
        if (currentManager !== expectedManager ||
            connectionGeneration != expectedGeneration ||
            currentState != State.CONNECTED
        ) {
            return false
        }

        return activeProbeGenerations.add(expectedGeneration)
    }

    @Synchronized
    fun finishProbe(
        expectedManager: TManager,
        expectedGeneration: Long
    ): Boolean {
        val wasActive = activeProbeGenerations.remove(expectedGeneration)

        return wasActive &&
            currentManager === expectedManager &&
            connectionGeneration == expectedGeneration &&
            currentState == State.CONNECTED
    }

    @Synchronized
    fun hasActiveProbe(expectedGeneration: Long): Boolean {
        return expectedGeneration in activeProbeGenerations
    }

    @Synchronized
    fun beginConnecting(): Boolean {
        if (currentState == State.CONNECTING ||
            currentState == State.RECOVERING
        ) {
            return false
        }

        stateBeforeConnecting = currentState
        currentState = State.CONNECTING
        return true
    }

    @Synchronized
    fun beginRecoveryConnection(
        expectedManager: TManager,
        expectedGeneration: Long
    ): Boolean {
        if (currentManager !== expectedManager ||
            connectionGeneration != expectedGeneration ||
            currentState != State.RECOVERING ||
            (activeShellOperationsByGeneration[expectedGeneration] ?: 0) != 0 ||
            expectedGeneration in activeProbeGenerations
        ) {
            return false
        }

        stateBeforeConnecting = State.RECOVERING
        currentState = State.CONNECTING
        return true
    }

    @Synchronized
    fun failConnecting() {
        if (currentState != State.CONNECTING) return

        currentState = stateBeforeConnecting
            ?: if (currentManager != null) State.CONNECTED else State.DISCONNECTED
        stateBeforeConnecting = null
    }

    @Synchronized
    fun publishConnected(nextManager: TManager): TManager? {
        check(currentState == State.CONNECTING) {
            "Cannot publish an ADB connection unless the coordinator is CONNECTING."
        }

        val previous = currentManager
        currentManager = nextManager
        stateBeforeConnecting = null
        connectionGeneration++
        currentState = State.CONNECTED
        return previous
    }

    @Synchronized
    fun markSuspectedFailure(
        expectedManager: TManager,
        expectedGeneration: Long
    ): Boolean {
        if (currentManager !== expectedManager ||
            connectionGeneration != expectedGeneration ||
            currentState != State.CONNECTED
        ) {
            return false
        }

        currentState = State.SUSPECTED_FAILURE
        return true
    }

    @Synchronized
    fun beginRecovery(
        expectedManager: TManager,
        expectedGeneration: Long
    ): Boolean {
        if (currentManager !== expectedManager ||
            connectionGeneration != expectedGeneration ||
            (currentState != State.SUSPECTED_FAILURE &&
                currentState != State.RECOVERY_FAILED) ||
            (activeShellOperationsByGeneration[expectedGeneration] ?: 0) != 0 ||
            expectedGeneration in activeProbeGenerations
        ) {
            return false
        }

        currentState = State.RECOVERING
        return true
    }

    @Synchronized
    fun markRecoveryFailed(
        expectedManager: TManager,
        expectedGeneration: Long
    ): Boolean {
        if (currentManager !== expectedManager ||
            connectionGeneration != expectedGeneration ||
            currentState != State.RECOVERING
        ) {
            return false
        }

        currentState = State.RECOVERY_FAILED
        return true
    }

    @Synchronized
    fun removeCurrentManager(): TManager? {
        val previous = currentManager
        currentManager = null
        stateBeforeConnecting = null
        connectionGeneration++
        currentState = State.DISCONNECTED
        return previous
    }

    @Synchronized
    fun removeManager(expectedManager: TManager): Boolean {
        if (currentManager !== expectedManager) {
            return false
        }

        currentManager = null
        stateBeforeConnecting = null
        connectionGeneration++
        currentState = State.DISCONNECTED
        return true
    }
}