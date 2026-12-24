package com.sidescreen.app

/** Picks the decoder and the rate it is set up for, which decides how fast it runs. */
object DecoderChoice {
    /** A decoder that supports the stream's size. */
    class Candidate(
        val name: String,
        val isHardware: Boolean,
        val supportsRate: (Float) -> Boolean,
    )

    /** [name] is null when no decoder supports the size. */
    data class Choice(
        val name: String?,
        val rate: Float,
    )

    /**
     * [requestedRate] is what the app asked the panel for, [panelRate] what it runs at right now.
     * The panel is often still switching when the decoder is created, and a decoder set up for the
     * old rate stays slow for the whole session. So the decoder is set up for the requested rate if
     * it supports that at this size. The panel's rate still decides which decoder is used: hardware
     * that supports it, any hardware, then software.
     */
    fun pick(
        candidates: List<Candidate>,
        requestedRate: Float,
        panelRate: Float,
    ): Choice {
        val (hardware, software) = candidates.partition { it.isHardware }
        val chosen =
            hardware.firstOrNull { it.supportsRate(panelRate) }
                ?: hardware.firstOrNull()
                ?: software.firstOrNull { it.supportsRate(panelRate) }
                ?: software.firstOrNull()
        val rate = if (chosen?.supportsRate?.invoke(requestedRate) == true) requestedRate else panelRate
        return Choice(chosen?.name, rate)
    }
}
