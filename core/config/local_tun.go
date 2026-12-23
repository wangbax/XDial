package config

import (
	"encoding/json"
	"errors"
	"net/netip"
	"slices"
)

// Reserved names and addresses keep the periodic packet-path check on the Mac.
const LocalTUNProbeName = "xdial-tun.test"
const LocalTUNProbeIP = "192.0.2.1"

// GenerateLocalTUN uses the packet-flow compiler for DNS, domain sniffing,
// reverse mapping and VPN traffic. The host supplies a configured utun fd.
// Keep the loopback inbound for clients with an explicit proxy address.
func GenerateLocalTUN(company, local *Profile, port int, dns []string, underlay string) ([]byte, error) {
	primary, err := validateTransparentProxySystemDNS(dns)
	if err != nil {
		return nil, err
	}
	if underlay == "" {
		return nil, errors.New("missing TUN underlay")
	}
	// A stale session resolver would feed the tunnel's DNS back into itself.
	resolver := netip.MustParseAddr(primary).WithZone("")
	if netip.MustParsePrefix("198.18.0.0/15").Contains(resolver) ||
		netip.MustParsePrefix("fd00::/126").Contains(resolver) {
		return nil, errors.New("recursive TUN DNS")
	}
	if local != nil {
		if _, err := localProxyConfig(local, port); err != nil {
			return nil, err
		}
	}
	if company == nil && local == nil {
		return nil, errors.New("no TUN profile")
	}
	p := local
	if company != nil {
		if err := validateLocalCompany(company, port, dns); err != nil {
			return nil, err
		}
		p = company
		if local != nil {
			// Operate on a copy. The company fallback and offline rule
			// classifications survive, and only AI bindings take precedence.
			combined := *company
			scene := *company.ActiveScenario()
			combined.Scenarios = []Scenario{scene}
			combined.Lines = slices.Clone(company.Lines)
			combined.RuleSets = slices.Clone(company.RuleSets)
			var direct string
			for _, l := range company.Lines {
				if l.Type == LineTypeDirect {
					direct = l.ID
					break
				}
			}
			if direct == "" || company.FindLine("local") != nil {
				return nil, errors.New("ambiguous company lines")
			}
			combined.Lines = append(combined.Lines, *local.FindLine("local"))
			bindings := slices.Clone(local.ActiveScenario().Bindings)
			for i, b := range bindings {
				if combined.FindRuleSet(b.RuleSetID) != nil {
					return nil, errors.New("duplicate AI rule")
				}
				combined.RuleSets = append(combined.RuleSets, *local.FindRuleSet(b.RuleSetID))
				if b.LineID == "direct" {
					bindings[i].LineID = direct
				}
			}
			combined.Scenarios[0].Bindings = append(bindings, scene.Bindings...)
			p = &combined
		}
	}
	raw, err := generateSingBox(p, 0, "", PlatformNE, "", nil, dns, "", nil)
	if err != nil {
		return nil, err
	}
	var cfg SingBoxConfig
	if err = json.Unmarshal(raw, &cfg); err != nil {
		return nil, err
	}
	if len(cfg.Inbounds) != 1 || cfg.Inbounds[0]["type"] != "tun" {
		return nil, errors.New("missing tun inbound")
	}
	// Standalone macOS has no NE socket exclusion. Pin direct, DNS and
	// proxy bootstrap sockets to the pre-tunnel default, as on the desktop.
	delete(cfg.Route, "auto_detect_interface")
	cfg.Route["default_interface"] = underlay
	cfg.Inbounds[0]["mtu"] = 1500
	cfg.Inbounds = append(cfg.Inbounds, localInbound(port)...)
	rules, _ := cfg.DNS["rules"].([]any)
	cfg.DNS["rules"] = append([]any{map[string]any{
		"domain": LocalTUNProbeName, "action": "predefined",
		"answer": []string{LocalTUNProbeName + ". 0 IN A " + LocalTUNProbeIP},
	}}, rules...)
	cfg.Experimental = nil
	cfg.Log = map[string]any{"disabled": true}
	return json.Marshal(cfg)
}
