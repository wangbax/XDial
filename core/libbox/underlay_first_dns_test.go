//go:build with_gvisor && !windows

package libbox

import (
	"context"
	"encoding/json"
	"net"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/kafeifei/xdial/core/config"
	box "github.com/sagernet/sing-box"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/option"
	"github.com/sagernet/sing/service"

	mDNS "github.com/miekg/dns"
)

const (
	testCNAddress       = "198.51.100.10"
	testCNAddress6      = "2001:db8:c::10"
	testOverseasAddress = "203.0.113.20"
	testOfficeCNAddress = "198.51.100.200"
	testCompanyAddress  = "203.0.113.99"
)

// recordingDNS is a loopback resolver that remembers which names it was asked.
type recordingDNS struct {
	port    int
	mu      sync.Mutex
	queries map[string]int
}

func startRecordingDNS(t *testing.T, answer func(name string, qtype uint16) (addresses []string, rcode int, respond bool)) *recordingDNS {
	t.Helper()
	conn, err := net.ListenPacket("udp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	recorder := &recordingDNS{port: conn.LocalAddr().(*net.UDPAddr).Port, queries: map[string]int{}}
	server := &mDNS.Server{PacketConn: conn, Handler: mDNS.HandlerFunc(func(w mDNS.ResponseWriter, request *mDNS.Msg) {
		question := request.Question[0]
		name := strings.TrimSuffix(question.Name, ".")
		recorder.mu.Lock()
		recorder.queries[name]++
		recorder.mu.Unlock()
		addresses, rcode, respond := answer(name, question.Qtype)
		if !respond {
			return
		}
		response := new(mDNS.Msg)
		response.SetRcode(request, rcode)
		for _, address := range addresses {
			ip := net.ParseIP(address)
			switch {
			case question.Qtype == mDNS.TypeA && ip.To4() != nil:
				response.Answer = append(response.Answer, &mDNS.A{
					Hdr: mDNS.RR_Header{Name: question.Name, Rrtype: mDNS.TypeA, Class: mDNS.ClassINET, Ttl: 60}, A: ip})
			case question.Qtype == mDNS.TypeAAAA && ip.To4() == nil:
				response.Answer = append(response.Answer, &mDNS.AAAA{
					Hdr: mDNS.RR_Header{Name: question.Name, Rrtype: mDNS.TypeAAAA, Class: mDNS.ClassINET, Ttl: 60}, AAAA: ip})
			}
		}
		_ = w.WriteMsg(response)
	})}
	go func() { _ = server.ActivateAndServe() }()
	t.Cleanup(func() { _ = server.Shutdown() })
	return recorder
}

func (r *recordingDNS) count(name string) int {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.queries[name]
}

// startGeneratedDNS runs the generated DNS rules in the real sing-box router,
// with the tagged resolvers served from the given loopback ports.
func startGeneratedDNS(t *testing.T, raw []byte, resolverPorts map[string]int) (context.Context, adapter.DNSRouter) {
	t.Helper()
	var generated struct {
		DNS   map[string]any `json:"dns"`
		Route struct {
			RuleSets []map[string]any `json:"rule_set"`
		} `json:"route"`
	}
	if err := json.Unmarshal(raw, &generated); err != nil {
		t.Fatal(err)
	}
	// Keep the generated rules; point only the two resolvers and the rule files
	// at loopback fixtures.
	replaced := 0
	for index, item := range generated.DNS["servers"].([]any) {
		tag, _ := item.(map[string]any)["tag"].(string)
		if port, ok := resolverPorts[tag]; ok {
			generated.DNS["servers"].([]any)[index] = map[string]any{
				"type": "udp", "tag": tag, "server": "127.0.0.1", "server_port": port}
			replaced++
		}
	}
	if replaced != len(resolverPorts) {
		t.Fatalf("generated DNS servers do not contain both resolvers: %v", generated.DNS["servers"])
	}
	ruleFiles := map[string]string{
		"ruleset-cn-domains":       `{"version":1,"rules":[{"domain_suffix":["cn-site.test"]}]}`,
		"ruleset-overseas-domains": `{"version":1,"rules":[{"domain_suffix":["overseas-site.test"]}]}`,
		"ruleset-cn-ips":           `{"version":1,"rules":[{"ip_cidr":["198.51.100.0/24","2001:db8:c::/48"]}]}`,
	}
	var ruleSets []map[string]any
	for tag, content := range ruleFiles {
		path := filepath.Join(t.TempDir(), tag+".json")
		if err := os.WriteFile(path, []byte(content), 0o600); err != nil {
			t.Fatal(err)
		}
		ruleSets = append(ruleSets, map[string]any{"type": "local", "tag": tag, "format": "source", "path": path})
	}
	testConfig, err := json.Marshal(map[string]any{
		"dns":       generated.DNS,
		"outbounds": []any{map[string]any{"type": "direct", "tag": "direct"}},
		"route":     map[string]any{"rule_set": ruleSets, "final": "direct"},
	})
	if err != nil {
		t.Fatal(err)
	}

	ctx := boxContext(context.Background())
	var options option.Options
	if err := options.UnmarshalJSONContext(ctx, testConfig); err != nil {
		t.Fatal(err)
	}
	instance, err := box.New(box.Options{Context: ctx, Options: options})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = instance.Close() })
	if err := instance.Start(); err != nil {
		t.Fatal(err)
	}
	return ctx, service.FromContext[adapter.DNSRouter](ctx)
}

