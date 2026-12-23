//go:build !windows

package libbox

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/kafeifei/xdial/core/config"
	M "github.com/sagernet/sing/common/metadata"
	N "github.com/sagernet/sing/common/network"
	"github.com/sagernet/sing/protocol/socks"
	socks5 "github.com/things-go/go-socks5"
)

func TestSOCKS5AuthenticatedStandaloneProbe(t *testing.T) {
	destination := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodHead || r.Header.Get("Authorization") != "" {
			t.Error("unexpected service request")
		}
		w.WriteHeader(http.StatusUnauthorized)
	}))
	defer destination.Close()
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	var traversals atomic.Int32
	server := socks5.NewServer(socks5.WithCredential(socks5.StaticCredentials{"sample-account": "sample-pass"}),
		socks5.WithDial(func(ctx context.Context, network, addr string) (net.Conn, error) {
			traversals.Add(1)
			return (&net.Dialer{}).DialContext(ctx, network, addr)
		}))
	go server.Serve(listener)
	line := config.Line{ID: "example", Type: config.LineTypeSOCKS, SOCKSServer: "127.0.0.1", SOCKSPort: listener.Addr().(*net.TCPAddr).Port, SOCKSUsername: "sample-account", SOCKSPassword: "sample-pass"}
	raw, _ := json.Marshal(line)
	if _, err = ProbeStandaloneLineLatencyAtURL(string(raw), destination.URL, 2000); err != nil {
		t.Fatal(err)
	}
	line.SOCKSPassword = "wrong"
	raw, _ = json.Marshal(line)
	if _, err = ProbeStandaloneLineLatencyAtURL(string(raw), destination.URL, 2000); err == nil || strings.Contains(err.Error(), "wrong") {
		t.Fatal("authentication failure not safely reported")
	}
	if traversals.Load() != 1 {
		t.Fatal("unexpected proxy usage")
	}
}

func TestConnectionLogRoutingAndPrivacy(t *testing.T) {
	echo, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer echo.Close()
	go func() {
		for {
			conn, err := echo.Accept()
			if err != nil {
				return
			}
			go func() { defer conn.Close(); _, _ = io.Copy(conn, conn) }()
		}
	}()
	port := freeFlowCorrectionPort(t)
	target := echo.Addr().(*net.TCPAddr).Port
	platform := &xdPlatformInterface{}
	platform.setDefaultInterface("test0", 1)
	l := &Libbox{platform: platform}
	raw := fmt.Sprintf(`{"log":{"disabled":true},
        "inbounds":[{"type":"socks","tag":"test-in","listen":"127.0.0.1","listen_port":%d}],
        "outbounds":[{"type":"direct","tag":"direct"},{"type":"selector","tag":"group","outbounds":["direct"]}],
        "route":{"rules":[{"port":%d,"action":"route","outbound":"group"}],"final":"direct"}}`, port, target)
	if err := l.StartStandalone(raw); err != nil {
		t.Fatal(err)
	}
	defer l.Stop()
	client := socks.NewClient(N.SystemDialer, M.ParseSocksaddrHostPort("127.0.0.1", uint16(port)), socks.Version5, "", "")
	dial := func(port int) error {
		ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
		defer cancel()
		conn, err := client.DialContext(ctx, "tcp", M.ParseSocksaddrHostPort("127.0.0.1", uint16(port)))
		if err != nil {
			return err
		}
		defer conn.Close()
		conn.SetDeadline(time.Now().Add(3 * time.Second))
		if _, err = conn.Write([]byte("x")); err != nil {
			return err
		}
		_, err = io.ReadFull(conn, make([]byte, 1))
		return err
	}
	if err = dial(target); err != nil {
		t.Fatal(err)
	}
	if l.ConnectionLog("one", true) != "[]" {
		t.Fatal("captured before opt-in")
	}
	if err = dial(target); err != nil {
		t.Fatal(err)
	}
	if err = dial(freeFlowCorrectionPort(t)); err == nil {
		t.Fatal("expected a refused connection")
	}
	var entries []connectionEntry
	if err = json.Unmarshal([]byte(l.ConnectionLog("one", true)), &entries); err != nil {
		t.Fatal(err)
	}
	if len(entries) != 2 || entries[0].Result != "refused" || entries[1].Result != "connected" ||
		entries[1].Rule != 1 || entries[1].Outbound != "direct" || entries[1].Host != "127.0.0.1" {
		t.Fatalf("unexpected entries %+v", entries)
	}
	if l.ConnectionLog("two", true) != "[]" {
		t.Fatal("history crossed transaction boundary")
	}
	l.ConnectionLog("one", false)
	if l.connections.active.Load() == nil {
		t.Fatal("stale stop removed current observer")
	}
	for i := 0; i < connectionLogLimit+2; i++ {
		if err = dial(target); err != nil {
			t.Fatal(err)
		}
	}
	if json.Unmarshal([]byte(l.ConnectionLog("two", true)), &entries) != nil || len(entries) != connectionLogLimit || entries[0].ID <= entries[1].ID {
		t.Fatal("history limit/order")
	}
	l.ConnectionLog("two", false)
	if l.connections.active.Load() != nil || l.ConnectionLog("two", true) != "[]" {
		t.Fatal("failed to clear")
	}
	l.ConnectionLog("two", false)
	if safeLogName("name:password@server.example/path?key") != "—" {
		t.Fatal("userinfo leaked")
	}
}
