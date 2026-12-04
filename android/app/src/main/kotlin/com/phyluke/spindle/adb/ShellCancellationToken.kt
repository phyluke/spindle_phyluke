package com.phyluke.spindle.adb

internal class ShellCancellationToken<T : Any>(
    private val abandonStream: (T) -> Unit,
    private val closeStream: (T) -> Unit
) {
    private enum class State {
        ACTIVE,
        CANCELLED,
        FINISHING,
        FINISHED
    }

    private val lock = Any()
    private var state = State.ACTIVE
    private var stream: T? = null

    fun isCancelled(): Boolean = synchronized(lock) {
        state == State.CANCELLED
    }

    fun cancel() {
        val activeStream = synchronized(lock) {
            if (state != State.ACTIVE) {
                null
            } else {
                state = State.CANCELLED
                stream.also { stream = null }
            }
        }

        activeStream?.let { runCatching { abandonStream(it) } }
    }

    fun attachStream(value: T): Boolean {
        val accepted = synchronized(lock) {
            if (state != State.ACTIVE || stream != null) {
                false
            } else {
                stream = value
                true
            }
        }

        if (!accepted) {
            runCatching { abandonStream(value) }
        }

        return accepted
    }

    fun finishStream(value: T) {
        val shouldClose = synchronized(lock) {
            if (stream !== value || state != State.ACTIVE) {
                null
            } else {
                stream = null
                state = State.FINISHING
                true
            }
        }

        if (shouldClose == true) {
            runCatching { closeStream(value) }

            synchronized(lock) {
                if (state == State.FINISHING) {
                    state = State.FINISHED
                }
            }
        }
    }
}