// TestUnderlayFirstDNSKeepsCNNamesOffCompanyResolver drives the real sing-box
// DNS router with generated rules: a name in a Direct domain list, or one whose
// Underlay answer is in a Direct IP list, must never reach the company resolver.
func TestUnderlayFirstDNSKeepsCNNamesOffCompanyResolver(t *testing.T) {
	underlay := startRecordingDNS(t, func(name string, _ uint16) ([]string, int, bool) {
		switch name {
		case "listed.cn-site.test", "unlisted-cn.test", "hijacked.overseas-site.test":
			return []string{testCNAddress}, mDNS.RcodeSuccess, true
		case "office-owned.test":
			return []string{testOfficeCNAddress}, mDNS.RcodeSuccess, true
		case "unlisted-cn6.test":
			return []string{testCNAddress, testCNAddress6}, mDNS.RcodeSuccess, true
		case "unlisted-overseas.test":
			return []string{testOverseasAddress}, mDNS.RcodeSuccess, true
		case "forged-private.test":
			return []string{"10.1.2.3"}, mDNS.RcodeSuccess, true
		case "silent.test":
			return nil, 0, false
		}
		return nil, mDNS.RcodeNameError, true
	})
	company := startRecordingDNS(t, func(string, uint16) ([]string, int, bool) {
		return []string{testCompanyAddress, "2001:db8:ffff::99"}, mDNS.RcodeSuccess, true
	})

	urlRule := func(id string, kind config.RuleSetMatchKind) config.RuleSet {
		return config.RuleSet{ID: id, Type: config.RuleSetTypeURL, Enabled: true, Format: "source",
			URL: "https://rules.example/" + id + ".json", RuntimeMatchKind: kind}
	}
	profile := &config.Profile{
		ID: "underlay-first",
		Lines: []config.Line{
			{ID: "direct", Type: config.LineTypeDirect, Enabled: true},
			{ID: "office", Type: config.LineTypeVPN, Enabled: true, VPNServer: "vpn.example.com"},
		},
		RuleSets: []config.RuleSet{
			{ID: "intranet", Type: config.RuleSetTypeManual, Enabled: true, Domains: []string{"corp.test"}, CIDRs: []string{"10.0.0.0/8", testOfficeCNAddress + "/32"}},
			urlRule("cn-domains", config.RuleSetMatchDomain),
			urlRule("overseas-domains", config.RuleSetMatchDomain),
			urlRule("cn-ips", config.RuleSetMatchIP),
		},
		Scenarios: []config.Scenario{{
			ID: "cn",
			Bindings: []config.RuleBinding{
				{RuleSetID: "intranet", LineID: "office"},
				{RuleSetID: "cn-domains", LineID: "direct"},
				{RuleSetID: "overseas-domains", LineID: "office"},
				{RuleSetID: "cn-ips", LineID: "direct"},
			},
			DefaultLineID: "office",
		}},
		ActiveScenarioID: "cn",
	}
	raw, err := config.GenerateSingBoxFor(profile, 0, "", config.PlatformNE, t.TempDir())
	if err != nil {
		t.Fatal(err)
	}

	ctx, router := startGeneratedDNS(t, raw, map[string]int{"xdial-direct-dns": underlay.port, "xdial-anyconnect-dns": company.port})

	tests := []struct {
		label, name  string
		qtype        uint16
		want         string // expected address, empty for no address
		wantUnderlay bool
		wantCompany  bool
	}{
		{"listed CN domain", "listed.cn-site.test", mDNS.TypeA, testCNAddress, true, false},
		{"unlisted name on a CN address", "unlisted-cn.test", mDNS.TypeA, testCNAddress, true, false},
		{"its missing IPv6 address", "unlisted-cn.test", mDNS.TypeAAAA, "", true, false},
		{"unlisted name on a CN IPv6 address", "unlisted-cn6.test", mDNS.TypeAAAA, testCNAddress6, true, false},
		{"HTTPS record of an unlisted name", "https-only.test", mDNS.TypeHTTPS, "", false, false},
		{"unlisted overseas name", "unlisted-overseas.test", mDNS.TypeA, testCompanyAddress, true, true},
		{"CN address an earlier rule gives to the company", "office-owned.test", mDNS.TypeA, testCompanyAddress, true, true},
		{"private answer", "forged-private.test", mDNS.TypeA, testCompanyAddress, true, true},
		{"name unknown to the Underlay", "missing.test", mDNS.TypeA, testCompanyAddress, true, true},
		{"silent Underlay resolver", "silent.test", mDNS.TypeA, testCompanyAddress, true, true},
		{"listed overseas name hijacked to a CN address", "hijacked.overseas-site.test", mDNS.TypeA, testCompanyAddress, false, true},
		{"intranet name", "host.corp.test", mDNS.TypeA, testCompanyAddress, false, true},
		{"intranet IPv6 on the IPv4-only Line", "host6.corp.test", mDNS.TypeAAAA, "", false, false},
	}
	for _, test := range tests {
		t.Run(test.label, func(t *testing.T) {
			beforeUnderlay, beforeCompany := underlay.count(test.name), company.count(test.name)
			query := new(mDNS.Msg)
			query.SetQuestion(test.name+".", test.qtype)
			started := time.Now()
			response, err := router.Exchange(ctx, query, adapter.DNSQueryOptions{})
			if err != nil {
				t.Fatal(err)
			}
			if elapsed := time.Since(started); elapsed > 4*time.Second {
				t.Fatalf("answer took %v", elapsed)
			}
			var got []string
			for _, record := range response.Answer {
				switch record := record.(type) {
				case *mDNS.A:
					got = append(got, record.A.String())
				case *mDNS.AAAA:
					got = append(got, record.AAAA.String())
				}
			}
			if strings.Join(got, ",") != test.want {
				t.Errorf("answer = %v, want %q", got, test.want)
			}
			if asked := underlay.count(test.name) > beforeUnderlay; asked != test.wantUnderlay {
				t.Errorf("asked the Underlay resolver = %v, want %v", asked, test.wantUnderlay)
			}
			if asked := company.count(test.name) > beforeCompany; asked != test.wantCompany {
				t.Errorf("asked the company resolver = %v, want %v", asked, test.wantCompany)
			}
		})
	}
}

