package config

import (
	"encoding/json"
	"errors"
	"net/netip"
	"strings"
)

// LocalProxyProfile copies only editable SOCKS5 fields from the imported node.
// Native inbound, DNS and routing settings never cross this boundary.
func LocalProxyProfile(node Line) (*Profile, error) {
	if node.Type != LineTypeSOCKS || !node.Enabled || !validSOCKS5(&node) {
		return nil, errors.New("invalid local proxy upstream")
	}
	p := &Profile{
		ID: "local",
		Lines: []Line{
			{ID: "direct", Type: LineTypeDirect, Enabled: true, Name: "直连"},
			{ID: "local", Type: LineTypeSOCKS, Name: "SOCKS5", Enabled: true,
				SOCKSServer: node.SOCKSServer, SOCKSPort: node.SOCKSPort,
				SOCKSUsername: node.SOCKSUsername, SOCKSPassword: node.SOCKSPassword},
		},
		Scenarios:        []Scenario{{ID: "local", DefaultLineID: "local"}},
		ActiveScenarioID: "local",
	}
	if err := UseAISplitScenario(p); err != nil {
		return nil, err
	}
	return p, nil
}

// GenerateLocalProxy compiles a loopback-only listener, with no system proxy
// integration. sing-box uses the incoming hostname to select the outbound.
func GenerateLocalProxy(p *Profile, port int) ([]byte, error) {
	if port < 1024 || port > 65535 || p == nil || len(p.Lines) != 2 || len(p.Scenarios) != 1 || p.ActiveScenario() == nil {
		return nil, errors.New("invalid local proxy settings")
	}
	if err := ValidateDocumentProfile(p); err != nil {
		return nil, err
	}
	direct, upstream := p.FindLine("direct"), p.FindLine("local")
	if direct == nil || direct.Type != LineTypeDirect || !direct.Enabled || upstream == nil || upstream.Type != LineTypeSOCKS || !upstream.Enabled || !validSOCKS5(upstream) {
		return nil, errors.New("invalid local proxy lines")
	}
	if upstream.SOCKSPort == port {
		host := strings.TrimSuffix(upstream.SOCKSServer, ".")
		ip, _ := netip.ParseAddr(host)
		if strings.EqualFold(host, "localhost") || ip.IsLoopback() || ip.IsUnspecified() {
			return nil, errors.New("local proxy would forward to itself")
		}
	}
	scene := p.ActiveScenario()
	destination := p.FindLine(scene.DefaultLineID)
	if destination == nil {
		return nil, errors.New("invalid local default line")
	}
	rules := make([]map[string]any, 0, len(scene.Bindings))
	for _, binding := range scene.Bindings {
		r, line := p.FindRuleSet(binding.RuleSetID), p.FindLine(binding.LineID)
		if r == nil || r.Type != RuleSetTypeManual || !r.Enabled || len(r.Domains) == 0 || len(r.CIDRs) != 0 || line == nil {
			return nil, errors.New("invalid local domain rule")
		}
		rules = append(rules, buildRouteRule(r, resolveOutboundTag(line)))
	}
	return json.Marshal(SingBoxConfig{
		Log:       map[string]any{"disabled": true},
		DNS:       map[string]any{"servers": []any{map[string]any{"type": "local", "tag": "underlay"}}},
		Inbounds:  []map[string]any{{"type": "mixed", "tag": "local-in", "listen": "127.0.0.1", "listen_port": port}},
		Outbounds: []map[string]any{{"type": "direct", "tag": "direct"}, buildEditableProxyOutbound(upstream)},
		Route:     map[string]any{"rules": rules, "final": resolveOutboundTag(destination), "default_domain_resolver": "underlay"},
	})
}
