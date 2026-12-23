//go:build darwin && !ios && with_gvisor

package libbox

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/kafeifei/xdial/core/config"
	"github.com/kafeifei/xdial/core/engine"
	"github.com/sagernet/gvisor/pkg/tcpip"
	"github.com/sagernet/gvisor/pkg/tcpip/header"
	"github.com/sagernet/sing-box/option"
	tun "github.com/sagernet/sing-tun"
	"golang.org/x/sys/unix"
)

func tunFixture(t *testing.T) string {
	t.Helper()
	p, err := config.LocalProxyProfile(config.Line{Type: config.LineTypeSOCKS, Enabled: true, SOCKSServer: "proxy.example", SOCKSPort: 1080})
	if err != nil {
		t.Fatal(err)
	}
	raw, err := json.Marshal(p)
	if err != nil {
		t.Fatal(err)
	}
	return string(raw)
}

func TestLocalTunModes(t *testing.T) {
	ai := tunFixture(t)
	const dns = "[\"192.0.2.53\"]"
	for _, bad := range []string{`["198.18.0.2"]`, `["::ffff:198.18.0.2"]`, `["fd00::2"]`} {
		if _, _, err := localTunProfile("", "", bad, ai, 5181, false, "lo0"); err == nil {
			t.Fatal("accepted recursive upstream")
		}
	}
	if _, _, err := localTunProfile("", "", dns, ai, 5181, false, ""); err == nil {
		t.Fatal("accepted missing underlay")
	}
	if _, _, err := localTunProfile("", "", "[]", ai, 5181, false, "lo0"); err == nil {
		t.Fatal("accepted missing DNS")
	}
	if _, _, err := localTunProfile("", "", dns, "", 5181, false, "lo0"); err == nil {
		t.Fatal("accepted empty profile")
	}
	check := func(t *testing.T, dir, scene, profile string, global bool) {
		raw, vpn, err := localTunProfile(dir, scene, dns, profile, freeFlowCorrectionPort(t), global, "lo0")
		if err != nil {
			t.Fatal(err)
		}
		var cfg config.SingBoxConfig
		if json.Unmarshal(raw, &cfg) != nil || len(cfg.Inbounds) != 2 || cfg.Inbounds[0]["stack"] != "gvisor" ||
			cfg.Inbounds[1]["listen"] != "127.0.0.1" || cfg.DNS["reverse_mapping"] != true || cfg.Route["auto_detect_interface"] != nil || cfg.Route["default_interface"] != "lo0" ||
			!strings.Contains(string(raw), "hijack-dns") || cfg.Experimental != nil {
			t.Fatal("invalid TUN policy")
		}
		if global && cfg.Route["final"] != "proxy-local" {
			t.Fatal("MyIP routing lost")
		}
		if !global && profile != "" && !strings.Contains(string(raw), "generativelanguage.googleapis.com") {
			t.Fatal("AI routing lost")
		}
		l := New(nil)
		if err := configureLocalTun(l, "lo0", 0); err != nil {
			t.Fatal(err)
		}
		l.platform.opener = func(o *tun.Options, _ option.TunPlatformOptions) (tun.Tun, error) {
			return newFakeGVisorTun(o.MTU), nil
		}
		l.vpn = &hotReconnectTestVPNClient{}
		if vpn != nil {
			err = l.Start("vpn.example", "test", "test", string(raw))
		} else {
			err = l.StartStandalone(string(raw))
		}
		if err != nil {
			t.Fatal(err)
		}
		defer l.Stop()
		if !l.IsRunning() || l.CompanyVPNReady() != (vpn != nil) {
			t.Fatal("wrong TUN session state")
		}
	}
	t.Run("AI", func(t *testing.T) { check(t, "", "", ai, false) })
	t.Run("MyIP", func(t *testing.T) { check(t, "", "", ai, true) })
	if dir := os.Getenv("XDIAL_TEST_PRESET_DIR"); dir != "" {
		p, err := loadCompanyPreset(dir)
		if err != nil {
			t.Fatal(err)
		}
		for i, s := range p.Scenarios {
			for _, overlay := range []string{"", ai} {
				t.Run(fmt.Sprintf("company%d-overlay%t", i, overlay != ""), func(t *testing.T) { check(t, dir, s.ID, overlay, false) })
			}
		}
	}
}

