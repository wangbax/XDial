//go:build darwin && !ios

package libbox

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"net"
	"net/netip"
	"strings"

	"github.com/kafeifei/xdial/core/config"
	"github.com/kafeifei/xdial/core/engine"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/adapter/inbound"
	"github.com/sagernet/sing-box/log"
	"github.com/sagernet/sing-box/option"
	"github.com/sagernet/sing-box/protocol/mixed"
	jsonext "github.com/sagernet/sing/common/json"
)

// A fresh Direct transport follows the current default interface even when
// the active scenario routes the lookup services or its DNS through a VPN.
func ProbeLocalRegion(dnsJSON, underlay string) (string, error) {
	var dns []string
	if json.Unmarshal([]byte(dnsJSON), &dns) != nil || len(dns) == 0 {
		return "", tunNetwork
	}
	server, err := netip.ParseAddr(dns[0])
	if err != nil || !server.IsValid() || server.IsUnspecified() ||
		netip.MustParsePrefix("198.18.0.0/15").Contains(server.Unmap()) || netip.MustParsePrefix("fd00::/126").Contains(server) {
		return "", tunNetwork
	}
	current, err := engine.DetectUnderlayInterface(context.Background())
	if err != nil || current != underlay {
		return "", tunNetwork
	}
	snapshots, index, err := localInterfaces(underlay)
	if err != nil {
		return "", err
	}
	l := New(nil)
	if err = l.platform.setNetworkInterfaces(snapshots); err != nil {
		return "", tunNetwork
	}
	l.SetDefaultInterface(underlay, index)
	l.SetUnderlayInterfaceBinding(true)
	raw, err := json.Marshal(config.SingBoxConfig{
		Log:       map[string]any{"disabled": true},
		DNS:       map[string]any{"servers": []any{map[string]any{"type": "udp", "tag": config.TransparentNativeDNSTag, "server": server.String(), "bind_interface": underlay}}},
		Outbounds: []map[string]any{{"type": "direct", "tag": "direct", "bind_interface": underlay}},
		Route:     map[string]any{"final": "direct", "default_interface": underlay, "default_domain_resolver": config.TransparentNativeDNSTag},
	})
	if err != nil || l.StartStandalone(string(raw)) != nil {
		return "", tunNetwork
	}
	defer l.Stop()
	return l.ProbeOutboundCountry("direct", 8000)
}

func automaticMyIPService(name string) bool {
	return name == "Gemini" || name == "Claude"
}

// Rebuild from the SOCKS node, never from manual AI overrides. The absence
// of a binding is significant: the company scenario decides that destination.
func automaticOverlay(country, nodeJSON string, office bool) (string, error) {
	// A matched office Wi-Fi is enough even when the direct region probe
	// fails. A Singapore exit alone never identifies the office.
	if !office {
		code, err := validateCountryCode(country)
		if err != nil {
			return "", tunNetwork
		}
		switch code {
		case "CN", "HK", "MO":
		default:
			return "", nil
		}
	}
	var node config.Line
	if json.Unmarshal([]byte(nodeJSON), &node) != nil {
		return "", tunProfile
	}
	ai, err := config.LocalProxyProfile(node)
	if err != nil {
		return "", tunProfile
	}
	rules := ai.RuleSets
	ai.RuleSets = nil
	ai.ActiveScenario().Bindings = nil
	for _, rule := range rules {
		if !automaticMyIPService(rule.Name) {
			continue
		}
		ai.RuleSets = append(ai.RuleSets, rule)
		ai.ActiveScenario().Bindings = append(ai.ActiveScenario().Bindings, config.RuleBinding{RuleSetID: rule.ID, LineID: "local"})
	}
	if len(ai.RuleSets) != 2 {
		return "", tunProfile
	}
	raw, err := json.Marshal(ai)
	return string(raw), err
}

func bindLocalVPN(fd int) error {
	current, err := engine.DetectUnderlayInterface(context.Background())
	if err != nil {
		return tunNetwork
	}
	iface, err := net.InterfaceByName(current)
	if err != nil {
		return tunNetwork
	}
	return bindSocketToInterface(fd, iface.Index)
}

func StartAutomaticTUN(directory, scene, dnsJSON, country, nodeJSON, username, password, underlay string, port int, office bool) (*LocalTunnel, error) {
	overlay, err := automaticOverlay(country, nodeJSON, office)
	if err != nil {
		return nil, err
	}
	if underlay == "" {
		return nil, tunNetwork
	}
	return startLocalTUN(directory, scene, dnsJSON, overlay, username, password, port, false, underlay)
}

