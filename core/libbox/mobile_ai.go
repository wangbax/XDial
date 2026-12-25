package libbox

import (
	"encoding/json"

	"github.com/kafeifei/xdial/core/config"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/route/rule"
)

// MobileAIServiceRoutes is an offline preview, never a second routing engine.
// Only rule sets and one scenario are needed. Remote/IP/native rules need
// runtime facts, so return their possible targets along with the fallback.
func MobileAIServiceRoutes(document string) string {
	var input config.Profile
	if json.Unmarshal([]byte(document), &input) != nil || len(input.Scenarios) != 1 {
		return ""
	}
	p, err := config.ExpandRuleSetGroups(&input)
	if err != nil {
		return ""
	}
	scenario := p.Scenarios[0]
	type domainRoute struct {
		Domain  string   `json:"domain"`
		Targets []string `json:"targets"`
	}
	type service struct {
		Name        string        `json:"name"`
		Recommended bool          `json:"recommended"`
		Routes      []domainRoute `json:"routes"`
	}
	target := func(line, sub string) string {
		if sub != "" {
			return "sub:" + sub
		}
		return "port:" + line
	}
	type predicate struct {
		matcher             adapter.HeadlessRule
		conditional, invert bool
		target              string
	}
	var predicates []predicate
	for _, b := range scenario.Bindings {
		r := p.FindRuleSet(b.RuleSetID)
		if r == nil {
			return ""
		}
		if !r.Enabled || config.IsConnectivityAcceptanceRuleSetID(r.ID) {
			continue
		}
		item := predicate{target: target(b.LineID, b.SubscriptionID), invert: r.Invert}
		if r.Type == config.RuleSetTypeManual && len(r.Domains) > 0 {
			m, e := rule.NewDomainItem(nil, r.Domains)
			if e != nil {
				return ""
			}
			item.matcher = m
		}
		item.conditional = r.Type != config.RuleSetTypeManual || len(r.CIDRs)+len(r.Processes)+len(r.Applications) > 0
		predicates = append(predicates, item)
	}
	var services []service
	for _, group := range config.AISplitServices() {
		s := service{Name: group.Name, Recommended: group.DefaultProxy}
		for _, domain := range group.Domains {
			route := domainRoute{Domain: domain}
			seen := make(map[string]bool)
			add := func(id string) {
				if !seen[id] {
					route.Targets = append(route.Targets, id)
					seen[id] = true
				}
			}
			resolved := false
			for _, item := range predicates {
				hit := item.matcher != nil && item.matcher.Match(&adapter.InboundContext{Domain: domain})
				if !hit && item.conditional {
					add(item.target)
					continue
				}
				if hit != item.invert {
					add(item.target)
					resolved = true
					break
				}
			}
			if !resolved {
				add(target(scenario.DefaultLineID, scenario.DefaultSubscriptionID))
			}
			s.Routes = append(s.Routes, route)
		}
		services = append(services, s)
	}
	result, _ := json.Marshal(services)
	return string(result)
}

// ValidSOCKSAddress shares the compiler's hostname and port checks without
// asking the UI to send credentials to a diagnostic endpoint.
func ValidSOCKSAddress(host string, port int) bool {
	return config.LineOutbound(&config.Line{ID: "check", Type: config.LineTypeSOCKS, Enabled: true,
		SOCKSServer: host, SOCKSPort: port}) != nil
}
