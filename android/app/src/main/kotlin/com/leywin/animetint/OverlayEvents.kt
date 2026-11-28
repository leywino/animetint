package com.leywin.animetint

import java.util.concurrent.CopyOnWriteArraySet

/**
 * In-process bridge between the native overlay state and the Flutter UI.
 *
 * `MainActivity` exposes these events on the `com.leywin.animetint/events`
 * EventChannel, so HomeScreen reflects a toggle performed from the Quick
 * Settings tile immediately instead of polling every two seconds.
 */
object OverlayEvents {
    fun interface Listener {
        fun onOverlayStateChanged(active: Boolean)
    }

    private val listeners = CopyOnWriteArraySet<Listener>()

    fun add(listener: Listener) {
        listeners.add(listener)
    }

    fun remove(listener: Listener) {
        listeners.remove(listener)
    }

    /** Emits the *observed* state; never the state that was merely requested. */
    fun notifyStateChanged(active: Boolean) {
        for (listener in listeners) {
            try {
                listener.onOverlayStateChanged(active)
            } catch (_: Exception) {
                // A dead Flutter sink must not break the other listeners.
            }
        }
    }
}
