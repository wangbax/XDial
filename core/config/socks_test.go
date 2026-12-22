package config

import (
	"encoding/json"
	"strings"
	"testing"
)

func TestSOCKS5AISplit(t *testing.T) {
	line := Line{Name: "Test SOCKS", Type: LineTypeSOCKS, Enabled: true, SOCKSServer: "proxy.example", SOCKSPort: 1080}
	p, err := ImportSubscriptionProfile("sample", []Line{line}, nil, nil, true)
	if err != nil {
		t.Fatal(err)
	}
	if err := UseAISplitScenario(p); err != nil {
		t.Fatal(err)
	}
	scene := p.ActiveScenario()
	if scene.DefaultLineID != "direct" || len(scene.Bindings) != 3 || scene.Bindings[0].LineID != "direct" || scene.Bindings[1].LineID == "direct" || scene.Bindings[1].LineID != scene.Bindings[2].LineID {
		t.Fatal("unexpected AI route targets")
	}
	cfg, raw := generateTransparentProxyDNSTestConfig(t, p)
	seen := false
	for _, ob := range cfg.Outbounds {
		if ob["type"] == "socks" && ob["version"] == "5" && ob["domain_resolver"] == desktopPublicDNSTag && ob["username"] == nil {
			seen = true
		}
	}
	if !seen {
		t.Fatal("missing SOCKS5 proxy or endpoint resolver")
	}
	var routes []map[string]any
	data, _ := json.Marshal(cfg.Route["rules"])
	if err := json.Unmarshal(data, &routes); err != nil {
		t.Fatal(err)
	}
	for i, domain := range []string{"openai.com", "generativelanguage.googleapis.com", "anthropic.com"} {
		want := resolveOutboundTag(p.FindLine(scene.Bindings[i].LineID))
		found := false
		for _, r := range routes {
			suffixes, _ := json.Marshal(r["domain_suffix"])
			if strings.Contains(string(suffixes), domain) && r["outbound"] == want {
				found = true
			}
		}
		if !found {
			t.Errorf("missing compiled route for %s → %s", domain, want)
		}
	}
	singboxCheckConfig(t, raw, "socks-ai-split")
}

func TestSOCKS5Validation(t *testing.T) {
	for _, v := range []struct {
		server, user, pass string
		port               int
		valid              bool
	}{
		{"::1", "", "", 1080, true}, {"proxy.example", "u", "p", 65535, true},
		{"proxy.example", "u", "", 1080, false}, {"proxy.example", "", "p", 1080, false},
		{"proxy.example", strings.Repeat("界", 86), "p", 1080, false},
		{"a@proxy.example", "", "", 1080, false}, {"proxy.example", "", "", 0, false}, {"proxy.example", "", "", 65536, false},
	} {
		line := Line{Type: LineTypeSOCKS, SOCKSServer: v.server, SOCKSPort: v.port, SOCKSUsername: v.user, SOCKSPassword: v.pass}
		if LineHasUsableOutbound(&line) != v.valid {
			t.Errorf("validation mismatch for server %s, port %d", v.server, v.port)
		}
	}
}
