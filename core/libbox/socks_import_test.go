package libbox

import (
	"encoding/base64"
	"encoding/json"
	"strings"
	"testing"

	"github.com/kafeifei/xdial/core/config"
)

func TestSOCKS5ImportAndRedaction(t *testing.T) {
	const address = "proxy.example:1080"
	const credentials = "sample-account:sample-pass"
	for name, src := range map[string]string{
		"xray":     `{"outbounds":[{"protocol":"socks","tag":"proxy","settings":{"address":"proxy.example","port":1080,"user":"sample-account","pass":"sample-pass"},"streamSettings":{"network":"tcp"}},{"protocol":"freedom"}]}`,
		"v2ray":    `{"outbounds":[{"protocol":"socks","settings":{"servers":[{"address":"proxy.example","port":"1080","users":[{"user":"sample-account","pass":"sample-pass"}]}]}}]}`,
		"sing-box": `{"outbounds":[{"type":"socks","tag":"proxy","server":"proxy.example","server_port":1080,"version":"5","username":"sample-account","password":"sample-pass"}]}`,
		"url":      "socks5://" + credentials + "@" + address + "#Test",
		"share":    "socks://" + base64.RawURLEncoding.EncodeToString([]byte(credentials)) + "@" + address,
		"legacy":   "socks://" + base64.StdEncoding.EncodeToString([]byte(credentials+"@"+address)),
	} {
		t.Run(name, func(t *testing.T) {
			encoded, err := ImportProfile(src, "ai-split", "source", true)
			if err != nil {
				t.Fatal(err)
			}
			var p config.Profile
			if err = json.Unmarshal([]byte(encoded), &p); err != nil {
				t.Fatal(err)
			}
			var proxy *config.Line
			for i := range p.Lines {
				if p.Lines[i].Type == config.LineTypeSOCKS {
					proxy = &p.Lines[i]
				}
			}
			if proxy == nil || proxy.SOCKSServer != "proxy.example" || proxy.SOCKSPort != 1080 || proxy.SOCKSUsername+":"+proxy.SOCKSPassword != credentials {
				t.Fatal("lost SOCKS5 fields")
			}
			identity, err := lineRuntimeIdentity(&p, proxy)
			if err != nil {
				t.Fatal(err)
			}
			proxy.SOCKSPassword += "x"
			changed, _ := lineRuntimeIdentity(&p, proxy)
			if changed == identity {
				t.Fatal("credential change reused a previous runtime")
			}
			exported, err := ExportProfile(encoded)
			if err != nil || strings.Contains(exported, "sample-") {
				t.Fatal("unsafe or failed export")
			}
			if _, err = ImportProfile(exported, "auto", "copy", false); err != nil {
				t.Fatal(err)
			}
		})
	}
}

func TestSOCKS5RejectUnsupported(t *testing.T) {
	for _, src := range []string{
		`{"outbounds":[{"protocol":"socks","settings":{"address":"proxy.example","port":1080,"user":"sample-account"}}]}`,
		`{"outbounds":[{"protocol":"socks","streamSettings":{"security":"tls"},"settings":{"address":"proxy.example","port":1080}}]}`,
		`{"outbounds":[{"type":"socks","version":"4","tag":"test","server":"proxy.example","server_port":1080}]}`,
		"socks5://sample-account@proxy.example:1080",
	} {
		if _, err := ImportProfile(src, "auto", "source", true); err == nil || strings.Contains(err.Error(), "sample-account") {
			t.Fatal("unsafe import")
		}
	}
	if _, err := ImportProfile(`{"outbounds":[{"protocol":"socks","settings":{"address":"proxy.example","port":1080}}],"routing":{}}`, "auto", "source", false); err == nil {
		t.Fatal("silently dropped Xray policies")
	}
}
