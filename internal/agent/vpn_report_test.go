// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 Arturo (AutoHost)

package agent

import (
	"context"
	"errors"
	"slices"
	"testing"
)

func TestVPNReporter(t *testing.T) {
	var ip string
	var fail bool
	var sent []string
	r := &vpnReporter{
		detect: func() string { return ip },
		report: func(_ context.Context, v string) error {
			if fail {
				return errors.New("api down")
			}
			sent = append(sent, v)
			return nil
		},
	}
	steps := []struct {
		name string
		ip   string
		fail bool
		want []string
	}{
		{"no address at startup is not reported", "", false, nil},
		{"failed report", "100.64.0.5", true, nil},
		{"retried", "100.64.0.5", false, []string{"100.64.0.5"}},
		{"unchanged", "100.64.0.5", false, []string{"100.64.0.5"}},
		{"changed", "100.64.0.6", false, []string{"100.64.0.5", "100.64.0.6"}},
		{"disconnected", "", false, []string{"100.64.0.5", "100.64.0.6", ""}},
	}
	for _, s := range steps {
		ip, fail = s.ip, s.fail
		r.check(context.Background())
		if !slices.Equal(sent, s.want) {
			t.Fatalf("%s: sent %q, want %q", s.name, sent, s.want)
		}
	}
}
