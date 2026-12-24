//go:build darwin && !ios

package libbox

import (
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/kafeifei/xdial/core/config"
	"github.com/kafeifei/xdial/core/seedcheck"
)

var errCompanyPreset = errors.New("company preset or offline rules are unavailable")

// Do not accept arbitrary VPN endpoints from an imported proxy profile. The
// company bundle is read independently and never contains user credentials.
func loadCompanyPreset(dir string) (*config.Profile, error) {
	seed, err := loadCompanySeed(dir)
	if err != nil {
		return nil, err
	}
	return seed.Profile, nil
}

func loadCompanySeed(dir string) (*seedcheck.Seed, error) {
	return readCompanySeed(dir, nil)
}

func readCompanySeed(dir string, previews map[string]companyMatcher) (*seedcheck.Seed, error) {
	if !filepath.IsAbs(dir) {
		return nil, errCompanyPreset
	}
	data, err := os.ReadFile(filepath.Join(dir, "Seed.json"))
	if err != nil || len(data) > 4<<20 {
		return nil, errCompanyPreset
	}
	seed, err := seedcheck.Load(data)
	if err != nil || !seed.Mobile || len(seed.Profile.Scenarios) == 0 {
		return nil, errCompanyPreset
	}
	p := seed.Profile
	rulesDir := filepath.Join(dir, "RuleSets")
	index, err := os.ReadFile(filepath.Join(rulesDir, "manifest.json"))
	var manifest map[string]string
	if err != nil || json.Unmarshal(index, &manifest) != nil {
		return nil, errCompanyPreset
	}
	for i := range p.RuleSets {
		r := &p.RuleSets[i]
		if r.Type != config.RuleSetTypeURL {
			if previews != nil {
				previews[r.ID] = previewMatcher(r, nil)
			}
			continue
		}
		name := manifest[r.URL]
		if filepath.Base(name) != name || !strings.HasSuffix(name, ".srs") {
			return nil, errCompanyPreset
		}
		path := filepath.Join(rulesDir, name)
		content, kind, _, err := readValidatedNERuleSet(path, "binary", maxNERuleSetBytes)
		if err != nil || kind == config.RuleSetMatchUnknown {
			return nil, errCompanyPreset
		}
		r.URL = "file://" + path
		r.Format = "binary"
		r.RuntimeMatchKind = kind
		if previews != nil {
			previews[r.ID] = previewMatcher(r, content)
		}
	}
	if line := p.VPNLine(); line == nil || line.VPNServer == "" || !line.Enabled || line.VPNUsername != "" || line.VPNPassword != "" {
		return nil, errCompanyPreset
	}
	return seed, nil
}

func CompanyScenarios(directory string) (string, error) {
	previews := make(map[string]companyMatcher)
	seed, err := readCompanySeed(directory, previews)
	if err != nil {
		return "", err
	}
	return companyChoices(seed, previews)
}

func companyChoices(seed *seedcheck.Seed, previews map[string]companyMatcher) (string, error) {
	p := seed.Profile
	selected := p.ActiveScenarioID
	defer func() { p.ActiveScenarioID = selected }()
	var choices []map[string]any
	for _, s := range p.Scenarios {
		p.ActiveScenarioID = s.ID
		var regions []string
		for code, id := range seed.Regions {
			if id == s.ID {
				regions = append(regions, code)
			}
		}
		slices.Sort(regions)
		var vpnID string
		if vpn := p.ActiveVPNLine(); vpn != nil {
			vpnID = vpn.ID
		}
		choices = append(choices, map[string]any{
			"vpnID": vpnID,
			"id":    s.ID, "name": s.Name, "vpn": p.ActiveVPNLine() != nil,
			"preferred": selected == s.ID, "rules": len(s.Bindings),
			"ssids": s.MatchSSIDs, "regions": regions,
			"defaultOutbound": companyExit(p, s.DefaultLineID),
			"services":        previewServices(p, s, previews),
		})
	}
	raw, err := json.Marshal(choices)
	return string(raw), err
}

func StartMyIPProxy(profileJSON string, port int) (*Libbox, error) {
	p, err := config.ParseProfile([]byte(profileJSON))
	if err != nil || p.ActiveScenario() == nil {
		return nil, errors.New("invalid MyIP profile")
	}
	p.ActiveScenario().Bindings = nil
	p.ActiveScenario().DefaultLineID = "local"
	raw, err := config.GenerateLocalProxy(p, port)
	if err != nil {
		return nil, err
	}
	return startLoopback(raw, nil, "", "")
}

// StartCompanyProxy starts the existing in-process AnyConnect runtime only
// for a scenario that needs it. No VPN authentication is attempted at launch.
func StartCompanyProxy(directory, scenarioID, systemDNSJSON, aiJSON, username, password string, port int) (*Libbox, error) {
	raw, vpn, err := localCompanyProfile(directory, scenarioID, systemDNSJSON, aiJSON, port)
	if err != nil {
		return nil, err
	}
	return startLoopback(raw, vpn, username, password)
}

func localCompanyProfile(directory, scenarioID, systemDNSJSON, aiJSON string, port int) ([]byte, *config.Line, error) {
	p, err := loadCompanyPreset(directory)
	if err != nil {
		return nil, nil, err
	}
	p.ActiveScenarioID = scenarioID
	var dns []string
	if json.Unmarshal([]byte(systemDNSJSON), &dns) != nil || p.ActiveScenario() == nil {
		return nil, nil, errCompanyPreset
	}
	var ai *config.Profile
	if aiJSON != "" {
		ai, err = config.ParseProfile([]byte(aiJSON))
		if err != nil {
			return nil, nil, errors.New("invalid AI profile")
		}
	}
	raw, err := config.GenerateLocalCompany(p, ai, port, dns)
	if err != nil {
		return nil, nil, errors.New("company scenario could not be prepared")
	}
	return raw, p.ActiveVPNLine(), nil
}

func startLoopback(raw []byte, vpn *config.Line, username, password string) (*Libbox, error) {
	engine := newLocalEngine()
	engine.platform.kernelRoutedUnderlay = true
	if vpn != nil {
		if strings.TrimSpace(username) == "" || password == "" {
			return nil, errors.New("VPN login required")
		}
		if err := engine.Start(vpn.VPNServer, username, password, string(raw)); err != nil {
			return nil, errors.New("company VPN connection failed")
		}
	} else if err := engine.StartStandalone(string(raw)); err != nil {
		return nil, errors.New("local listener unavailable")
	}
	return engine, nil
}

func (l *Libbox) CompanyVPNReady() bool {
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.running && l.activeAnyConnectCapability != nil && l.activeAnyConnectCapability.available()
}
