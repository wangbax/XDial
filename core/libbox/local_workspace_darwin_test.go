//go:build darwin && !ios

package libbox

import (
	"encoding/json"
	"fmt"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"strings"
	"testing"
	"time"

	"github.com/kafeifei/xdial/core/config"
	socks5 "github.com/things-go/go-socks5"
)

func TestWorkspaceRouting(t *testing.T) {
	template, err := LocalWorkspaceTemplate("")
	var d workspaceDocument
	if err != nil || json.Unmarshal([]byte(template), &d) != nil {
		t.Fatal("invalid default template")
	}
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	resolver := new(localProxyResolver)
	proxy := socks5.NewServer(socks5.WithResolver(resolver))
	go proxy.Serve(listener)
	dst := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(204) }))
	defer dst.Close()
	line := config.Line{ID: "managed-work", Name: "Work", Type: config.LineTypeSOCKS, Enabled: true, SOCKSServer: "127.0.0.1", SOCKSPort: listener.Addr().(*net.TCPAddr).Port}
	second := line
	second.ID = "managed-second"
	second.Name = "Second"
	second.SOCKSPort = 1
	d.Lines = append(d.Lines, line, second)
	d.Custom = []workspaceRule{{ID: "api", Name: "API", Domains: []string{"anthropic.com"}}, {ID: "other", Name: "Other", Domains: []string{"api.anthropic.com"}}}
	d.Scenarios[0].Bindings = []config.RuleBinding{{RuleSetID: "api", LineID: line.ID}, {RuleSetID: "other", LineID: second.ID}}
	makeWorkspace := func() (*LocalWorkspace, error) { b, _ := json.Marshal(d); return NewLocalWorkspace("", string(b)) }
	w, err := makeWorkspace()
	if err != nil || !strings.Contains(w.Choices(), "socks:Work") {
		t.Fatal("managed exit not shown", err)
	}
	port := freeFlowCorrectionPort(t)
	dns := "[\"192.0.2.53\"]"
	tun, _, err := w.compile(d.Preferred, dns, "SG", "", "en0", port, true, false)
	if err != nil || !strings.Contains(string(tun), "proxy-managed-work") {
		t.Fatal("managed TUN exit missing", err)
	}
	l, err := w.StartProxy(d.Preferred, dns, "SG", "", "", "", port, true, false)
	if err != nil {
		t.Fatal(err)
	}
	defer l.Stop()
	l.ConnectionLog("test", true)
	local, _ := url.Parse(fmt.Sprintf("http://127.0.0.1:%d", port))
	client := http.Client{Transport: &http.Transport{Proxy: http.ProxyURL(local), DisableKeepAlives: true}, Timeout: 3 * time.Second}
	resp, err := client.Get(strings.Replace(dst.URL, "127.0.0.1", "api.anthropic.com", 1))
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	if resp.StatusCode != 204 || !strings.Contains(l.ConnectionLog("test", true), "proxy-managed-work") {
		t.Fatal("wrong SOCKS exit")
	}
	if _, _, err = w.compile(d.Preferred, dns, "SG", "", "", line.SOCKSPort, true, false); err == nil {
		t.Fatal("listener loop")
	}
	d.Scenarios[0].Bindings[0].LineID = "missing"
	if _, err = makeWorkspace(); err == nil {
		t.Fatal("dangling reference")
	}
	d.Lines = append(d.Lines, config.Line{ID: "v1", Name: "VPN1", Type: config.LineTypeVPN, VPNServer: "vpn.example:443"}, config.Line{ID: "v2", Name: "VPN2", Type: config.LineTypeVPN, VPNServer: "gateway.example"})
	d.Scenarios[0].Bindings[0].LineID = "v1"
	if _, err = makeWorkspace(); err != nil {
		t.Fatal(err)
	}
	d.Scenarios[0].DefaultLineID = "v2"
	if _, err = makeWorkspace(); err == nil {
		t.Fatal("two company VPN sessions in one scene")
	}
}

func TestWorkspacePreset(t *testing.T) {
	dir := os.Getenv("XDIAL_TEST_PRESET_DIR")
	if dir == "" {
		t.Skip("no private fixture")
	}
	raw, err := LocalWorkspaceTemplate(dir)
	if err != nil || strings.Contains(raw, "file://") {
		t.Fatal("invalid template")
	}
	w, err := NewLocalWorkspace(dir, raw)
	if err != nil {
		t.Fatal(err)
	}
	for i, scene := range w.profile.Scenarios {
		for _, underlay := range []string{"", "en0"} {
			if _, _, err = w.compile(scene.ID, "[\"192.0.2.53\"]", "SG", "", underlay, 5181, true, false); err != nil {
				t.Fatalf("scenario %d failed: %v", i, err)
			}
		}
	}
}
