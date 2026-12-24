package com.sidescreen.app

import org.junit.Assert.assertEquals
import org.junit.Test

class DecoderChoiceTest {
    private fun hw(
        name: String,
        maxRate: Float,
    ) = DecoderChoice.Candidate(name, isHardware = true) { it <= maxRate }

    private fun sw(
        name: String,
        maxRate: Float,
    ) = DecoderChoice.Candidate(name, isHardware = false) { it <= maxRate }

    private fun choice(
        name: String?,
        rate: Float,
    ) = DecoderChoice.Choice(name, rate)

    @Test
    fun `a panel still at 60 Hz does not slow the decoder down`() {
        val candidates = listOf(hw("fast", 240f), sw("soft", 30f))
        assertEquals(choice("fast", 144f), DecoderChoice.pick(candidates, requestedRate = 144f, panelRate = 60f))
    }

    @Test
    fun `the result is the same once the panel has switched`() {
        val candidates = listOf(hw("fast", 240f), sw("soft", 30f))
        assertEquals(choice("fast", 144f), DecoderChoice.pick(candidates, requestedRate = 144f, panelRate = 144f))
    }

    @Test
    fun `a 60 Hz panel keeps 60 Hz`() {
        val candidates = listOf(hw("first", 60f), hw("second", 240f))
        assertEquals(choice("first", 60f), DecoderChoice.pick(candidates, requestedRate = 60f, panelRate = 60f))
    }

    @Test
    fun `the requested rate never changes which decoder is used`() {
        // The later one could be meant for protected video only, or be software under a vendor name.
        val candidates = listOf(hw("regular", 60f), hw("other", 240f))
        assertEquals(choice("regular", 60f), DecoderChoice.pick(candidates, requestedRate = 144f, panelRate = 60f))
    }

    @Test
    fun `without support for the requested rate the panel rate decides`() {
        val candidates = listOf(hw("size only", 30f), hw("sixty", 60f), sw("soft", 240f))
        assertEquals(choice("sixty", 60f), DecoderChoice.pick(candidates, requestedRate = 144f, panelRate = 60f))
    }

    @Test
    fun `hardware too slow for either rate still beats software`() {
        val candidates = listOf(sw("soft", 240f), hw("size only", 30f))
        assertEquals(choice("size only", 60f), DecoderChoice.pick(candidates, requestedRate = 144f, panelRate = 60f))
    }

    @Test
    fun `software is used only without hardware, the one for the panel rate first`() {
        val candidates = listOf(sw("slow", 30f), sw("fast", 60f))
        assertEquals(choice("fast", 60f), DecoderChoice.pick(candidates, requestedRate = 144f, panelRate = 60f))
        assertEquals(choice("slow", 60f), DecoderChoice.pick(candidates.take(1), requestedRate = 144f, panelRate = 60f))
    }

    @Test
    fun `no decoder for the size leaves the choice to the system`() {
        assertEquals(choice(null, 60f), DecoderChoice.pick(emptyList(), requestedRate = 144f, panelRate = 60f))
    }
}