func StartAutomaticProxy(directory, scene, dnsJSON, country, nodeJSON, username, password string, port int, office bool) (*Libbox, error) {
	overlay, err := automaticOverlay(country, nodeJSON, office)
	if err != nil {
		return nil, err
	}
	raw, vpn, err := localCompanyProfile(directory, scene, dnsJSON, overlay, port)
	if err != nil {
		return nil, err
	}
	l := newLocalEngine()
	l.platform.kernelRoutedUnderlay = true
	if err = l.startLocalAutomatic(raw, vpn, username, password); err != nil {
		return nil, err
	}
	return l, nil
}

// Only the immutable, compiler-owned TUN and mixed listener belong to the
// ingress. DNS, VPN, the rule sets and all routing stay in the traffic Box.
func splitLocalIngress(raw []byte) (string, []byte, error) {
	var cfg map[string]json.RawMessage
	if json.Unmarshal(raw, &cfg) != nil || len(cfg["inbounds"]) == 0 {
		return "", nil, tunProfile
	}
	inputs := cfg["inbounds"]
	delete(cfg, "inbounds")
	data, err := json.Marshal(cfg)
	return string(data), inputs, err
}

func localVPNIdentity(vpn *config.Line, username, password string) (string, error) {
	if strings.TrimSpace(username) == "" || password == "" {
		return "", errors.New("VPN login required")
	}
	line := *vpn
	line.VPNUsername = username
	line.VPNPassword = password
	return lineRuntimeIdentity(&config.Profile{ID: "local-company"}, &line)
}

func (l *Libbox) startLocalAutomatic(raw []byte, vpn *config.Line, username, password string) error {
	policy, template, err := splitLocalIngress(raw)
	if err != nil {
		return err
	}
	inputs, err := jsonext.UnmarshalExtendedContext[[]option.Inbound](boxContext(context.Background()), template)
	if err != nil || (len(inputs) != 1 && len(inputs) != 2) || inputs[len(inputs)-1].Type != "mixed" || (len(inputs) == 2 && inputs[0].Type != "tun") {
		return tunProfile
	}
	// The new engine is private until its listeners start. Native flow mode
	// provides the same atomic generation swap used by packet ingress.
	l.nativeFlowIngress = true
	if vpn != nil {
		identity, err := localVPNIdentity(vpn, username, password)
		if err != nil {
			return err
		}
		if err = l.StartResolvedWithInsecureAndRuntimeIdentity(vpn.VPNServer, "", username, password, false, identity, policy); err != nil {
			return err
		}
	} else if err = l.StartStandalone(policy); err != nil {
		return err
	}
	p := l.packetIngress
	p.template = template
	registry := inboundRegistry()
	inbound.Register[option.HTTPMixedInboundOptions](registry, "mixed", func(ctx context.Context, router adapter.Router, logger log.ContextLogger, tag string, opts option.HTTPMixedInboundOptions) (adapter.Inbound, error) {
		return mixed.NewInbound(ctx, &packetIngressRouter{router, p}, logger, tag, opts)
	})
	if err = p.startShell(l.platform, inputs, registry); err != nil {
		_ = l.Stop()
		return err
	}
	return nil
}

// The host rechecks the network and the survey ticket before committing.
// A stale or failed candidate never owns a listener or changes the utun.
func (l *Libbox) PrepareLocalScenario(directory, scene, dnsJSON, country, nodeJSON, username, password, underlay string, port int, tunnel, office bool) error {
	overlay, err := automaticOverlay(country, nodeJSON, office)
	if err != nil {
		return err
	}
	var raw []byte
	var vpn *config.Line
	if tunnel {
		raw, vpn, err = localTunProfile(directory, scene, dnsJSON, overlay, port, false, underlay)
	} else {
		raw, vpn, err = localCompanyProfile(directory, scene, dnsJSON, overlay, port)
	}
	if err != nil {
		return err
	}
	current, err := engine.DetectUnderlayInterface(context.Background())
	if err != nil || current != underlay {
		return tunNetwork
	}
	return l.prepareLocalPolicy(raw, vpn, username, password, underlay)
}

func (l *Libbox) prepareLocalPolicy(raw []byte, vpn *config.Line, username, password, underlay string) error {
	policy, template, err := splitLocalIngress(raw)
	if err != nil {
		return err
	}
	l.mu.Lock()
	valid := l.nativeFlowIngress && l.packetIngress != nil && bytes.Equal(l.packetIngress.template, template)
	l.mu.Unlock()
	if !valid {
		return tunProfile
	}
	snapshots, index, err := localInterfaces(underlay)
	if err != nil {
		return err
	}
	interfaces, err := json.Marshal(snapshots)
	if err != nil {
		return err
	}
	if vpn == nil {
		return l.PrepareSwitch(policy, "", string(interfaces), underlay, index)
	}
	identity, err := localVPNIdentity(vpn, username, password)
	if err != nil {
		return err
	}
	return l.PrepareSwitchWithAnyConnectAndLineID(vpn.VPNServer, "", username, password, false, vpn.ID, identity, policy, string(interfaces), underlay, index)
}
