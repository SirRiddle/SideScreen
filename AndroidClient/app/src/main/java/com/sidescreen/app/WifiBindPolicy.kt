package com.sidescreen.app

/**
 * Whether the wireless socket should be bound to the WiFi network (upstream #122).
 *
 * Inputs are the longest prefix among each network's non-default routes that match
 * the Mac's address, or null when none matches. Like the kernel, the most specific
 * route wins: a VPN route for one host inside the WiFi subnet (192.168.1.20/32 vs
 * 192.168.1.0/24) means the Mac is reached through the VPN. A tie goes to the LAN,
 * e.g. a VPN that also advertises the home subnet the tablet is on, so the stream
 * takes the direct path. Full-tunnel VPN routes (0.0.0.0/1, 128.0.0.0/1) lose to
 * the WiFi subnet, as the Mac on the local network expects.
 */
object WifiBindPolicy {
    fun shouldBind(
        wifiPrefix: Int?,
        vpnPrefix: Int?,
    ): Boolean = wifiPrefix != null && (vpnPrefix == null || wifiPrefix >= vpnPrefix)
}