func TestLocalTunPackets(t *testing.T) {
	company := &config.Profile{ID: "company", ActiveScenarioID: "office",
		Lines:     []config.Line{{ID: "direct", Type: config.LineTypeDirect, Enabled: true}, {ID: "corp", Type: config.LineTypeVPN, Enabled: true, VPNServer: "vpn.example"}},
		RuleSets:  []config.RuleSet{{ID: "internal", Type: config.RuleSetTypeManual, Enabled: true, CIDRs: []string{vpnTargetCIDR}}},
		Scenarios: []config.Scenario{{ID: "office", DefaultLineID: "direct", Bindings: []config.RuleBinding{{RuleSetID: "internal", LineID: "corp"}}}},
	}
	local, err := config.ParseProfile([]byte(tunFixture(t)))
	if err != nil {
		t.Fatal(err)
	}
	raw, err := config.GenerateLocalTUN(company, local, freeFlowCorrectionPort(t), []string{"192.0.2.53"}, "lo0")
	if err != nil {
		t.Fatal(err)
	}
	if len(company.ActiveScenario().Bindings) != 1 {
		t.Fatal("company preset modified")
	}
	bridge, err := engine.NewVPNBridge("10.0.0.2", 1400)
	if err != nil {
		t.Fatal(err)
	}
	sess := newFakeConnSession()
	bridge.Start(sess)
	defer func() { close(sess.CloseChan); bridge.Close() }()
	_, device, cleanup := startBoxOffline(t, raw, bridge)
	defer cleanup()
	src := tcpip.AddrFromSlice([]byte{198, 18, 0, 2})
	dst := tcpip.AddrFromSlice([]byte{10, 99, 0, 5})
	device.injectInbound(buildTCPSyn(src, dst, 35001, vpnTargetPort))
	// Finish the handshake so that the real sniff rule can run.
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	reply := device.ep.ReadContext(ctx)
	if reply == nil {
		t.Fatal("no SYN-ACK")
	}
	view := reply.ToView()
	ack := header.TCP(header.IPv4(view.AsSlice()).Payload()).SequenceNumber() + 1
	view.Release()
	reply.DecRef()
	packet := buildTCPSyn(src, dst, 35001, vpnTargetPort)
	tcp := header.TCP(packet[header.IPv4MinimumSize:])
	tcp.Encode(&header.TCPFields{SrcPort: 35001, DstPort: vpnTargetPort, SeqNum: 0x1001, AckNum: ack, DataOffset: header.TCPMinimumSize, Flags: header.TCPFlagAck, WindowSize: 0xffff})
	tcp.SetChecksum(0)
	tcp.SetChecksum(^tcp.CalculateChecksum(header.PseudoHeaderChecksum(header.TCPProtocolNumber, src, dst, header.TCPMinimumSize)))
	device.injectInbound(packet)
	waitForTunnelTCPSyn(t, sess, vpnTargetIP, vpnTargetPort, 5*time.Second)
	device.injectInbound(buildUDPPacket(src, dst, 35002, 9000, []byte("test packet")))
	waitForTunnelUDP(t, sess, vpnTargetIP, 9000, 5*time.Second)
}

func TestLocalTunDescriptor(t *testing.T) {
	addr := &net.UnixAddr{Name: filepath.Join(t.TempDir(), "fd"), Net: "unix"}
	listener, err := net.ListenUnix("unix", addr)
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	client, err := net.DialUnix("unix", nil, addr)
	if err != nil {
		t.Fatal(err)
	}
	defer client.Close()
	server, err := listener.AcceptUnix()
	if err != nil {
		t.Fatal(err)
	}
	defer server.Close()
	server.SetDeadline(time.Now().Add(time.Second))
	if _, err := receiveLocalTun(server, uint32(os.Getuid()+1)); err != tunDenied {
		t.Fatal("accepted wrong user")
	}
	f, err := os.Open(os.DevNull)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	if _, _, err := client.WriteMsgUnix([]byte("F"), unix.UnixRights(int(f.Fd())), nil); err != nil {
		t.Fatal(err)
	}
	fd, err := receiveLocalTun(server, uint32(os.Getuid()))
	if err != nil {
		t.Fatal(err)
	}
	defer unix.Close(fd)
	if flags, err := unix.FcntlInt(uintptr(fd), unix.F_GETFD, 0); err != nil || flags&unix.FD_CLOEXEC == 0 {
		t.Fatal("descriptor inherited")
	}
}

