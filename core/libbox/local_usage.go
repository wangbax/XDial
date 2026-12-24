package libbox

import (
	"encoding/json"
	"net/netip"
	"strings"
	"sync"
	"time"

	"github.com/sagernet/sing-box/adapter"
)

// Only the independent macOS app installs this buffer. The connection log
// remains separate and its on-screen lifetime is unchanged.
type localUsage struct {
	mu          sync.Mutex
	pending     map[usageKey]trafficTotals
	directBytes int64 // cumulative across history drains, only for the exit map
}

type usageKey struct {
	Minute int64  `json:"minute"`
	Host   string `json:"host"`
	Exit   string `json:"exit"`
}

type usageRow struct {
	usageKey
	trafficTotals
}

func usageDestination(m adapter.InboundContext, out adapter.Outbound) usageKey {
	exit := "other"
	if out != nil {
		switch out.Tag() {
		case "direct", "vpn":
			exit = out.Tag()
		case "proxy-local":
			exit = "myip"
		default:
			if strings.HasPrefix(out.Tag(), "proxy-managed-") {
				exit = "socks"
			}
		}
	}
	// Never persist raw addresses, ports, usernames, paths or outbound tags.
	for _, host := range []string{m.XDialOriginalDestinationDomain, m.Destination.Fqdn, m.Domain} {
		host = strings.TrimSuffix(host, ".")
		if host == "" || strings.Contains(host, ":") || safeLogName(host) == "—" {
			continue
		}
		if _, err := netip.ParseAddr(host); err == nil {
			continue
		}
		return usageKey{Host: strings.ToLower(host), Exit: exit}
	}
	return usageKey{Exit: exit}
}

// Timestamp the bytes, not the connection. A long transfer can span many
// hours and survive a route switch. No disk I/O occurs on a router goroutine.
func (u *localUsage) add(key usageKey, up, down int64) {
	if up <= 0 && down <= 0 {
		return
	}
	key.Minute = time.Now().Unix() / 60
	u.mu.Lock()
	defer u.mu.Unlock()
	if key.Exit == "direct" {
		u.directBytes += up + down
	}
	if u.pending == nil {
		u.pending = make(map[usageKey]trafficTotals)
	}
	// Bound cardinality between drains. Fold excess new destinations into
	// the unnamed bucket for the same exit without losing their bytes.
	if len(u.pending) >= 8192 {
		if _, ok := u.pending[key]; !ok {
			key.Host = ""
		}
	}
	v := u.pending[key]
	v.UploadBytes += up
	v.DownloadBytes += down
	u.pending[key] = v
}

func (u *localUsage) drain() string {
	if u == nil {
		return "[]"
	}
	u.mu.Lock()
	pending := u.pending
	u.pending = nil
	u.mu.Unlock()
	rows := make([]usageRow, 0, len(pending))
	for key, totals := range pending {
		rows = append(rows, usageRow{key, totals})
	}
	data, _ := json.Marshal(rows)
	return string(data)
}
