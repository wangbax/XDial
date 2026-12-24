//go:build darwin && !ios

package libbox

import (
	"bytes"
	"context"

	"github.com/kafeifei/xdial/core/config"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/common/srs"
	"github.com/sagernet/sing-box/route/rule"
)

// Only public suffixes and exit types cross the UI boundary. A preview must
// never make DNS requests, open connections or require VPN credentials.
type companyDomainRoute struct {
	Domain      string          `json:"domain"`
	Outbound    config.LineType `json:"outbound"`
	Alternative config.LineType `json:"alternative,omitempty"`
}

type companyServiceRoutes struct {
	Name         string               `json:"name"`
	OverrideMyIP bool                 `json:"overrideMyIP"`
	Domains      []companyDomainRoute `json:"domains"`
}

type companyMatcher struct {
	domains     []adapter.HeadlessRule
	conditional bool
	unsupported bool
}

func previewMatcher(r *config.RuleSet, content []byte) companyMatcher {
	var result companyMatcher
	switch {
	case r.Type == config.RuleSetTypeManual:
		if len(r.Domains) > 0 {
			m, err := rule.NewDomainItem(nil, r.Domains)
			if err != nil {
				return companyMatcher{unsupported: true}
			}
			result.domains = append(result.domains, m)
		}
		result.conditional = len(r.CIDRs) != 0 || len(r.Applications) != 0 || len(r.Processes) != 0
	case r.RuntimeMatchKind == config.RuleSetMatchDomain:
		compat, err := srs.Read(bytes.NewReader(content), false)
		if err != nil {
			return companyMatcher{unsupported: true}
		}
		plain, err := compat.Upgrade()
		if err != nil {
			return companyMatcher{unsupported: true}
		}
		for _, opt := range plain.Rules {
			m, err := rule.NewHeadlessRule(context.Background(), opt)
			if err != nil {
				return companyMatcher{unsupported: true}
			}
			result.domains = append(result.domains, m)
		}
	case r.RuntimeMatchKind == config.RuleSetMatchIP, r.RuntimeMatchKind == config.RuleSetMatchMixed:
		result.conditional = true
	default:
		result.unsupported = true
	}
	return result
}

func companyExit(p *config.Profile, id string) config.LineType {
	if line := p.FindLine(id); line != nil && line.Enabled {
		if line.Type == config.LineTypeSOCKS {
			return config.LineType("socks:" + line.Name)
		}
		return line.Type
	}
	return ""
}

func previewDomain(p *config.Profile, s config.Scenario, rules map[string]companyMatcher, domain string) companyDomainRoute {
	exit := companyExit(p, s.DefaultLineID)
	// An earlier IP-dependent match can override a later domain match.
	var possible []config.LineType
	for _, b := range s.Bindings {
		r := p.FindRuleSet(b.RuleSetID)
		if r == nil || !r.Enabled {
			continue
		}
		m, ok := rules[r.ID]
		if !ok || m.unsupported {
			return companyDomainRoute{Domain: domain}
		}
		matched := false
		for _, item := range m.domains {
			if item.Match(&adapter.InboundContext{Domain: domain}) {
				matched = true
				break
			}
		}
		line := companyExit(p, b.LineID)
		if !matched && m.conditional {
			possible = append(possible, line)
		} else if matched != r.Invert {
			exit = line
			break
		}
	}
	row := companyDomainRoute{Domain: domain, Outbound: exit}
	for _, alternate := range possible {
		if alternate != exit {
			row.Alternative = alternate
			break
		}
	}
	return row
}

func previewServices(p *config.Profile, s config.Scenario, rules map[string]companyMatcher) []companyServiceRoutes {
	var services []companyServiceRoutes
	for _, group := range config.AISplitServices() {
		service := companyServiceRoutes{Name: group.Name, OverrideMyIP: automaticMyIPService(group.Name)}
		for _, domain := range group.Domains {
			service.Domains = append(service.Domains, previewDomain(p, s, rules, domain))
		}
		services = append(services, service)
	}
	return services
}
