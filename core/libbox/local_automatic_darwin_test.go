//go:build darwin && !ios && with_gvisor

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
	"github.com/sagernet/sing-box/option"
	tun "github.com/sagernet/sing-tun"
	socks5 "github.com/things-go/go-socks5"
)

func automaticNode(port int) string {
	raw, _ := json.Marshal(config.Line{Type: config.LineTypeSOCKS, Enabled: true, SOCKSServer: "127.0.0.1", SOCKSPort: port})
	return string(raw)
}

func TestLocalAutomaticOverlay(t *testing.T) {
	for _, tc := range []struct {
		code   string
		office bool
	}{{"CN", false}, {"HK", false}, {"mo", false}, {"SG", true}, {"US", true}, {"", true}} {
		data, err := automaticOverlay(tc.code, automaticNode(1080), tc.office)
		if err != nil {
			t.Fatal(err)
		}
		p, err := config.ParseProfile([]byte(data))
		if err != nil || len(p.RuleSets) != 2 || len(p.ActiveScenario().Bindings) != 2 || strings.Contains(data, "openai.com") {
			t.Fatal("unrelated rule was overridden", err)
		}
		for i, name := range []string{"Gemini", "Claude"} {
			b := p.ActiveScenario().Bindings[i]
			if p.FindRuleSet(b.RuleSetID).Name != name || b.LineID != "local" {
				t.Fatal("unexpected override")
			}
		}
	}
	for _, code := range []string{"US", "TW", "JP", "SG", "sg"} {
		if data, err := automaticOverlay(code, "", false); err != nil || data != "" {
			t.Fatal("overseas scenario needs no override or SOCKS line")
		}
	}
	if _, err := automaticOverlay("SG", "", true); err == nil {
		t.Fatal("office Wi-Fi requires a MyIP line")
	}
	if data, err := automaticOverlay("SG", automaticNode(1080), false); err != nil || data != "" {
		t.Fatal("a configured MyIP line must not override the overseas scenario")
	}
	for _, code := range []string{"CN", "XX", "T1", "", "*"} {
		if _, err := automaticOverlay(code, "", false); err == nil {
			t.Fatal("accepted missing region or MyIP")
		}
	}
}

// A local SOCKS server receives Gemini and Claude hostnames, while a real HTTP proxy
// connection to the default destination is still routed by the preset.
func TestLocalAutomaticListener(t *testing.T) {
	dst := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(204) }))
	defer dst.Close()
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	resolver := new(localProxyResolver)
	go socks5.NewServer(socks5.WithResolver(resolver)).Serve(listener)
	data, err := automaticOverlay("SG", automaticNode(listener.Addr().(*net.TCPAddr).Port), true)
	if err != nil {
		t.Fatal(err)
	}
	ai, err := config.ParseProfile([]byte(data))
	if err != nil {
		t.Fatal(err)
	}
	company := &config.Profile{ID: "base", ActiveScenarioID: "office", Lines: []config.Line{{ID: "direct", Type: config.LineTypeDirect, Enabled: true}}, Scenarios: []config.Scenario{{ID: "office", DefaultLineID: "direct"}}}
	port := freeFlowCorrectionPort(t)
	policy := func(p *config.Profile) []byte {
		raw, err := config.GenerateLocalCompany(company, p, port, []string{"192.0.2.53"})
		if err != nil {
			t.Fatal(err)
		}
		return raw
	}
	l := newLocalEngine()
	l.platform.kernelRoutedUnderlay = true
	if err = l.startLocalAutomatic(policy(nil), nil, "", ""); err != nil {
		t.Fatal(err)
	}
	defer l.Stop()
	request := func(host string) {
		proxy, _ := url.Parse(fmt.Sprintf("http://127.0.0.1:%d", port))
		client := http.Client{Transport: &http.Transport{Proxy: http.ProxyURL(proxy), DisableKeepAlives: true}, Timeout: 3 * time.Second}
		resp, err := client.Get(strings.Replace(dst.URL, "127.0.0.1", host, 1))
		if err != nil {
			t.Fatal(err)
		}
		resp.Body.Close()
		if resp.StatusCode != 204 {
			t.Fatal(resp.StatusCode)
		}
	}
	request("127.0.0.1")
	if err = l.prepareLocalPolicy(policy(ai), nil, "", "", "lo0"); err != nil {
		t.Fatal(err)
	}
	request("127.0.0.1")
	if err = l.CommitPreparedSwitch(); err != nil {
		t.Fatal(err)
	}
	if err = l.RetireCommittedSwitch(); err != nil {
		t.Fatal(err)
	}
	request("generativelanguage.googleapis.com")
	request("api.anthropic.com")
	if resolver.count.Load() != 2 {
		t.Fatal("did not forward hostname")
	}
	request("127.0.0.1")
	if err = l.prepareLocalPolicy(policy(nil), nil, "", "", "lo0"); err != nil {
		t.Fatal(err)
	}
	if err = l.AbortPreparedSwitch(); err != nil {
		t.Fatal(err)
	}
	request("generativelanguage.googleapis.com")
	if resolver.count.Load() != 3 {
		t.Fatal("failed switch changed overlay")
	}
	var rows []usageRow
	if err = json.Unmarshal([]byte(l.DrainLocalUsage()), &rows); err != nil {
		t.Fatal(err)
	}
	seen := map[string]bool{}
	for _, r := range rows {
		if r.UploadBytes > 0 && r.DownloadBytes > 0 {
			seen[r.Host+"/"+r.Exit] = true
		}
	}
	if !seen["/direct"] || !seen["generativelanguage.googleapis.com/myip"] || !seen["api.anthropic.com/myip"] {
		t.Fatal("traffic split unavailable across automatic switch")
	}
}

