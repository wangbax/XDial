//go:build darwin && !ios

package libbox

import (
	"context"
	"crypto/tls"
	"errors"
	"net"
	"os/exec"
	"strings"
	"time"

	"github.com/kafeifei/xdial/core/config"
	mdns "github.com/miekg/dns"
)

const localTunResolver = "198.18.0.2"

var (
	tunProbeFailed = errors.New("虚拟网卡未通过 DNS 收发测试，未接管系统网络")
	tunRouteFailed = errors.New("TUN 转发测试失败，已撤销临时路由")
	tunDNSFailed   = errors.New("TUN 系统 DNS 验证失败，已撤销接管")
)

// Do not trust a successful route(8) exit alone. A pre-existing or scoped
// route may still own the destination. Never send test traffic to that peer.
func localTunOwnsRoute(ctx context.Context, name, destination string) bool {
	out, err := exec.CommandContext(ctx, "/sbin/route", "-n", "get", destination).Output()
	if err != nil {
		return false
	}
	for _, line := range strings.Split(string(out), "\n") {
		key, value, _ := strings.Cut(line, ":")
		if strings.TrimSpace(key) == "interface" {
			return strings.TrimSpace(value) == name
		}
	}
	return false
}

// Exercise the host kernel, both directions of the utun descriptor and the
// actual sing-box resolver. A listening loopback socket proves none of these.
func localTunQuery(ctx context.Context, network, host string) net.IP {
	q := new(mdns.Msg).SetQuestion(host+".", mdns.TypeA)
	q.SetEdns0(1232, false)
	client := mdns.Client{Net: network, Timeout: 3 * time.Second}
	answer, _, err := client.ExchangeContext(ctx, q, localTunResolver+":53")
	if err != nil || answer == nil || !answer.Response || answer.Truncated ||
		answer.Rcode != mdns.RcodeSuccess || len(answer.Question) != 1 || answer.Question[0] != q.Question[0] {
		return nil
	}
	for _, rr := range answer.Answer {
		if record, ok := rr.(*mdns.A); ok && record.A.IsGlobalUnicast() && !record.A.IsPrivate() {
			return record.A
		}
	}
	return nil
}

func (t *LocalTunnel) verifyPeer(ctx context.Context) bool {
	return localTunOwnsRoute(ctx, t.iface, localTunResolver) &&
		localTunQuery(ctx, "udp", "www.apple.com") != nil &&
		localTunQuery(ctx, "tcp", "www.apple.com") != nil
}

// A new name avoids treating a response cached before the route change as
// proof that the original resolver remains reachable. No system proxy, HTTP
// headers or user credentials participate in this TLS handshake.
func (t *LocalTunnel) verifyForwarding(ctx context.Context) bool {
	const host = "www.apple.com.cn"
	ip := localTunQuery(ctx, "udp", host)
	if ip == nil || !localTunOwnsRoute(ctx, t.iface, ip.String()) {
		return false
	}
	dialer := tls.Dialer{Config: &tls.Config{ServerName: host}}
	conn, err := dialer.DialContext(ctx, "tcp4", net.JoinHostPort(ip.String(), "443"))
	if err != nil {
		return false
	}
	conn.Close()
	return true
}

func localTunPrimaryDNS(output string) bool {
	for _, line := range strings.Split(output, "\n") {
		key, value, _ := strings.Cut(line, ":")
		if strings.TrimSpace(key) == "nameserver[0]" {
			return strings.TrimSpace(value) == localTunResolver
		}
	}
	return false
}

func verifyLocalTunDNS(ctx context.Context) bool {
	for ctx.Err() == nil {
		out, err := exec.CommandContext(ctx, "/usr/sbin/scutil", "--dns").Output()
		if err == nil && localTunPrimaryDNS(string(out)) && localTunDNSAlive(ctx) {
			return true
		}
		select {
		case <-ctx.Done():
			return false
		case <-time.After(100 * time.Millisecond):
		}
	}
	return false
}

// This DNS answer is generated in sing-box. No periodic traffic is sent
// to a third party. Going through the system also checks resolver selection.
func localTunDNSAlive(ctx context.Context) bool {
	ips, err := net.DefaultResolver.LookupIP(ctx, "ip4", config.LocalTUNProbeName+".")
	return err == nil && len(ips) == 1 && ips[0].String() == config.LocalTUNProbeIP
}

// Stop on sustained failure, even if the menu-bar window is closed. One
// transiently lost packet does not tear down an otherwise working session.
func (t *LocalTunnel) monitorDNS(ctx context.Context, interval time.Duration, check func(context.Context) bool) {
	timer := time.NewTimer(interval)
	defer timer.Stop()
	failures := 0
	for {
		select {
		case <-ctx.Done():
			return
		case <-timer.C:
		}
		probe, cancel := context.WithTimeout(ctx, 2*time.Second)
		ok := check(probe)
		cancel()
		if ok {
			failures = 0
		} else {
			failures++
			if failures >= 2 {
				_ = t.Stop()
				return
			}
		}
		timer.Reset(interval)
	}
}
