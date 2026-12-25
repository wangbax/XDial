//go:build darwin && !ios

package libbox

import (
	"context"
	"encoding/json"
	"errors"
	"net/netip"
	"net/url"
	"strconv"
	"strings"

	"github.com/kafeifei/xdial/core/config"
	"github.com/kafeifei/xdial/core/engine"
	"github.com/kafeifei/xdial/core/seedcheck"
)

// LocalWorkspace is an immutable snapshot shared by the dashboard, the
// loopback/TUN compilers and automatic handovers. No credentials go to disk.
type LocalWorkspace struct {
	profile *config.Profile
	choices string
}

type workspaceRule struct {
	ID      string   `json:"id"`
	Name    string   `json:"name"`
	Domains []string `json:"domains,omitempty"`
	CIDRs   []string `json:"cidrs,omitempty"`
}
type workspaceDocument struct {
	Lines     []config.Line     `json:"lines"`
	Scenarios []config.Scenario `json:"scenarios"`
	Regions   map[string]string `json:"regions"`
	Preferred string            `json:"preferred"`
	Rules     []workspaceRule   `json:"rules,omitempty"`
	Custom    []workspaceRule   `json:"custom,omitempty"`
}

func workspaceSeed(directory string, previews map[string]companyMatcher) (*seedcheck.Seed, error) {
	if directory != "" {
		return readCompanySeed(directory, previews)
	}
	return &seedcheck.Seed{Profile: &config.Profile{ID: "personal", ActiveScenarioID: "default",
		Lines:     []config.Line{{ID: "direct", Type: config.LineTypeDirect, Name: "直连", Enabled: true}},
		Scenarios: []config.Scenario{{ID: "default", Name: "默认场景", DefaultLineID: "direct"}},
	}, Regions: map[string]string{"*": "default"}}, nil
}

// Only the bundled rules' names and stable IDs are editable references.
// Never expose a resolved local file path or accept a caller-supplied SRS.
func LocalWorkspaceTemplate(directory string) (string, error) {
	seed, err := workspaceSeed(directory, nil)
	if err != nil {
		return "", err
	}
	p := seed.Profile
	d := workspaceDocument{Lines: p.Lines, Scenarios: p.Scenarios, Regions: seed.Regions, Preferred: p.ActiveScenarioID}
	for _, r := range p.RuleSets {
		d.Rules = append(d.Rules, workspaceRule{ID: r.ID, Name: r.Name})
	}
	b, err := json.Marshal(d)
	return string(b), err
}

func validLocalVPNServer(server string) bool {
	if server == "" || strings.ContainsAny(server, " /?#@\\\t\n\r") {
		return false
	}
	u, err := url.Parse("https://" + server)
	if err != nil || u.Hostname() == "" || strings.HasSuffix(server, ":") {
		return false
	}
	if port := u.Port(); port != "" {
		n, err := strconv.Atoi(port)
		if err != nil || n < 1 || n > 65535 {
			return false
		}
	}
	_, err = config.LocalProxyProfile(config.Line{Type: config.LineTypeSOCKS, Enabled: true, SOCKSServer: u.Hostname(), SOCKSPort: 443})
	return err == nil
}

