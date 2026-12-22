package config

import (
	"encoding/json"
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
