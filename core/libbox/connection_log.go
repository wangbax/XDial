package libbox

import (
	"context"
	"encoding/json"
	"errors"
	"net"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"time"

	box "github.com/sagernet/sing-box"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing/common"
	N "github.com/sagernet/sing/common/network"
)

// Only the committed Box may produce events. Each read renews a short lease;
// closing the panel or losing the host clears the in-memory history.
const connectionLogLimit = 40
const connectionLogLease = 5 * time.Second

type connectionEntry struct {
	ID           uint64 `json:"id"`
	At           int64  `json:"at"`
	Host         string `json:"host"`
	Port         uint16 `json:"port"`
	Network      string `json:"network"`
	Rule         int    `json:"rule"`
	RuleSet      string `json:"ruleSet,omitempty"`
	Outbound     string `json:"outbound"`
	Result       string `json:"result"`
	Milliseconds int64  `json:"milliseconds"`
}

type connectionLog struct {
	active   atomic.Pointer[box.Box]
	mu       sync.Mutex
	session  string
	timer    *time.Timer
	sequence uint64
	entries  [connectionLogLimit]connectionEntry
}

func (c *connectionLog) resetLocked() {
	c.active.Store(nil)
	if c.timer != nil {
		c.timer.Stop()
		c.timer = nil
	}
	c.session = ""
	clear(c.entries[:])
}

// ConnectionLog returns a bounded snapshot, newest first. A stale stop request
// must not tear down the observer for a newer committed transaction.
func (l *Libbox) ConnectionLog(session string, enabled bool) string {
	l.mu.Lock()
	current := l.box
	ready := l.running && current != nil && !l.switchCommitInProgress
	c := &l.connections
	c.mu.Lock()
	l.mu.Unlock()
	defer c.mu.Unlock()
	if !enabled || !ready || session == "" {
		if session == c.session {
			c.resetLocked()
		}
		return "[]"
	}
	if c.session != session || c.active.Load() != current {
		c.resetLocked()
		c.session = session
		c.active.Store(current)
	}
	if c.timer != nil {
		c.timer.Stop()
	}
	var timer *time.Timer
	timer = time.AfterFunc(connectionLogLease, func() {
		c.mu.Lock()
		defer c.mu.Unlock()
		if c.timer == timer {
			c.resetLocked()
		}
	})
	c.timer = timer
	snapshot := make([]connectionEntry, 0, connectionLogLimit)
	for i := uint64(0); i < connectionLogLimit && i < c.sequence; i++ {
		entry := c.entries[(c.sequence-i)%connectionLogLimit]
		if entry.ID == 0 {
			break
		}
		snapshot = append(snapshot, entry)
	}
	raw, _ := json.Marshal(snapshot)
	return string(raw)
}

type loggedTraffic struct {
	*trafficCounter
	log      *connectionLog
	instance *box.Box
}

func safeLogName(name string) string {
	if len(name) == 0 || len(name) > 253 || strings.Contains(name, "..") {
		return "—"
	}
	for _, r := range name {
		if !(r >= 'a' && r <= 'z' || r >= 'A' && r <= 'Z' || r >= '0' && r <= '9' || strings.ContainsRune(".-_:%", r)) {
			return "—"
		}
	}
	return name
}

func (t *loggedTraffic) record(network string, m adapter.InboundContext, rule adapter.Rule, out adapter.Outbound) uint64 {
	if t.log.active.Load() != t.instance || out == nil {
		return 0
	}
	host := m.XDialOriginalDestinationDomain
	if host == "" {
		host = m.Destination.Fqdn
	}
	if host == "" {
		host = m.Domain
	}
	if host == "" && m.Destination.Addr.IsValid() {
		host = m.Destination.Addr.String()
	}
	entry := connectionEntry{At: time.Now().UnixMilli(), Host: safeLogName(host), Port: m.Destination.Port, Network: network, Result: "routed"}
	// Store the sing-box index instead of raw rule text (which may contain paths).
	if rule != nil {
		entry.Rule = -1
		for i, r := range t.instance.Router().Rules() {
			if r == rule {
				entry.Rule = i + 1
				break
			}
		}
		entry.RuleSet = extractRoutingProbeRuleSetTag(rule)
	}
	for depth := 0; depth < 16; depth++ {
		group, ok := out.(adapter.OutboundGroup)
		if !ok {
			break
		}
		next, ok := t.instance.Outbound().Outbound(group.Now())
		if !ok {
			break
		}
		out = next
	}
	entry.Outbound = safeLogName(out.Tag())
	c := t.log
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.active.Load() != t.instance {
		return 0
	}
	c.sequence++
	entry.ID = c.sequence
	c.entries[entry.ID%connectionLogLimit] = entry
	return entry.ID
}

func (t *loggedTraffic) RoutedPacketConnection(ctx context.Context, conn N.PacketConn, m adapter.InboundContext, rule adapter.Rule, out adapter.Outbound) N.PacketConn {
	t.record("UDP", m, rule, out)
	return t.trafficCounter.RoutedPacketConnection(ctx, conn, m, rule, out)
}

func (t *loggedTraffic) RoutedConnection(ctx context.Context, conn net.Conn, m adapter.InboundContext, rule adapter.Rule, out adapter.Outbound) net.Conn {
	counted := t.trafficCounter.RoutedConnection(ctx, conn, m, rule, out)
	id := t.record("TCP", m, rule, out)
	if id == 0 {
		return counted
	}
	return &observedConn{Conn: counted, log: t.log, id: id, start: time.Now()}
}

// Forward sing's handshake and expose the wrapped counter for optimized I/O.
// Do not store dial errors verbatim: they can contain endpoints or credentials.
type observedConn struct {
	net.Conn
	log   *connectionLog
	id    uint64
	start time.Time
}

func (c *observedConn) Upstream() any           { return c.Conn }
func (c *observedConn) ReaderReplaceable() bool { return true }
func (c *observedConn) WriterReplaceable() bool { return true }
func (c *observedConn) ConnHandshakeSuccess(remote net.Conn) error {
	err := N.ReportConnHandshakeSuccess(c.Conn, remote)
	c.finish(err)
	return err
}
func (c *observedConn) HandshakeFailure(err error) error {
	c.finish(err)
	if upstream, ok := common.Cast[N.HandshakeFailure](c.Conn); ok {
		return upstream.HandshakeFailure(err)
	}
	if tcp, ok := common.Cast[interface{ SetLinger(int) error }](c.Conn); ok {
		_ = tcp.SetLinger(0)
	}
	return nil
}
func (c *observedConn) finish(err error) {
	result := "connected"
	if err != nil {
		var dns *net.DNSError
		var network net.Error
		switch {
		case errors.Is(err, context.DeadlineExceeded) || (errors.As(err, &network) && network.Timeout()):
			result = "timeout"
		case errors.As(err, &dns):
			result = "dns"
		case errors.Is(err, syscall.ECONNREFUSED):
			result = "refused"
		case errors.Is(err, syscall.ENETUNREACH), errors.Is(err, syscall.EHOSTUNREACH):
			result = "unreachable"
		case errors.Is(err, context.Canceled):
			result = "cancelled"
		default:
			result = "failed"
		}
	}
	c.log.mu.Lock()
	defer c.log.mu.Unlock()
	entry := &c.log.entries[c.id%connectionLogLimit]
	if entry.ID == c.id {
		entry.Milliseconds = time.Since(c.start).Milliseconds()
		entry.Result = result
	}
}
