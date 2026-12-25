//go:build darwin && !ios

package libbox

func newLocalEngine() *Libbox {
	return NewWithLocalUsage(nil)
}

// LocalDirectBytes lets the map sample direct traffic without draining history
// or mistaking a SOCKS or VPN connection for activity on the displayed exit.
func (l *Libbox) LocalDirectBytes() int64 {
	return l.traffic.direct.Load()
}