func TestLocalAutomaticBundledSwitch(t *testing.T) {
	dir := os.Getenv("XDIAL_TEST_PRESET_DIR")
	if dir == "" {
		t.Skip("no private fixture")
	}
	seed, err := loadCompanySeed(dir)
	if err != nil {
		t.Fatal(err)
	}
	for _, tunnel := range []bool{false, true} {
		t.Run(fmt.Sprint("tun-", tunnel), func(t *testing.T) {
			port := freeFlowCorrectionPort(t)
			l := New(nil)
			opened := 0
			var device *fakeGVisorTun
			if tunnel {
				if err = configureLocalTun(l, "lo0", 0); err != nil {
					t.Fatal(err)
				}
				l.platform.opener = func(o *tun.Options, _ option.TunPlatformOptions) (tun.Tun, error) {
					opened++
					device = newFakeGVisorTun(o.MTU)
					return device, nil
				}
			} else {
				l.platform.kernelRoutedUnderlay = true
			}
			l.vpn = &hotReconnectTestVPNClient{}
			defer l.Stop()
			for i, s := range append(seed.Profile.Scenarios, seed.Profile.Scenarios[0]) {
				code := "SG"
				for k, id := range seed.Regions {
					if k != "*" && id == s.ID {
						code = k
					}
				}
				office := len(s.MatchSSIDs) > 0 && len(s.Bindings) == 0
				overlay, err := automaticOverlay(code, automaticNode(1080), office)
				if err != nil {
					t.Fatal(err)
				}
				var raw []byte
				var vpn *config.Line
				const dns = `["192.0.2.53"]`
				if tunnel {
					raw, vpn, err = localTunProfile(dir, s.ID, dns, overlay, port, false, "lo0")
				} else {
					raw, vpn, err = localCompanyProfile(dir, s.ID, dns, overlay, port)
				}
				if err != nil {
					t.Fatal(err)
				}
				if i == 0 {
					err = l.startLocalAutomatic(raw, vpn, "test", "test")
				} else {
					err = l.prepareLocalPolicy(raw, vpn, "test", "test", "lo0")
					if err == nil {
						err = l.CommitPreparedSwitch()
					}
					if err == nil {
						err = l.RetireCommittedSwitch()
					}
				}
				if err != nil {
					t.Fatalf("stage %d: %v", i, err)
				}
				if tunnel && packetDNSFor(t, device, uint16(40+i), config.LocalTUNProbeName+".") != config.LocalTUNProbeIP {
					t.Fatal("lost TUN DNS across switch")
				}
				if l.CompanyVPNReady() != (vpn != nil) || (tunnel && opened != 1) {
					t.Fatal("unexpected VPN or recreated device")
				}
			}
		})
	}
}
