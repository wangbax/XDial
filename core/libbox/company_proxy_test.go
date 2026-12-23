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

func runCompanyTest(t *testing.T, p, ai *config.Profile, port int) *Libbox {
	t.Helper()
	raw, err := config.GenerateLocalCompany(p, ai, port, []string{"192.0.2.53"})
	if err != nil {
		t.Fatalf("compile: %v", err)
	}
	var cfg config.SingBoxConfig
	if json.Unmarshal(raw, &cfg) != nil || len(cfg.Inbounds) != 1 || cfg.Inbounds[0]["listen"] != "127.0.0.1" || cfg.Inbounds[0]["type"] != "mixed" {
		t.Fatal("unexpected inbound")
	}
	vpn := p.ActiveVPNLine() != nil
	l := New(nil)
	l.platform.kernelRoutedUnderlay = true
	l.vpn = &hotReconnectTestVPNClient{}
	if vpn {
		if !strings.Contains(string(raw), "xdial-anyconnect") {
			t.Fatal("missing VPN DNS")
		}
		err = l.Start("vpn.example", "test", "test", string(raw))
	} else {
		err = l.StartStandalone(string(raw))
	}
	if err != nil {
		t.Fatalf("start: %v", err)
	}
	t.Cleanup(func() { l.Stop() })
	if l.CompanyVPNReady() != vpn {
		t.Fatal("unexpected VPN state")
	}
	return l
}

func TestCompanyRouting(t *testing.T) {
	if _, err := CompanyScenarios(t.TempDir()); err == nil {
		t.Fatal("accepted empty bundle")
	}
	if _, err := startLoopback(nil, &config.Line{VPNServer: "vpn.example"}, "", ""); err == nil {
		t.Fatal("accepted empty login")
	}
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
	ai, err := config.LocalProxyProfile(config.Line{Type: config.LineTypeSOCKS, Enabled: true, SOCKSServer: "127.0.0.1", SOCKSPort: listener.Addr().(*net.TCPAddr).Port})
	if err != nil {
		t.Fatal(err)
	}
	company := &config.Profile{ID: "company", ActiveScenarioID: "office",
		Lines:     []config.Line{{ID: "direct", Type: config.LineTypeDirect, Enabled: true}, {ID: "corp", Type: config.LineTypeVPN, Enabled: true, VPNServer: "vpn.example"}},
		RuleSets:  []config.RuleSet{{ID: "internal", Type: config.RuleSetTypeManual, Enabled: true, Domains: []string{"corp.example", "googleapis.com"}}},
		Scenarios: []config.Scenario{{ID: "office", DefaultLineID: "direct", Bindings: []config.RuleBinding{{RuleSetID: "internal", LineID: "corp"}}}},
	}
	for _, mode := range []string{"company", "myip"} {
		t.Run(mode, func(t *testing.T) {
			port := freeFlowCorrectionPort(t)
			var l *Libbox
			host := "generativelanguage.googleapis.com"
			if mode == "company" {
				l = runCompanyTest(t, company, ai, port)
			} else {
				profile, _ := json.Marshal(ai)
				var err error
				l, err = StartMyIPProxy(string(profile), port)
				if err != nil {
					t.Fatal(err)
				}
				defer l.Stop()
				host = "127.0.0.1"
			}
			l.ConnectionLog("test", true)
			proxy, _ := url.Parse(fmt.Sprintf("http://127.0.0.1:%d", port))
			client := http.Client{Transport: &http.Transport{Proxy: http.ProxyURL(proxy), DisableKeepAlives: true}, Timeout: 3 * time.Second}
			resp, err := client.Get(strings.Replace(dst.URL, "127.0.0.1", host, 1))
			if err != nil {
				t.Fatal(err)
			}
			resp.Body.Close()
			if resp.StatusCode != 204 || !strings.Contains(l.ConnectionLog("test", true), "proxy-local") {
				t.Fatal("did not use MyIP")
			}
		})
	}
	if resolver.count.Load() != 1 {
		t.Fatal("AI hostname must reach the upstream")
	}
}

// Optional private fixture, never contacted. The VPN client is a test double.
func TestCompanyBundledScenarios(t *testing.T) {
	dir := os.Getenv("XDIAL_TEST_PRESET_DIR")
	if dir == "" {
		t.Skip("no private fixture")
	}
	choices, err := CompanyScenarios(dir)
	var list []struct {
		ID              string
		VPN             bool
		DefaultOutbound config.LineType
		Services        []companyServiceRoutes
	}
	if err != nil || json.Unmarshal([]byte(choices), &list) != nil || len(list) == 0 {
		t.Fatal("company scenarios unavailable")
	}
	p, err := loadCompanyPreset(dir)
	if err != nil {
		t.Fatal(err)
	}
	ai, err := config.LocalProxyProfile(config.Line{Type: config.LineTypeSOCKS, Enabled: true, SOCKSServer: "127.0.0.1", SOCKSPort: 1080})
	if err != nil {
		t.Fatal(err)
	}
	for i, choice := range list {
		p.ActiveScenarioID = choice.ID
		if choice.DefaultOutbound != p.FindLine(p.ActiveScenario().DefaultLineID).Type || len(choice.Services) != len(config.AISplitServices()) {
			t.Fatal("incomplete route preview")
		}
		for j, service := range choice.Services {
			want := config.AISplitServices()[j]
			if service.Name != want.Name || len(service.Domains) != len(want.Domains) {
				t.Fatal("service domain mismatch")
			}
			for k, row := range service.Domains {
				if row.Domain != want.Domains[k] || (row.Outbound != "direct" && row.Outbound != "vpn") || row.Alternative == row.Outbound {
					t.Fatal("invalid domain route")
				}
			}
		}
		if choice.VPN != (p.ActiveVPNLine() != nil) {
			t.Fatal("scenario mismatch")
		}
		for _, overlay := range []*config.Profile{nil, ai} {
			t.Run(fmt.Sprintf("scene%d-vpn%t-ai%t", i, choice.VPN, overlay != nil), func(t *testing.T) { runCompanyTest(t, p, overlay, freeFlowCorrectionPort(t)) })
		}
	}
}
