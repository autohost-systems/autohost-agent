// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 Arturo (AutoHost)

package agent

import (
	"context"
	"log"
	"time"

	"autohost-agent/pkg/sysinfo"
)

const vpnCheckInterval = time.Minute

// vpnReporter tells the API the node's Tailscale address, so a node that joined a tailnet without
// `autohost vpn connect` can use the features that connect nodes to each other.
type vpnReporter struct {
	detect func() string
	report func(ctx context.Context, ip string) error
	last   string // Last address the API accepted from this process.
}

func (a *Agent) vpnReportLoop(ctx context.Context) {
	r := &vpnReporter{detect: sysinfo.TailscaleIP, report: a.apiClient.ReportVPNAddress}
	ticker := time.NewTicker(vpnCheckInterval)
	defer ticker.Stop()
	for {
		r.check(ctx)
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
		}
	}
}

// check reports the address when it changed; a failed report is retried on the next check. No address is
// only reported after one was: at startup the API may hold one set by other means (another VPN).
func (r *vpnReporter) check(ctx context.Context) {
	ip := r.detect()
	if ip == r.last {
		return
	}
	if err := r.report(ctx, ip); err != nil {
		log.Printf("⚠️  could not report the VPN address to the API: %v", err)
		return
	}
	log.Printf("VPN address reported to the API: %q", ip)
	r.last = ip
}
