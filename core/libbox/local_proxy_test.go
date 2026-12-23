//go:build darwin && !ios

package libbox

import (
	"context"
	"encoding/json"
	"fmt"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/kafeifei/xdial/core/config"
	socks5 "github.com/things-go/go-socks5"
)

type localProxyResolver struct{ count atomic.Int32 }

func (r *localProxyResolver) Resolve(ctx context.Context, name string) (context.Context, net.IP, error) {
	if name != "generativelanguage.googleapis.com" && name != "api.anthropic.com" {
		return ctx, nil, fmt.Errorf("unexpected proxy destination")
	}
	r.count.Add(1)
	return ctx, net.IPv4(127, 0, 0, 1), nil
}

func TestLocalProxyMixed(t *testing.T) {
	dst := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(http.StatusNoContent) }))
	defer dst.Close()
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	resolver := new(localProxyResolver)
	upstream := socks5.NewServer(socks5.WithResolver(resolver))
	go upstream.Serve(listener)
	line := config.Line{Type: config.LineTypeSOCKS, Enabled: true, SOCKSServer: "127.0.0.1", SOCKSPort: listener.Addr().(*net.TCPAddr).Port}
	raw, _ := json.Marshal(line)
	profile, err := LocalProxyProfile(string(raw))
	if err != nil {
		t.Fatal(err)
	}
	if _, err = StartLocalProxy(profile, line.SOCKSPort); err == nil || !strings.Contains(err.Error(), "itself") {
		t.Fatal("missing loop guard")
	}
	port := freeFlowCorrectionPort(t)
	engine, err := StartLocalProxy(profile, port)
	if err != nil {
		t.Fatal(err)
	}
	defer engine.Stop()
	engine.ConnectionLog("test", true)
	for _, scheme := range []string{"http", "socks5h"} {
		proxy, _ := url.Parse(fmt.Sprintf("%s://127.0.0.1:%d", scheme, port))
		tr := &http.Transport{Proxy: http.ProxyURL(proxy), DisableKeepAlives: true}
		client := http.Client{Transport: tr, Timeout: 3 * time.Second}
		for _, host := range []string{"127.0.0.1", "generativelanguage.googleapis.com"} {
			resp, err := client.Get(strings.Replace(dst.URL, "127.0.0.1", host, 1))
			if err != nil {
				t.Fatalf("%s %s: %v", scheme, host, err)
			}
			resp.Body.Close()
			if resp.StatusCode != 204 {
				t.Fatalf("status %d", resp.StatusCode)
			}
		}
	}
	if resolver.count.Load() != 2 {
		t.Fatalf("expected two forwarded domains, got %d", resolver.count.Load())
	}
	var entries []connectionEntry
	if err = json.Unmarshal([]byte(engine.ConnectionLog("test", true)), &entries); err != nil || len(entries) != 4 {
		t.Fatalf("unexpected log size %d (%v)", len(entries), err)
	}
	for i, row := range entries {
		if row.Outbound != []string{"proxy-local", "direct"}[i%2] {
			t.Fatalf("unexpected outbound %q", row.Outbound)
		}
	}
	if err = engine.Stop(); err != nil {
		t.Fatal(err)
	}
	again, err := net.Listen("tcp", fmt.Sprintf("127.0.0.1:%d", port))
	if err != nil {
		t.Fatal(err)
	}
	again.Close()
}
