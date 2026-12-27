// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 Arturo (AutoHost)

package sysinfo

import (
	"net"
	"net/netip"
)

// tailscaleInterface is the interface tailscaled creates on Linux, also with a Headscale server.
const tailscaleInterface = "tailscale0"

var tailscaleRange = netip.MustParsePrefix("100.64.0.0/10")

// TailscaleIP returns the node's Tailscale IPv4 address, or "" when it is not connected. It reads the
// interface instead of running the tailscale CLI, which may not be reachable from the service.
func TailscaleIP() string {
	iface, err := net.InterfaceByName(tailscaleInterface)
	if err != nil {
		return ""
	}
	addrs, err := iface.Addrs()
	if err != nil {
		return ""
	}
	return tailscaleIPv4(addrs)
}

func tailscaleIPv4(addrs []net.Addr) string {
	for _, a := range addrs {
		if p, err := netip.ParsePrefix(a.String()); err == nil && tailscaleRange.Contains(p.Addr()) {
			return p.Addr().String()
		}
	}
	return ""
}
