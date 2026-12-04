package com.phyluke.spindle.adb

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.CountDownLatch
import java.util.concurrent.atomic.AtomicInteger

class ShellCancellationTokenTest {

    private class FakeStream {
        val abandonCount = AtomicInteger(0)
        val closeCount = AtomicInteger(0)
    }

    private fun newToken() = ShellCancellationToken<FakeStream>(
        abandonStream = { it.abandonCount.incrementAndGet() },
        closeStream = { it.closeCount.incrementAndGet() }
    )

    @Test
    fun normalCompletionClosesStreamExactlyOnce() {
        val token = newToken()
        val stream = FakeStream()

        assertTrue(token.attachStream(stream))

        token.finishStream(stream)
        token.finishStream(stream)

        assertEquals(1, stream.closeCount.get())
        assertEquals(0, stream.abandonCount.get())
        assertFalse(token.isCancelled())
    }

    @Test
    fun cancellationAbandonsStreamExactlyOnce() {
        val token = newToken()
        val stream = FakeStream()

        assertTrue(token.attachStream(stream))

        token.cancel()
        token.cancel()
        token.finishStream(stream)

        assertEquals(1, stream.abandonCount.get())
        assertEquals(0, stream.closeCount.get())
        assertTrue(token.isCancelled())
    }

    @Test
    fun streamAttachedAfterCancellationIsAbandoned() {
        val token = newToken()
        val stream = FakeStream()

        token.cancel()

        assertFalse(token.attachStream(stream))

        assertEquals(1, stream.abandonCount.get())
        assertEquals(0, stream.closeCount.get())
    }

    @Test
    fun duplicateStreamIsRejectedAndAbandoned() {
        val token = newToken()
        val first = FakeStream()
        val second = FakeStream()

        assertTrue(token.attachStream(first))
        assertFalse(token.attachStream(second))

        token.finishStream(first)

        assertEquals(1, first.closeCount.get())
        assertEquals(0, first.abandonCount.get())
        assertEquals(0, second.closeCount.get())
        assertEquals(1, second.abandonCount.get())
    }

    @Test
    fun cancellationAndCompletionRaceCleansUpExactlyOnce() {
        val token = newToken()
        val stream = FakeStream()
        val start = CountDownLatch(1)

        assertTrue(token.attachStream(stream))

        val cancelThread = Thread {
            start.await()
            token.cancel()
        }

        val finishThread = Thread {
            start.await()
            token.finishStream(stream)
        }

        cancelThread.start()
        finishThread.start()
        start.countDown()

        cancelThread.join()
        finishThread.join()

        assertEquals(
            1,
            stream.abandonCount.get() + stream.closeCount.get()
        )
        assertTrue(stream.abandonCount.get() <= 1)
        assertTrue(stream.closeCount.get() <= 1)
    }
}