func NewLocalWorkspace(directory, document string) (*LocalWorkspace, error) {
	previews := make(map[string]companyMatcher)
	seed, err := workspaceSeed(directory, previews)
	if err != nil {
		return nil, err
	}
	var d workspaceDocument
	if len(document) > 4<<20 || json.Unmarshal([]byte(document), &d) != nil || len(d.Scenarios) == 0 {
		return nil, errCompanyPreset
	}
	p := seed.Profile
	// Rebuild lines from a narrow allow-list. In particular no native options,
	// VPN login, subscriptions or insecure certificate overrides are imported.
	original := *p
	p.Lines = nil
	direct := false
	for _, input := range d.Lines {
		if input.ID == "" || input.ID == "local" || p.FindLine(input.ID) != nil || strings.TrimSpace(input.Name) == "" {
			return nil, errCompanyPreset
		}
		l := config.Line{ID: input.ID, Name: input.Name, Type: input.Type, Enabled: true}
		switch l.Type {
		case config.LineTypeDirect:
			base := original.FindLine(l.ID)
			if direct || base == nil || base.Type != l.Type {
				return nil, errCompanyPreset
			}
			direct = true
		case config.LineTypeVPN:
			base := original.FindLine(l.ID)
			if (base == nil || base.Type != l.Type || base.VPNServer != input.VPNServer) && !validLocalVPNServer(input.VPNServer) {
				return nil, errors.New("请输入有效的 VPN 主机和可选端口")
			}
			l.VPNServer = input.VPNServer
		case config.LineTypeSOCKS:
			if !strings.HasPrefix(l.ID, "managed-") {
				return nil, errCompanyPreset
			}
			if _, err := config.LocalProxyProfile(input); err != nil {
				return nil, errors.New("SOCKS5 地址、端口或认证信息无效")
			}
			l.SOCKSServer, l.SOCKSPort, l.SOCKSUsername, l.SOCKSPassword = input.SOCKSServer, input.SOCKSPort, input.SOCKSUsername, input.SOCKSPassword
		default:
			return nil, errCompanyPreset
		}
		p.Lines = append(p.Lines, l)
	}
	if !direct {
		return nil, errCompanyPreset
	}
	for _, r := range d.Custom {
		if r.ID == "" || strings.TrimSpace(r.Name) == "" || p.FindRuleSet(r.ID) != nil || len(r.Domains)+len(r.CIDRs) == 0 {
			return nil, errors.New("自定义规则需要名称和匹配条件")
		}
		for _, v := range r.CIDRs {
			if _, err := netip.ParsePrefix(v); err != nil {
				return nil, errors.New("请使用有效的 CIDR 网段")
			}
		}
		for _, v := range r.Domains {
			if _, err := config.LocalProxyProfile(config.Line{Type: config.LineTypeSOCKS, Enabled: true, SOCKSServer: v, SOCKSPort: 443}); err != nil {
				return nil, errors.New("请输入域名后缀，不含协议或通配符")
			}
			if _, err := netip.ParseAddr(v); err == nil {
				return nil, errors.New("IP 地址请使用 CIDR 网段")
			}
		}
		rule := config.RuleSet{ID: r.ID, Name: r.Name, Type: config.RuleSetTypeManual, Domains: r.Domains, CIDRs: r.CIDRs, Enabled: true}
		previews[r.ID] = previewMatcher(&rule, nil)
		p.RuleSets = append(p.RuleSets, rule)
	}
	p.Scenarios = d.Scenarios
	p.ActiveScenarioID = d.Preferred
	ids := map[string]bool{}
	wifi := map[string]bool{}
	for _, s := range p.Scenarios {
		if s.ID == "" || ids[s.ID] || strings.TrimSpace(s.Name) == "" || len(s.MatchOrder) != 0 || s.DefaultSubscriptionID != "" {
			return nil, errCompanyPreset
		}
		ids[s.ID] = true
		for _, ssid := range s.MatchSSIDs {
			if ssid == "" || wifi[ssid] {
				return nil, errors.New("同一 Wi-Fi 只能匹配一个场景")
			}
			wifi[ssid] = true
		}
		exits := []string{s.DefaultLineID}
		rules := map[string]bool{}
		for _, b := range s.Bindings {
			r := p.FindRuleSet(b.RuleSetID)
			if r == nil || !r.Enabled || rules[b.RuleSetID] || b.SubscriptionID != "" || len(b.ConditionIDs) != 0 {
				return nil, errors.New("场景规则重复或不可用")
			}
			rules[b.RuleSetID] = true
			exits = append(exits, b.LineID)
		}
		vpn := ""
		for _, id := range exits {
			line := p.FindLine(id)
			if line == nil {
				return nil, errors.New("请先替换场景引用的线路")
			}
			if line.Type == config.LineTypeVPN {
				if vpn != "" && vpn != id {
					return nil, errors.New("同一场景只能使用一条公司 VPN")
				}
				vpn = id
			}
		}
	}
	if !ids[d.Preferred] {
		return nil, errCompanyPreset
	}
	for code, id := range d.Regions {
		if !ids[id] || code != "*" && (len(code) != 2 || code[0] < 'A' || code[0] > 'Z' || code[1] < 'A' || code[1] > 'Z') {
			return nil, errors.New("地区需要两位大写代码或 *")
		}
	}
	seed.Regions = d.Regions
	choices, err := companyChoices(seed, previews)
	if err != nil {
		return nil, err
	}
	return &LocalWorkspace{profile: p, choices: choices}, nil
}