// TestUnderlayFirstDNSHidesAddressesDirectCannotReach covers a Mac whose own
// network has no IPv6 while the default Line does: the CN IPv6 address must not
// be returned, and the name must still stay off the default Line's resolver.
func TestUnderlayFirstDNSHidesAddressesDirectCannotReach(t *testing.T) {
	underlay := startRecordingDNS(t, func(name string, _ uint16) ([]string, int, bool) {
		if name == "cn.test" {
			return []string{testCNAddress, testCNAddress6}, mDNS.RcodeSuccess, true
		}
		return []string{testOverseasAddress}, mDNS.RcodeSuccess, true
	})
	company := startRecordingDNS(t, func(string, uint16) ([]string, int, bool) {
		return []string{testCompanyAddress, "2001:db8:ffff::99"}, mDNS.RcodeSuccess, true
	})
	profile := &config.Profile{
		ID: "underlay-first-mac",
		Lines: []config.Line{
			{ID: "direct", Type: config.LineTypeDirect, Enabled: true},
			{ID: "office", Type: config.LineTypeVPN, Enabled: true, VPNServer: "vpn.example.com"},
		},
		RuleSets: []config.RuleSet{{ID: "cn-ips", Type: config.RuleSetTypeURL, Enabled: true, Format: "source",
			URL: "https://rules.example/cn-ips.json", RuntimeMatchKind: config.RuleSetMatchIP}},
		Scenarios: []config.Scenario{{ID: "cn", DefaultLineID: "office",
			Bindings: []config.RuleBinding{{RuleSetID: "cn-ips", LineID: "direct"}}}},
		ActiveScenarioID: "cn",
	}
	raw, err := config.GenerateSingBoxTransparentProxyWithLineCapabilities(
		profile, 29876, "user", "password", t.TempDir(), "en0", []string{"192.0.2.53"},
		config.TransparentProxyLineCapabilities{
			"direct": {IPv4Available: true},
			"office": {IPv4Available: true, IPv6Available: true},
		})
	if err != nil {
		t.Fatal(err)
	}
	var generated struct {
		DNS struct {
			Final string `json:"final"`
		} `json:"dns"`
	}
	if err := json.Unmarshal(raw, &generated); err != nil {
		t.Fatal(err)
	}
	ctx, router := startGeneratedDNS(t, raw, map[string]int{
		config.TransparentNativeDNSTag: underlay.port, generated.DNS.Final: company.port})
	for _, test := range []struct {
		name        string
		qtype       uint16
		want        string
		wantCompany bool
	}{
		{"cn.test", mDNS.TypeA, testCNAddress, false},
		{"cn.test", mDNS.TypeAAAA, "", false},
		{"overseas.test", mDNS.TypeAAAA, "2001:db8:ffff::99", true},
	} {
		before := company.count(test.name)
		query := new(mDNS.Msg)
		query.SetQuestion(test.name+".", test.qtype)
		response, err := router.Exchange(ctx, query, adapter.DNSQueryOptions{})
		if err != nil {
			t.Fatal(err)
		}
		got := ""
		for _, record := range response.Answer {
			switch record := record.(type) {
			case *mDNS.A:
				got += record.A.String()
			case *mDNS.AAAA:
				got += record.AAAA.String()
			}
		}
		if asked := company.count(test.name) > before; got != test.want || asked != test.wantCompany {
			t.Errorf("%s %s = %q, asked the company resolver %v; want %q, %v",
				test.name, mDNS.TypeToString[test.qtype], got, asked, test.want, test.wantCompany)
		}
	}
}
