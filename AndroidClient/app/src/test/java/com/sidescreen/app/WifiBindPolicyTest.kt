package com.sidescreen.app

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Upstream #122: bind to WiFi only when its route to the Mac is the most specific one. */
class WifiBindPolicyTest {
    @Test
    fun `Mac on the WiFi subnet and no VPN binds to WiFi`() {
        assertTrue(WifiBindPolicy.shouldBind(wifiPrefix = 24, vpnPrefix = null))
    }

    @Test
    fun `Mac off every WiFi subnet uses default routing`() {
        assertFalse(WifiBindPolicy.shouldBind(wifiPrefix = null, vpnPrefix = null))
        assertFalse(WifiBindPolicy.shouldBind(wifiPrefix = null, vpnPrefix = 10))
    }

    @Test
    fun `a more specific VPN route wins over the WiFi subnet`() {
        assertFalse(WifiBindPolicy.shouldBind(wifiPrefix = 24, vpnPrefix = 32))
    }

    @Test
    fun `full-tunnel VPN halves lose to the WiFi subnet`() {
        assertTrue(WifiBindPolicy.shouldBind(wifiPrefix = 24, vpnPrefix = 1))
    }

    @Test
    fun `a VPN advertising the same subnet leaves the LAN path`() {
        assertTrue(WifiBindPolicy.shouldBind(wifiPrefix = 24, vpnPrefix = 24))
    }
}
