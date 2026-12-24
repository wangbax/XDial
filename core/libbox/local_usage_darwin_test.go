//go:build darwin && !ios

package libbox

import (
	"context"
	"encoding/json"
	"strings"
	"sync"
	"testing"

	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing/common/buf"
	M "github.com/sagernet/sing/common/metadata"
	N "github.com/sagernet/sing/common/network"
)

type usagePackets struct{ N.PacketConn }

func (usagePackets) ReadPacket(b *buf.Buffer) (M.Socksaddr, error) {
	b.Write([]byte("upload"))
	return M.Socksaddr{}, nil
}
func (usagePackets) WritePacket(b *buf.Buffer, _ M.Socksaddr) error { return nil }

func TestLocalUsagePacketAndFlow(t *testing.T) {
	ctx := context.Background()
	l := newLocalEngine()
	vpn := &routingProbeTestOutbound{tag: "vpn"}
	meta := adapter.InboundContext{XDialOriginalDestinationDomain: "Host.Example.", Domain: "fallback.example"}
	c := l.traffic.RoutedPacketConnection(ctx, usagePackets{}, meta, nil, vpn)
	b := buf.New()
	defer b.Release()
	if _, err := c.ReadPacket(b); err != nil {
		t.Fatal(err)
	}
	b.Write([]byte("more"))
	if err := c.WritePacket(b, M.Socksaddr{}); err != nil {
		t.Fatal(err)
	}
	flow := l.traffic.RoutedFlow(ctx, meta, nil, vpn)
	flow.CountForward(20)
	flow.CountReverse(30)
	var rows []usageRow
	if json.Unmarshal([]byte(l.DrainLocalUsage()), &rows) != nil || len(rows) != 1 ||
		rows[0].Host != "host.example" || rows[0].Exit != "vpn" || rows[0].DownloadBytes != 40 || rows[0].UploadBytes != 26 ||
		rows[0].trafficTotals != l.traffic.snapshot() || l.DrainLocalUsage() != "[]" {
		t.Fatal("inconsistent packet or flow accounting")
	}
	// An existing flow must continue into the next batch.
	flow.CountForward(7)
	if json.Unmarshal([]byte(l.DrainLocalUsage()), &rows) != nil || len(rows) != 1 || rows[0].UploadBytes != 7 || rows[0].DownloadBytes != 0 {
		t.Fatal("flow lost or counted twice after drain")
	}
}

func TestLocalUsageMapOnlyCountsDirect(t *testing.T) {
	l := newLocalEngine()
	for _, tag := range []string{"proxy-local", "proxy-managed-sample", "vpn", "other"} {
		flow := l.traffic.RoutedFlow(context.Background(), adapter.InboundContext{}, nil, &routingProbeTestOutbound{tag: tag})
		flow.CountForward(15)
		flow.CountReverse(23)
	}
	if l.LocalDirectBytes() != 0 || New(nil).LocalDirectBytes() != 0 {
		t.Fatal("unexpected direct activity")
	}
	flow := l.traffic.RoutedFlow(context.Background(), adapter.InboundContext{}, nil, &routingProbeTestOutbound{tag: "direct"})
	flow.CountForward(5)
	if l.LocalDirectBytes() != 5 || l.DrainLocalUsage() == "[]" {
		t.Fatal("map read lost traffic history")
	}
	flow.CountReverse(11)
	if l.LocalDirectBytes() != 16 {
		t.Fatal("history drain reset direct activity")
	}
}

func TestLocalUsagePrivateFields(t *testing.T) {
	l := newLocalEngine()
	for _, name := range []string{"192.0.2.1", "2001:db8::1", "https://example.org/private", "user@example.org"} {
		m := adapter.InboundContext{Domain: name}
		l.traffic.RoutedFlow(context.Background(), m, nil, &routingProbeTestOutbound{tag: "private-label"}).CountReverse(1)
	}
	s := l.DrainLocalUsage()
	if !strings.Contains(s, `"host":""`) || !strings.Contains(s, `"exit":"other"`) ||
		strings.Contains(s, "private") || strings.Contains(s, "example") || strings.Contains(s, "192.") || strings.Contains(s, "2001:") {
		t.Fatal("unexpected metadata")
	}
	standard := New(nil)
	standard.traffic.RoutedFlow(context.Background(), adapter.InboundContext{Domain: "example.com"}, nil, nil).CountForward(5)
	if standard.DrainLocalUsage() != "[]" || standard.traffic.snapshot().UploadBytes != 5 {
		t.Fatal("standard engine opted in")
	}
}

func TestLocalUsageConcurrentDrains(t *testing.T) {
	l := newLocalEngine()
	var wg sync.WaitGroup
	for i := 0; i < 5; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for j := 0; j < 2000; j++ {
				l.traffic.usage.add(usageKey{Host: "example.org", Exit: "direct"}, 1, 2)
			}
		}()
	}
	var total trafficTotals
	for i := 0; i <= 100; i++ {
		if i == 100 {
			wg.Wait()
		}
		var rows []usageRow
		if err := json.Unmarshal([]byte(l.DrainLocalUsage()), &rows); err != nil {
			t.Fatal(err)
		}
		for _, row := range rows {
			total.UploadBytes += row.UploadBytes
			total.DownloadBytes += row.DownloadBytes
		}
	}
	if total.UploadBytes != 10000 || total.DownloadBytes != 20000 || l.LocalDirectBytes() != 30000 {
		t.Fatal("missing or duplicate data")
	}
}
