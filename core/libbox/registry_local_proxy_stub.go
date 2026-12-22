//go:build !darwin || ios

package libbox

import "github.com/sagernet/sing-box/adapter/inbound"

func registerLocalProxyInbound(_ *inbound.Registry) {}