func (w *LocalWorkspace) Choices() string { return w.choices }

// A single scenario uses at most one VPN session. Do not give a different
// scene's gateway or unused SOCKS credentials to the generator.
func (w *LocalWorkspace) active(scene string) (*config.Profile, error) {
	p := *w.profile
	p.ActiveScenarioID = scene
	s := p.ActiveScenario()
	if s == nil {
		return nil, errCompanyPreset
	}
	used := map[string]bool{s.DefaultLineID: true}
	for _, b := range s.Bindings {
		used[b.LineID] = true
	}
	p.Lines = nil
	for _, l := range w.profile.Lines {
		if used[l.ID] || l.Type == config.LineTypeDirect {
			p.Lines = append(p.Lines, l)
		}
	}
	p.Scenarios = []config.Scenario{*s}
	return &p, nil
}

func (w *LocalWorkspace) compile(scene, dnsJSON, region, overlay, underlay string, port int, automatic, office bool) ([]byte, *config.Line, error) {
	p, err := w.active(scene)
	if err != nil {
		return nil, nil, err
	}
	var dns []string
	if json.Unmarshal([]byte(dnsJSON), &dns) != nil {
		return nil, nil, errCompanyPreset
	}
	if automatic {
		overlay, err = automaticOverlay(region, overlay, office)
		if err != nil {
			return nil, nil, err
		}
	}
	var ai *config.Profile
	if overlay != "" {
		ai, err = config.ParseProfile([]byte(overlay))
		if err != nil {
			return nil, nil, tunProfile
		}
	}
	var raw []byte
	if underlay == "" {
		raw, err = config.GenerateLocalCompany(p, ai, port, dns)
	} else {
		raw, err = config.GenerateLocalTUN(p, ai, port, dns, underlay)
	}
	if err != nil {
		return nil, nil, tunProfile
	}
	return raw, p.ActiveVPNLine(), nil
}

func (w *LocalWorkspace) StartProxy(scene, dns, region, overlay, username, password string, port int, automatic, office bool) (*Libbox, error) {
	raw, vpn, err := w.compile(scene, dns, region, overlay, "", port, automatic, office)
	if err != nil {
		return nil, err
	}
	if !automatic {
		return startLoopback(raw, vpn, username, password)
	}
	l := newLocalEngine()
	l.platform.kernelRoutedUnderlay = true
	if err := l.startLocalAutomatic(raw, vpn, username, password); err != nil {
		return nil, err
	}
	return l, nil
}
func (w *LocalWorkspace) StartTunnel(scene, dns, region, overlay, username, password, expected string, port int, office bool) (*LocalTunnel, error) {
	underlay, err := engine.DetectUnderlayInterface(context.Background())
	if err != nil || underlay == "" || expected != "" && underlay != expected {
		return nil, tunNetwork
	}
	raw, vpn, err := w.compile(scene, dns, region, overlay, underlay, port, expected != "", office)
	if err != nil {
		return nil, err
	}
	return openConfiguredTunnel(raw, vpn, username, password, underlay, expected)
}
func (w *LocalWorkspace) Prepare(l *Libbox, scene, dns, region, node, username, password, underlay string, port int, tunnel, office bool) error {
	current, err := engine.DetectUnderlayInterface(context.Background())
	if err != nil || l == nil || current != underlay || underlay == "" {
		return tunNetwork
	}
	bind := ""
	if tunnel {
		bind = underlay
	}
	raw, vpn, err := w.compile(scene, dns, region, node, bind, port, true, office)
	if err != nil {
		return err
	}
	return l.prepareLocalPolicy(raw, vpn, username, password, underlay)
}
