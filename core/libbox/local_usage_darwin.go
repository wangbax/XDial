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
