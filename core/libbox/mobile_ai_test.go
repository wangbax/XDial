package libbox

import (
	"encoding/json"
	"strings"
	"testing"

	"github.com/kafeifei/xdial/core/config"
)

func TestMobileAIScenarioCompilesToPacketTunnel(t *testing.T) {
	if !ValidSOCKSAddress("proxy.example.org", 1080) || ValidSOCKSAddress("https://invalid", 1080) || ValidSOCKSAddress("127.0.0.1", 65536) {
		t.Fatal("invalid SOCKS address validation")
	}
	p := config.Profile{
		ActiveScenarioID: "office",
		Lines: []config.Line{
			{ID: "direct", Type: config.LineTypeDirect, Enabled: true},
			{ID: "work", Name: "Custom", Type: config.LineTypeSOCKS, Enabled: true, SOCKSServer: "proxy.example.org", SOCKSPort: 1080},
		},
		Scenarios: []config.Scenario{{ID: "office", DefaultLineID: "direct"}},
	}
	for _, service := range config.AISplitServices() {
		if !service.DefaultProxy {
			continue
		}
		p.RuleSets = append(p.RuleSets, config.RuleSet{ID: service.Name, Type: config.RuleSetTypeManual, Enabled: true, Domains: service.Domains})
		p.Scenarios[0].Bindings = append(p.Scenarios[0].Bindings, config.RuleBinding{RuleSetID: service.Name, LineID: "work"})
	}
	data, _ := json.Marshal(p)
	preview := MobileAIServiceRoutes(string(data))
	if strings.Contains(preview, "proxy.example") || strings.Count(preview, "port:work") != 11 || strings.Count(preview, "port:direct") != 4 {
		t.Fatal("preview should cover 4 OpenAI and 11 Gemini/Claude suffixes without credentials")
	}
	generated, err := GenerateNEConfig(string(data), "", t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	var document struct {
		Outbounds []struct{ Type, Tag, Server string }
		Route     struct {
			Final string
			Rules []struct{ Outbound string }
		}
	}
	if err := json.Unmarshal([]byte(generated), &document); err != nil {
		t.Fatal(err)
	}
	found, routed := false, false
	for _, o := range document.Outbounds {
		if o.Tag == "proxy-work" && o.Type == "socks" && o.Server == "proxy.example.org" {
			found = true
		}
	}
	for _, r := range document.Route.Rules {
		if r.Outbound == "proxy-work" {
			routed = true
		}
	}
	if !found || !routed || document.Route.Final != "direct" {
		t.Fatalf("proxy present=%v, bound=%v, final=%s", found, routed, document.Route.Final)
	}
}
