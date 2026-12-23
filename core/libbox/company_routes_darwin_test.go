//go:build darwin && !ios

package libbox

import (
	"testing"

	"github.com/kafeifei/xdial/core/config"
)

func TestCompanyDomainRoutes(t *testing.T) {
	p := &config.Profile{
		Lines: []config.Line{
			{ID: "a", Type: config.LineTypeDirect, Enabled: true},
			{ID: "b", Type: config.LineTypeVPN, Enabled: true},
		},
		RuleSets: []config.RuleSet{
			{ID: "domains", Type: config.RuleSetTypeManual, Enabled: true, Domains: []string{"example.org"}},
			{ID: "ip", Type: config.RuleSetTypeManual, Enabled: true, CIDRs: []string{"192.0.2.0/24"}},
			{ID: "offline", Type: config.RuleSetTypeURL, Enabled: true, RuntimeMatchKind: config.RuleSetMatchDomain},
		},
	}
	content := encodeRuleSetBinary(t, []byte(`{"version":1,"rules":[{"domain_suffix":["example.com"]},{"domain":["example.net"]}]}`))
	rules := map[string]companyMatcher{}
	for i := range p.RuleSets {
		r := &p.RuleSets[i]
		rules[r.ID] = previewMatcher(r, content)
	}
	s := config.Scenario{DefaultLineID: "a"}
	check := func(domain string, want, alternative config.LineType) {
		t.Helper()
		got := previewDomain(p, s, rules, domain)
		if got.Domain != domain || got.Outbound != want || got.Alternative != alternative {
			t.Fatalf("%s got %q / %q, want %q / %q", domain, got.Outbound, got.Alternative, want, alternative)
		}
	}
	check("example.org", "direct", "")
	s.Bindings = []config.RuleBinding{{RuleSetID: "domains", LineID: "b"}, {RuleSetID: "offline", LineID: "b"}}
	check("a.example.org", "vpn", "")
	check("noexample.org", "direct", "")
	check("a.example.com", "vpn", "")
	check("example.net", "vpn", "")
	check("a.example.net", "direct", "")
	p.RuleSets[0].Invert = true
	check("example.org", "direct", "")
	check("other.test", "vpn", "")
	p.RuleSets[0].Invert = false
	s.Bindings = append(s.Bindings, config.RuleBinding{RuleSetID: "ip", LineID: "b"})
	check("example.org", "vpn", "")
	check("other.test", "direct", "vpn")
	s.Bindings = append([]config.RuleBinding{{RuleSetID: "ip", LineID: "a"}}, s.Bindings[:2]...)
	check("example.org", "vpn", "direct")
	check("other.test", "direct", "")
	s.DefaultLineID = "b"
	check("other.test", "vpn", "direct")
	groups := previewServices(p, s, rules)
	if len(groups) != 3 || groups[0].OverrideMyIP || !groups[1].OverrideMyIP || !groups[2].OverrideMyIP {
		t.Fatal("unexpected automatic exclusions")
	}
}
