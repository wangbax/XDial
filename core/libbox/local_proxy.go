//go:build darwin && !ios

package libbox

import (
	"encoding/json"
	"errors"

	"github.com/kafeifei/xdial/core/config"
	"github.com/sagernet/sing-box/adapter/inbound"
	"github.com/sagernet/sing-box/protocol/mixed"
)

func registerLocalProxyInbound(registry *inbound.Registry) {
	mixed.RegisterInbound(registry)
}

func LocalProxyProfile(lineJSON string) (string, error) {
	var node config.Line
	if json.Unmarshal([]byte(lineJSON), &node) != nil {
		return "", errors.New("invalid upstream node")
	}
	p, err := config.LocalProxyProfile(node)
	if err != nil {
		return "", err
	}
	raw, err := json.Marshal(p)
	return string(raw), err
}

// StartLocalProxy always owns a fresh standalone engine. No tunnel, provider,
// interface override or system network transaction is involved.
func StartLocalProxy(profileJSON string, port int) (*Libbox, error) {
	p, err := config.ParseProfile([]byte(profileJSON))
	if err != nil {
		return nil, errors.New("invalid local profile")
	}
	raw, err := config.GenerateLocalProxy(p, port)
	if err != nil {
		return nil, err
	}
	engine := New(nil)
	engine.platform.kernelRoutedUnderlay = true
	if err = engine.StartStandalone(string(raw)); err != nil {
		return nil, err
	}
	return engine, nil
}
