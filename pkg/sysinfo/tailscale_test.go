// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 Arturo (AutoHost)

package sysinfo

import (
	"net"
	"testing"
)

func TestTailscaleIPv4(t *testing.T) {
	addr := func(cidr string) net.Addr {
		ip, n, err := net.ParseCIDR(cidr)
		if err != nil {
			t.Fatal(err)
		}
		return &net.IPNet{IP: ip, Mask: n.Mask}
	}
	if got := tailscaleIPv4([]net.Addr{addr("fe80::1/64"), addr("fd7a:115c:a1e0::5/128"), addr("100.101.2.3/32")}); got != "100.101.2.3" {
		t.Errorf("got %q, want 100.101.2.3", got)
	}
	if got := tailscaleIPv4([]net.Addr{addr("192.168.1.10/24")}); got != "" {
		t.Errorf("got %q for an address outside the Tailscale range", got)
	}
}
