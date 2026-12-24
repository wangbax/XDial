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
	cfg, err := localProxyConfig(p, port)
	if err != nil {
		return nil, err
	}
	return json.Marshal(cfg)
}

func localInbound(port int) []map[string]any {
	return []map[string]any{{"type": "mixed", "tag": "local-in", "listen": "127.0.0.1", "listen_port": port}}
}

func localProxyConfig(p *Profile, port int) (*SingBoxConfig, error) {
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
	if loopsToListener(upstream, port) {
		return nil, errors.New("local proxy would forward to itself")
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
	return &SingBoxConfig{
		Log:       map[string]any{"disabled": true},
		DNS:       map[string]any{"servers": []any{map[string]any{"type": "local", "tag": "underlay"}}},
		Inbounds:  localInbound(port),
		Outbounds: []map[string]any{{"type": "direct", "tag": "direct"}, buildEditableProxyOutbound(upstream)},
		Route:     map[string]any{"rules": rules, "final": resolveOutboundTag(destination), "default_domain_resolver": "underlay"},
	}, nil
}

// GenerateLocalCompany uses the same scenario, VPN outbound and DNS compiler as
// the macOS provider. The OS retains routing and the only ingress is loopback.
// The bundle loader has already validated and classified the offline SRS files.
func GenerateLocalCompany(company, ai *Profile, port int, systemDNS []string) ([]byte, error) {
	if err := validateLocalCompany(company, port, systemDNS); err != nil {
		return nil, err
	}
	raw, err := generateSingBox(company, 0, "", PlatformTransparentProxy, "", nil, systemDNS, "", &transparentProxyIngress{nativeFlow: true})
	if err != nil {
		return nil, err
	}
	var cfg SingBoxConfig
	if err = json.Unmarshal(raw, &cfg); err != nil {
		return nil, err
	}
	cfg.Log = map[string]any{"disabled": true}
	cfg.Inbounds = localInbound(port)
	cfg.Experimental = nil
	// A mixed listener already has the client's hostname. Let the selected
	// SOCKS5 server resolve it, just like the standalone AI overlay. Keep
	// the system DNS steps that precede IP-based rules in their original order.
	if rules, ok := cfg.Route["rules"].([]any); ok {
		kept := rules[:0]
		for _, item := range rules {
			step, _ := item.(map[string]any)
			server, _ := step["server"].(string)
			if step["action"] == "resolve" && strings.HasPrefix(server, desktopProxyDNSTag("proxy-managed-")) {
				continue
			}
			kept = append(kept, item)
		}
		cfg.Route["rules"] = kept
	}
	if ai != nil {
		// Keep the company fallback. Only the selected AI domain bindings
		// precede its broad IP rules. Do not resolve SOCKS domains on the Mac.
		overlay, err := localProxyConfig(ai, port)
		if err != nil {
			return nil, err
		}
		rules, ok := cfg.Route["rules"].([]any)
		if !ok {
			return nil, errors.New("missing company routes")
		}
		var combined []any
		for _, rule := range overlay.Route["rules"].([]map[string]any) {
			combined = append(combined, rule)
		}
		cfg.Route["rules"] = append(combined, rules...)
		cfg.Outbounds = append(cfg.Outbounds, overlay.Outbounds[1])
	}
	return json.Marshal(cfg)
}

func loopsToListener(l *Line, port int) bool {
	host := strings.TrimSuffix(l.SOCKSServer, ".")
	ip, _ := netip.ParseAddr(host)
	return l.SOCKSPort == port && (strings.EqualFold(host, "localhost") || ip.IsLoopback() || ip.IsUnspecified())
}

func validateLocalCompany(company *Profile, port int, systemDNS []string) error {
	if port < 1024 || port > 65535 || company == nil || company.ActiveScenario() == nil || len(systemDNS) == 0 {
		return errors.New("invalid company scenario or system DNS")
	}
	scene := company.ActiveScenario()
	if len(scene.MatchOrder) != 0 || len(company.Subscriptions) != 0 {
		return errors.New("unsupported company routing")
	}
	for _, l := range company.Lines {
		managed := l.Type == LineTypeSOCKS && strings.HasPrefix(l.ID, "managed-") && validSOCKS5(&l) && !loopsToListener(&l, port)
		if !l.Enabled || (l.Type != LineTypeVPN && l.Type != LineTypeDirect && !managed) || len(l.NativeOptions) > 0 {
			return errors.New("unsupported company line")
		}
	}
	for _, b := range scene.Bindings {
		r := company.FindRuleSet(b.RuleSetID)
		if r == nil || !r.Enabled || company.FindLine(b.LineID) == nil || (r.Type != RuleSetTypeManual &&
			!(r.Type == RuleSetTypeURL && strings.HasPrefix(r.URL, "file://") && r.RuntimeMatchKind != RuleSetMatchUnknown)) {
			return errors.New("company rule unavailable")
		}
	}
	if company.FindLine(scene.DefaultLineID) == nil {
		return errors.New("company default line unavailable")
	}
	return nil
}
