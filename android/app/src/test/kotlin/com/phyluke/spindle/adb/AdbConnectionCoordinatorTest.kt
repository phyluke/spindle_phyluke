package com.phyluke.spindle.adb

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

class AdbConnectionCoordinatorTest {

    private class FakeManager

    private fun connectedCoordinator(): Pair<AdbConnectionCoordinator<FakeManager>, FakeManager> {
        val coordinator = AdbConnectionCoordinator<FakeManager>()
        val manager = FakeManager()

        assertTrue(coordinator.beginConnecting())
        assertNull(coordinator.publishConnected(manager))

        return coordinator to manager
    }

    @Test
    fun publishesConnectedManagerAndIncrementsGeneration() {
        val (coordinator, manager) = connectedCoordinator()

        val snapshot = coordinator.snapshot()

        assertEquals(AdbConnectionCoordinator.State.CONNECTED, snapshot.state)
        assertSame(manager, snapshot.manager)
        assertSame(manager, coordinator.currentManager())
        assertEquals(1L, snapshot.generation)
        assertEquals(0, snapshot.activeShellOperations)
        assertFalse(snapshot.activeProbe)
    }

    @Test
    fun shellOperationMustBeActiveBeforeProbeCanStart() {
        val (coordinator, manager) = connectedCoordinator()
        val generation = coordinator.snapshot().generation

        assertFalse(coordinator.beginProbe(manager, generation))
        assertTrue(coordinator.beginShellOperation(manager, generation))
        assertTrue(coordinator.beginProbe(manager, generation))
        assertTrue(coordinator.snapshot().activeProbe)
    }

    @Test
    fun duplicateProbeCannotStartForSameGeneration() {
        val (coordinator, manager) = connectedCoordinator()
        val generation = coordinator.snapshot().generation

        assertTrue(coordinator.beginShellOperation(manager, generation))
        assertTrue(coordinator.beginProbe(manager, generation))
        assertFalse(coordinator.beginProbe(manager, generation))
        assertTrue(coordinator.hasActiveProbe(generation))
    }

    @Test
    fun finishingProbeReleasesMarkerAndPreservesConnectedState() {
        val (coordinator, manager) = connectedCoordinator()
        val generation = coordinator.snapshot().generation

        assertTrue(coordinator.beginShellOperation(manager, generation))
        assertTrue(coordinator.beginProbe(manager, generation))

        assertTrue(coordinator.finishProbe(manager, generation))
        assertFalse(coordinator.hasActiveProbe(generation))
        assertFalse(coordinator.snapshot().activeProbe)
        assertEquals(AdbConnectionCoordinator.State.CONNECTED, coordinator.snapshot().state)
    }

    @Test
    fun oldGenerationCannotAffectNewConnection() {
        val (coordinator, oldManager) = connectedCoordinator()
        val oldGeneration = coordinator.snapshot().generation

        assertTrue(coordinator.beginShellOperation(oldManager, oldGeneration))
        assertTrue(coordinator.beginProbe(oldManager, oldGeneration))

        assertTrue(coordinator.beginConnecting())

        val newManager = FakeManager()
        assertSame(oldManager, coordinator.publishConnected(newManager))

        val newSnapshot = coordinator.snapshot()
        assertSame(newManager, newSnapshot.manager)
        assertEquals(oldGeneration + 1, newSnapshot.generation)

        assertFalse(coordinator.finishProbe(oldManager, oldGeneration))
        assertFalse(coordinator.markSuspectedFailure(oldManager, oldGeneration))
        assertSame(newManager, coordinator.currentManager())

        coordinator.finishShellOperation(oldGeneration)
    }

    @Test
    fun recoveryWaitsForActiveProbeAndShellOperation() {
        val (coordinator, manager) = connectedCoordinator()
        val generation = coordinator.snapshot().generation

        assertTrue(coordinator.beginShellOperation(manager, generation))
        assertTrue(coordinator.beginProbe(manager, generation))
        assertTrue(coordinator.markSuspectedFailure(manager, generation))

        assertFalse(coordinator.beginRecovery(manager, generation))

        assertFalse(coordinator.finishProbe(manager, generation))
        assertFalse(coordinator.beginRecovery(manager, generation))

        coordinator.finishShellOperation(generation)

        assertTrue(coordinator.beginRecovery(manager, generation))
        assertEquals(AdbConnectionCoordinator.State.RECOVERING, coordinator.snapshot().state)
    }

    @Test
    fun failedConnectionAttemptRestoresPreviousConnectedState() {
        val (coordinator, manager) = connectedCoordinator()

        assertTrue(coordinator.beginConnecting())
        assertEquals(AdbConnectionCoordinator.State.CONNECTING, coordinator.snapshot().state)

        coordinator.failConnecting()

        assertEquals(AdbConnectionCoordinator.State.CONNECTED, coordinator.snapshot().state)
        assertSame(manager, coordinator.currentManager())
    }

    @Test
    fun recoveryCanRestartAfterRecoveryFailure() {
        val (coordinator, manager) = connectedCoordinator()
        val generation = coordinator.snapshot().generation

        assertTrue(coordinator.markSuspectedFailure(manager, generation))
        assertTrue(coordinator.beginRecovery(manager, generation))
        assertTrue(coordinator.markRecoveryFailed(manager, generation))

        assertEquals(AdbConnectionCoordinator.State.RECOVERY_FAILED, coordinator.snapshot().state)
        assertTrue(coordinator.beginRecovery(manager, generation))
        assertEquals(AdbConnectionCoordinator.State.RECOVERING, coordinator.snapshot().state)
    }
}