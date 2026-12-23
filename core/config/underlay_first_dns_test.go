package config

import (
	"encoding/json"
	"fmt"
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

// Accepting an Underlay answer must follow the route: whichever IP rule comes
// first owns the address.
func TestUnderlayFirstDNSFollowsBindingOrder(t *testing.T) {
	base := underlayFirstProfile("direct", "office")
	base.RuleSets = append(base.RuleSets,
		RuleSet{ID: "office-ips", Type: RuleSetTypeManual, Enabled: true, CIDRs: []string{"198.51.100.0/28"}},
		RuleSet{ID: "special-ips", Type: RuleSetTypeURL, Enabled: true,
			URL: "https://rules.example/special.srs", RuntimeMatchKind: RuleSetMatchIP},
		RuleSet{ID: "mixed", Type: RuleSetTypeURL, Enabled: true,
			URL: "https://rules.example/mixed.srs", RuntimeMatchKind: RuleSetMatchMixed},
		RuleSet{ID: "cn-ips-no-resolve", Type: RuleSetTypeURL, Enabled: true, NoResolve: true,
			URL: "https://rules.example/cn-no-resolve.srs", RuntimeMatchKind: RuleSetMatchIP},
		RuleSet{ID: "native-ips", Type: RuleSetTypeNative, Enabled: true, NativeRule: json.RawMessage(`{"ip_cidr":["198.51.100.0/28"]}`)},
	)
	valid := map[string]bool{"direct": true, "vpn": true}
	for _, test := range []struct {
		name     string
		bindings []string // "rule set>line"
		want     string
	}{
		{"hand-written range first", []string{"office-ips>office", "cn-ips>direct"}, "default:[198.51.100.0/28] direct:[ruleset-cn-ips]"},
		{"downloaded range first", []string{"special-ips>office", "cn-ips>direct"}, "default:ruleset-special-ips direct:[ruleset-cn-ips]"},
		{"Direct list first", []string{"cn-ips>direct", "office-ips>office"}, "direct:[ruleset-cn-ips]"},
		{"mixed list first", []string{"mixed>office", "cn-ips>direct"}, ""},
		{"no-resolve list alone", []string{"cn-ips-no-resolve>direct"}, ""},
		{"no-resolve list beside another", []string{"cn-ips-no-resolve>direct", "cn-ips>direct"}, "direct:[ruleset-cn-ips]"},
		{"native range first", []string{"native-ips>office", "cn-ips>direct"}, ""},
	} {
		t.Run(test.name, func(t *testing.T) {
			scenario := &Scenario{DefaultLineID: "office"}
			for _, binding := range test.bindings {
				ruleSetID, lineID, _ := strings.Cut(binding, ">")
				scenario.Bindings = append(scenario.Bindings, RuleBinding{RuleSetID: ruleSetID, LineID: lineID})
			}
			var got []string
			for _, rule := range buildUnderlayFirstDNSRules(base, scenario, nil, valid, "vpn", "direct-dns",
				map[string]interface{}{"server": "office-dns"}, func(*RuleBinding) string { return "" }) {
				if rule["match_response"] != true {
					continue
				}
				if rule["action"] == "respond" {
					got = append(got, fmt.Sprintf("direct:%v", rule["rule_set"]))
				} else if rule["server"] == "office-dns" {
					match := rule["ip_cidr"]
					if match == nil {
						match = rule["rule_set"]
					}
					got = append(got, fmt.Sprintf("default:%v", match))
				}
			}
			if strings.Join(got, " ") != test.want {
				t.Fatalf("rules = %q, want %q", strings.Join(got, " "), test.want)
			}
		})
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
