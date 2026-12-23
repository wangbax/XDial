package subscription

import (
	"encoding/json"
	"fmt"
	"net/url"
	"strconv"
	"strings"

	"github.com/kafeifei/xdial/core/config"
)

// v2rayN uses base64(user:password) as userinfo. Also accept regular,
// percent-escaped URL credentials and an entirely base64-encoded authority.
func parseSOCKS(uri string) (config.Line, bool) {
	_, rest, _ := strings.Cut(uri, "://")
	authority, fragment, _ := strings.Cut(rest, "#")
	if !strings.ContainsAny(authority, "@:") {
		authority = tryBase64Decode(authority)
	}
	u, err := url.Parse("socks5://" + authority + "#" + fragment)
	if err != nil || (u.Path != "" && u.Path != "/") || u.RawQuery != "" {
		return config.Line{}, false
	}
	name := strings.TrimSpace(u.Fragment)
	if name == "" {
		name = u.Host
	}
	port, _ := strconv.Atoi(u.Port())
	line := config.Line{ID: shortID(), Name: name, Type: config.LineTypeSOCKS, Enabled: true, SOCKSServer: u.Hostname(), SOCKSPort: port}
	if u.User != nil {
		user := u.User.Username()
		pass, ok := u.User.Password()
		if !ok {
			user, pass, ok = strings.Cut(tryBase64Decode(user), ":")
		}
		if !ok || user == "" || pass == "" {
			return config.Line{}, false
		}
		line.SOCKSUsername, line.SOCKSPassword = user, pass
	}
	return line, config.LineHasUsableOutbound(&line)
}

type socksAccount struct{ User, Pass string }
type socksServer struct {
	Address string
	Port    json.Number
	socksAccount
	Users []socksAccount
}

// V2RaySOCKSNodes recognizes Xray by protocol (sing-box uses type).
// It extracts only plain SOCKS5 endpoints and never executes imported routing.
func V2RaySOCKSNodes(raw json.RawMessage) ([]config.Line, bool, error) {
	var outbounds []struct {
		Protocol, Tag  string
		Settings       json.RawMessage
		StreamSettings struct{ Network, Security string }
		ProxySettings  json.RawMessage
		Mux            struct{ Enabled bool }
	}
	if len(raw) == 0 || json.Unmarshal(raw, &outbounds) != nil {
		return nil, false, nil
	}
	var lines []config.Line
	recognized := false
	for i, out := range outbounds {
		if out.Protocol == "" {
			continue
		}
		recognized = true
		if !strings.EqualFold(out.Protocol, "socks") && !strings.EqualFold(out.Protocol, "socks5") {
			continue
		}
		stream := out.StreamSettings
		if (stream.Network != "" && stream.Network != "tcp" && stream.Network != "raw") ||
			(stream.Security != "" && stream.Security != "none") || len(out.ProxySettings) > 0 || out.Mux.Enabled {
			return nil, true, fmt.Errorf("第 %d 个出站不是普通 TCP SOCKS5，无法保留其传输设置", i+1)
		}
		var settings struct {
			socksServer
			Servers []socksServer
			Version string
		}
		invalid := fmt.Errorf("第 %d 个 SOCKS5 出站的地址、端口或认证信息无效", i+1)
		if json.Unmarshal(out.Settings, &settings) != nil || (settings.Version != "" && settings.Version != "5") {
			return nil, true, invalid
		}
		servers := settings.Servers
		if len(servers) == 0 {
			servers = []socksServer{settings.socksServer}
		} else if settings.Address != "" {
			return nil, true, invalid
		}
		for j, server := range servers {
			account := server.socksAccount
			if len(server.Users) > 0 {
				if len(server.Users) != 1 || account.User != "" || account.Pass != "" {
					return nil, true, invalid
				}
				account = server.Users[0]
				if account.User == "" {
					return nil, true, invalid
				}
			}
			name := strings.TrimSpace(out.Tag)
			if name == "" {
				name = fmt.Sprintf("SOCKS5 %d", i+1)
			}
			if len(servers) > 1 {
				name += fmt.Sprintf(" %d", j+1)
			}
			port, _ := strconv.Atoi(server.Port.String())
			line := config.Line{ID: shortID(), Name: name, Type: config.LineTypeSOCKS, Enabled: true, SOCKSServer: server.Address, SOCKSPort: port, SOCKSUsername: account.User, SOCKSPassword: account.Pass}
			if !config.LineHasUsableOutbound(&line) {
				return nil, true, invalid
			}
			lines = append(lines, line)
		}
	}
	if recognized && len(lines) == 0 {
		return nil, true, fmt.Errorf("此 v2rayN / Xray 配置不含可导入的 SOCKS5 出站")
	}
	return lines, recognized, nil
}
