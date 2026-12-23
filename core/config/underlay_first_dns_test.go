package config

import (
	"encoding/json"
	"reflect"
	"strings"
	"testing"
)

func underlayFirstProfile(cnLine, defaultLine string) *Profile {
	return &Profile{
		Lines: []Line{
			{ID: "direct", Type: LineTypeDirect, Enabled: true},
			{ID: "office", Type: LineTypeVPN, Enabled: true, VPNServer: "vpn.example.com:8443"},
		},
		RuleSets: []RuleSet{
			{ID: "intranet", Type: RuleSetTypeManual, Enabled: true, Domains: []string{"corp.example.com"}},
			{ID: "lan", Type: RuleSetTypeManual, Enabled: true, CIDRs: []string{"192.168.0.0/16"}},
			{ID: "cn-ips", Type: RuleSetTypeURL, Enabled: true, URL: "https://rules.example/cn.srs", Format: "binary",
				RuntimeMatchKind: RuleSetMatchIP},
		},
		Scenarios: []Scenario{{
			ID: "scenario",
			Bindings: []RuleBinding{
				{RuleSetID: "intranet", LineID: "office"},
				{RuleSetID: "lan", LineID: "direct"},
				{RuleSetID: "cn-ips", LineID: cnLine},
			},
			DefaultLineID: defaultLine,
		}},
		ActiveScenarioID: "scenario",
	}
}

func dnsRulesOf(t *testing.T, raw []byte) []map[string]interface{} {
	t.Helper()
	var generated struct {
		DNS struct {
			Rules []map[string]interface{} `json:"rules"`
		} `json:"dns"`
	}
	if err := json.Unmarshal(raw, &generated); err != nil {
		t.Fatal(err)
	}
	return generated.DNS.Rules
}

func underlayFirstTransparentConfig(t *testing.T, profile *Profile) []byte {
	t.Helper()
	raw, err := GenerateSingBoxTransparentProxyWithLineCapabilities(
		profile, 29876, "session-user", "session-password", t.TempDir(), "en0", []string{"192.0.2.53"},
		TransparentProxyLineCapabilities{
			"direct": {IPv4Available: true, IPv6Available: true},
			"office": {IPv4Available: true},
		},
	)
	if err != nil {
		t.Fatal(err)
	}
	return raw
}

func TestTransparentProxyAsksUnderlayFirstForDirectIPRules(t *testing.T) {
	raw := underlayFirstTransparentConfig(t, underlayFirstProfile("direct", "office"))
	var evaluated, responded bool
	for _, rule := range dnsRulesOf(t, raw) {
		if _, present := rule["strategy"]; present {
			t.Fatalf("rule-level strategy cannot be combined with evaluate: %v", rule)
		}
		switch rule["action"] {
		case "evaluate":
			evaluated = rule["server"] == TransparentNativeDNSTag
		case "respond":
			// The hand-written LAN range must not vouch for an Underlay answer.
			responded = evaluated && reflect.DeepEqual(rule["rule_set"], []interface{}{"ruleset-cn-ips"})
		}
	}
	if !evaluated || !responded {
		t.Fatalf("Underlay-first rules missing: %s", raw)
	}
}

func TestUnderlayFirstDNSOnlyAppliesToDirectIPRulesBelowAnotherDefault(t *testing.T) {
	for _, test := range []struct{ name, cnLine, defaultLine string }{
		{"default is Direct", "office", "direct"},
		{"everything is Direct", "direct", "direct"},
		{"CN IPs use the default Line", "office", "office"},
	} {
		t.Run(test.name, func(t *testing.T) {
			profile := underlayFirstProfile(test.cnLine, test.defaultLine)
			apple, err := GenerateSingBoxFor(profile, 0, "", PlatformNE, t.TempDir())
			if err != nil {
				t.Fatal(err)
			}
			for _, raw := range [][]byte{apple, underlayFirstTransparentConfig(t, profile)} {
				for _, rule := range dnsRulesOf(t, raw) {
					if action, _ := rule["action"].(string); action != "" {
						t.Fatalf("unexpected DNS action in %v", rule)
					}
				}
			}
		})
	}
}

func TestUnderlayFirstRuleSetTagsStopAtAnotherLinesIPRules(t *testing.T) {
	profile := underlayFirstProfile("direct", "office")
	profile.RuleSets = append(profile.RuleSets, RuleSet{ID: "special-ips", Type: RuleSetTypeURL, Enabled: true,
		URL: "https://rules.example/special.srs", RuntimeMatchKind: RuleSetMatchIP})
	scenario := &profile.Scenarios[0]
	valid := map[string]bool{"direct": true, "vpn": true}
	special := RuleBinding{RuleSetID: "special-ips", LineID: "office"}
	bindings := scenario.Bindings

	scenario.Bindings = append(append([]RuleBinding{}, bindings...), special)
	if got := underlayFirstRuleSetTags(profile, scenario, nil, valid, "vpn"); strings.Join(got, ",") != "ruleset-cn-ips" {
		t.Fatalf("tags = %v", got)
	}
	scenario.Bindings = append([]RuleBinding{special}, bindings...)
	if got := underlayFirstRuleSetTags(profile, scenario, nil, valid, "vpn"); len(got) != 0 {
		t.Fatalf("another Line owns these addresses first, got %v", got)
	}
}

func TestExpandDNSRuleStrategiesKeepsInvertedMatch(t *testing.T) {
	got := expandDNSRuleStrategies([]map[string]interface{}{
		{"rule_set": "a", "invert": true, "server": "vpn-dns", "strategy": "ipv4_only"},
		{"rule_set": "b", "server": "v6-dns", "strategy": "ipv6_only"},
		{"rule_set": "c", "server": "direct-dns"},
	})
	want := []map[string]interface{}{
		{"type": "logical", "mode": "and", "action": "predefined", "rcode": "NOERROR", "rules": []map[string]interface{}{
			{"rule_set": "a", "invert": true}, {"query_type": []string{"AAAA", "HTTPS", "SVCB"}}}},
		{"rule_set": "a", "invert": true, "server": "vpn-dns"},
		{"rule_set": "b", "query_type": []string{"A", "HTTPS", "SVCB"}, "action": "predefined", "rcode": "NOERROR"},
		{"rule_set": "b", "server": "v6-dns"},
		{"rule_set": "c", "server": "direct-dns"},
	}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("rules = %v\nwant    %v", got, want)
	}
}
