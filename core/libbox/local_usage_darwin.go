//go:build darwin && !ios

package libbox

func newLocalEngine() *Libbox {
	l := New(nil)
	l.traffic.usage = new(localUsage)
	return l
}

// DrainLocalUsage transfers only new, already counted payload bytes to the
// local history writer. Safe to call once more after Stop.
func (l *Libbox) DrainLocalUsage() string { return l.traffic.usage.drain() }

// LocalDirectBytes lets the map sample direct traffic without draining history
// or mistaking a SOCKS or VPN connection for activity on the displayed exit.
func (l *Libbox) LocalDirectBytes() int64 {
	u := l.traffic.usage
	if u == nil {
		return 0
	}
	u.mu.Lock()
	defer u.mu.Unlock()
	return u.directBytes
}