func TestLocalTunActivation(t *testing.T) {
	for _, test := range []struct {
		name, expected string
		failAt         int
		want           error
	}{
		{"no packets", "P", 1, tunProbeFailed},
		{"no internet", "PA", 2, tunRouteFailed},
		{"wrong resolver", "PAD", 3, tunDNSFailed},
		{"ready", "PAD", 0, nil},
	} {
		t.Run(test.name, func(t *testing.T) {
			client, helper := net.Pipe()
			defer helper.Close()
			session := &LocalTunnel{peer: client, box: New(nil)}
			done := make(chan string, 1)
			go func() {
				var received []byte
				var code [1]byte
				for {
					if _, err := io.ReadFull(helper, code[:]); err != nil {
						break
					}
					received = append(received, code[0])
					if _, err := helper.Write(code[:]); err != nil {
						break
					}
				}
				done <- string(received)
			}()
			step := 0
			check := func(ctx context.Context) bool {
				step++
				_, bounded := ctx.Deadline()
				return bounded && step != test.failAt
			}
			err := session.activate(check, check, check)
			session.Stop()
			if got := <-done; got != test.expected || err != test.want || step != len(got) {
				t.Fatalf("control sequence %q, checks %d, err %v", got, step, err)
			}
		})
	}
}

func TestLocalTunLostDNSStopsSession(t *testing.T) {
	client, helper := net.Pipe()
	defer helper.Close()
	session := &LocalTunnel{peer: client, box: New(nil)}
	defer session.Stop()
	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()
	calls := 0
	session.monitorDNS(ctx, time.Millisecond, func(context.Context) bool {
		calls++
		return calls == 2
	})
	if calls != 4 || !session.closed.Load() {
		t.Fatalf("closed=%v after %d checks", session.closed.Load(), calls)
	}
	helper.SetReadDeadline(time.Now().Add(time.Second))
	if _, err := helper.Read(make([]byte, 1)); err != io.EOF {
		t.Fatalf("helper not released: %v", err)
	}
}

func TestLocalTunPrimaryResolver(t *testing.T) {
	if !localTunPrimaryDNS("resolver #1\n  nameserver[0] : 198.18.0.2\n") ||
		localTunPrimaryDNS("nameserver[0] : 192.0.2.53\nresolver #2\n nameserver[0] : 198.18.0.2") ||
		localTunPrimaryDNS("nameserver[0] : 198.18.0.20") || localTunPrimaryDNS("") {
		t.Fatal("accepted wrong system resolver or rejected session resolver")
	}
}

func TestLocalTunHealthAnswer(t *testing.T) {
	raw, _, err := localTunProfile("", "", `["192.0.2.53"]`, tunFixture(t), freeFlowCorrectionPort(t), false, "lo0")
	if err != nil {
		t.Fatal(err)
	}
	l := New(nil)
	if err := configureLocalTun(l, "lo0", 0); err != nil {
		t.Fatal(err)
	}
	device := newFakeGVisorTun(1500)
	l.platform.opener = func(*tun.Options, option.TunPlatformOptions) (tun.Tun, error) { return device, nil }
	if err := l.StartStandalone(string(raw)); err != nil {
		t.Fatal(err)
	}
	defer l.Stop()
	query := mobileDNSTestRequest(config.LocalTUNProbeName + ".")
	device.injectInbound(buildUDPPacket(tcpip.AddrFrom4([4]byte{198, 18, 0, 1}), tcpip.AddrFrom4([4]byte{198, 18, 0, 2}), 40500, 53, mobileDNSPack(t, query)))
	select {
	case data := <-device.written:
		ip := header.IPv4(data)
		if ip.TransportProtocol() != header.UDPProtocolNumber {
			t.Fatal("expected UDP")
		}
		response := mobileDNSTestRequest("")
		if err := response.Unpack(data[int(ip.HeaderLength())+header.UDPMinimumSize:]); err != nil {
			t.Fatal(err)
		}
		if response.Id != query.Id || !response.Response || len(response.Answer) != 1 || !strings.HasSuffix(response.Answer[0].String(), config.LocalTUNProbeIP) || response.Answer[0].Header().Ttl != 0 {
			t.Fatalf("unexpected health response %v", response)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("local health query did not return from the TUN")
	}
}
