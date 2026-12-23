package config

import (
	"encoding/json"
	"slices"
	"testing"
)

func TestLocalProxyBoundaries(t *testing.T) {
	line := Line{Type: LineTypeSOCKS, Enabled: true, SOCKSServer: "proxy.example", SOCKSPort: 1080,
		NativeOptions: json.RawMessage(`{"detour":"unexpected"}`)}
	p, err := LocalProxyProfile(line)
	if err != nil {
		t.Fatal(err)
	}
	for _, port := range []int{-1, 0, 80, 65536} {
		if _, err = GenerateLocalProxy(p, port); err == nil {
			t.Fatalf("accepted port %d", port)
		}
	}
	scene := p.ActiveScenario()
	scene.Bindings[0].LineID = "local"
	scene.DefaultLineID = "local"
	raw, err := GenerateLocalProxy(p, 5181)
	if err != nil {
		t.Fatal(err)
	}
	var cfg SingBoxConfig
	if err = json.Unmarshal(raw, &cfg); err != nil {
		t.Fatal(err)
	}
	if len(cfg.Inbounds) != 1 || len(cfg.Outbounds) != 2 {
		t.Fatal("unexpected listener or outbound count")
	}
	in := cfg.Inbounds[0]
	if in["listen"] != "127.0.0.1" || in["listen_port"] != float64(5181) || in["type"] != "mixed" || in["set_system_proxy"] != nil {
		t.Fatal("unexpected ingress")
	}
	rules := cfg.Route["rules"].([]any)
	if cfg.Outbounds[1]["detour"] != nil || cfg.Route["final"] != "proxy-local" || rules[0].(map[string]any)["outbound"] != "proxy-local" {
		t.Fatal("did not isolate upstream settings or preserve local routing selections")
	}
	p.RuleSets[0].Type = RuleSetTypeURL
	if _, err = GenerateLocalProxy(p, 5181); err == nil {
		t.Fatal("accepted remote rule source")
	}
}

func TestLocalProxyRejectsInvalidUpstream(t *testing.T) {
	for _, node := range []Line{
		{Type: LineTypeDirect, Enabled: true},
		{Type: LineTypeSOCKS, Enabled: false, SOCKSServer: "proxy.example", SOCKSPort: 1080},
		{Type: LineTypeSOCKS, Enabled: true, SOCKSServer: "", SOCKSPort: 1080},
		{Type: LineTypeSOCKS, Enabled: true, SOCKSServer: "proxy.example", SOCKSPort: 1080, SOCKSUsername: "incomplete"},
	} {
		if _, err := LocalProxyProfile(node); err == nil {
			t.Fatal("accepted unsupported upstream")
		}
	}
}

// The personal build inserts AI rules after compiling company routes for the
// mixed listener, but before compiling DNS and routes for the TUN listener.
func TestLocalCompanyDNSPreservesAIOverrides(t *testing.T) {
	ai, err := LocalProxyProfile(Line{Type: LineTypeSOCKS, Enabled: true, SOCKSServer: "proxy.example", SOCKSPort: 1080})
	if err != nil {
		t.Fatal(err)
	}
	// Match the automatic overlay: leave OpenAI and the fallback to the preset.
	scene := ai.ActiveScenario()
	scene.Bindings = slices.DeleteFunc(scene.Bindings, func(b RuleBinding) bool {
		return ai.FindRuleSet(b.RuleSetID).Name == "OpenAI"
	})
	dns := []string{"192.0.2.53"}
	for _, tc := range []struct {
		name, fallback string
		tun, evaluate  bool
	}{
		{"office/proxy", "direct", false, false},
		{"office/tun", "direct", true, false},
		{"mainland/proxy", "office", false, true},
		{"mainland/tun", "office", true, true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			preset := underlayFirstProfile("direct", tc.fallback)
			preset.FindRuleSet("cn-ips").URL = "file:///rules.example/cn.srs"
			var raw []byte
			var err error
			if tc.tun {
				raw, err = GenerateLocalTUN(preset, ai, 5181, dns, "en0")
			} else {
				raw, err = GenerateLocalCompany(preset, ai, 5181, dns)
			}
			if err != nil {
				t.Fatal(err)
			}
			var cfg struct {
				Route struct {
					Final string
					Rules []struct {
						Domains  []string `json:"domain_suffix"`
						Outbound string
					}
				}
			}
			if err := json.Unmarshal(raw, &cfg); err != nil {
				t.Fatal(err)
			}
			if cfg.Route.Final != resolveOutboundTag(preset.FindLine(tc.fallback)) {
				t.Fatalf("unexpected fallback %q", cfg.Route.Final)
			}
			var domains []string
			for _, rule := range cfg.Route.Rules {
				if rule.Outbound == "proxy-local" {
					domains = append(domains, rule.Domains...)
				}
			}
			if !slices.Contains(domains, "gemini.google.com") || !slices.Contains(domains, "anthropic.com") || slices.Contains(domains, "openai.com") {
				t.Fatalf("unexpected MyIP domains %v", domains)
			}
			evaluated := false
			var proxyDNS int
			for _, rule := range dnsRulesOf(t, raw) {
				if rule["action"] == "evaluate" {
					evaluated = true
				}
				if rule["server"] == desktopProxyDNSTag("proxy-local") {
					if evaluated {
						t.Fatal("MyIP DNS rule must precede local DNS evaluation")
					}
					proxyDNS++
				}
			}
			if tc.tun && proxyDNS != len(scene.Bindings) {
				t.Fatalf("got %d MyIP DNS rules, want %d", proxyDNS, len(scene.Bindings))
			}
			if evaluated != tc.evaluate {
				t.Fatalf("local DNS evaluation = %v, want %v", evaluated, tc.evaluate)
			}
		})
	}
}
