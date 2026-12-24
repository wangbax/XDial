//go:build darwin && !ios

package libbox

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/kafeifei/xdial/core/config"
	"github.com/kafeifei/xdial/core/engine"
	"github.com/sagernet/sing-box/option"
	tun "github.com/sagernet/sing-tun"
	"golang.org/x/sys/unix"
)

// The user authorizes a single session via the system dialog. Copy only the
// bundled helper to a root-private directory and verify its digest there to
// close the replacement window while authorization is pending. No service,
// sudoers rule or privileged executable is installed persistently.
const tunAuthorization = `on run argv
    set helper to quoted form of item 1 of argv
    set digest to quoted form of item 2 of argv
    set endpoint to quoted form of item 3 of argv
    set caller to quoted form of item 4 of argv
    set job to "set -eu; umask 077; d=$(/usr/bin/mktemp -d /private/var/run/xdial.XXXXXXXX); trap '/bin/rm -f \"$d/tun\"; /bin/rmdir \"$d\"' EXIT; /bin/cat " & helper & " > \"$d/tun\"; test \"$(/usr/bin/shasum -a 256 \"$d/tun\" | /usr/bin/cut -d ' ' -f 1)\" = " & digest & "; /bin/chmod 700 \"$d/tun\"; \"$d/tun\" " & endpoint & " " & caller & " >/dev/null 2>&1"
    with timeout of 86400 seconds
        do shell script job with administrator privileges with prompt "XDial 需要创建本次 TUN 虚拟网卡并设置临时路由和 DNS。停止后自动释放。"
    end timeout
end run`

var (
	tunDenied  = errors.New("TUN 授权已取消或辅助程序无法启动")
	tunNetwork = errors.New("当前网络不支持 TUN，请检查默认路由、DNS 和其他 VPN")
	tunDevice  = errors.New("无法建立 TUN 网卡，请检查系统权限和路由冲突")
	tunProfile = errors.New("无法准备 TUN 场景，请检查线路和分流规则")
)

func receiveLocalTun(peer *net.UnixConn, uid uint32) (int, error) {
	raw, err := peer.SyscallConn()
	if err != nil {
		return -1, err
	}
	var allowed bool
	if err = raw.Control(func(fd uintptr) {
		cred, e := unix.GetsockoptXucred(int(fd), unix.SOL_LOCAL, unix.LOCAL_PEERCRED)
		allowed = e == nil && cred.Uid == uid
	}); err != nil || !allowed {
		return -1, tunDenied
	}
	var data [1]byte
	oob := make([]byte, unix.CmsgSpace(4))
	n, on, flags, _, err := peer.ReadMsgUnix(data[:], oob)
	if err != nil {
		return -1, tunDevice
	}
	msgs, err := unix.ParseSocketControlMessage(oob[:on])
	if err != nil || len(msgs) != 1 {
		return -1, tunDevice
	}
	fds, err := unix.ParseUnixRights(&msgs[0])
	if err != nil || len(fds) != 1 || n != 1 || data[0] != 'F' || flags&unix.MSG_CTRUNC != 0 {
		for _, fd := range fds {
			unix.Close(fd)
		}
		return -1, tunDevice
	}
	unix.CloseOnExec(fds[0])
	return fds[0], nil
}

func openLocalTun() (*net.UnixConn, int, string, error) {
	host, err := os.Executable()
	if err != nil {
		return nil, -1, "", tunDenied
	}
	helper := filepath.Join(filepath.Dir(host), "..", "Helpers", "XDialTun")
	bin, err := os.ReadFile(helper)
	if err != nil {
		return nil, -1, "", tunDenied
	}
	dir, err := os.MkdirTemp("/private/tmp", "xdial-")
	if err != nil {
		return nil, -1, "", tunDenied
	}
	defer os.Remove(dir)
	path := filepath.Join(dir, "control")
	listener, err := net.ListenUnix("unix", &net.UnixAddr{Name: path, Net: "unix"})
	if err != nil {
		return nil, -1, "", tunDenied
	}
	defer listener.Close()
	listener.SetDeadline(time.Now().Add(2 * time.Minute))
	cmd := exec.Command("/usr/bin/osascript", "-e", tunAuthorization, helper, fmt.Sprintf("%x", sha256.Sum256(bin)), path, strconv.Itoa(os.Getpid()))
	cmd.Env = []string{"PATH=/usr/bin:/bin:/usr/sbin:/sbin"}
	if err = cmd.Start(); err != nil {
		return nil, -1, "", tunDenied
	}
	go func() { _ = cmd.Wait(); listener.Close() }()
	peer, err := listener.AcceptUnix()
	if err != nil {
		return nil, -1, "", tunDenied
	}
	peer.SetDeadline(time.Now().Add(15 * time.Second))
	fd, err := receiveLocalTun(peer, 0)
	if err != nil {
		peer.Close()
		return nil, -1, "", err
	}
	name, err := tunnelNameFromFileDescriptor(fd)
	if err != nil || !strings.HasPrefix(name, "utun") {
		unix.Close(fd)
		peer.Close()
		return nil, -1, "", tunDevice
	}
	return peer, fd, name, nil
}

// LocalTunnel owns both the ordinary in-process engine and the lifetime
// channel to its minimal one-session network configurator.
type LocalTunnel struct {
	box    *Libbox
	peer   net.Conn
	iface  string
	closed atomic.Bool
	once   sync.Once
	cancel context.CancelFunc
}

func (t *LocalTunnel) Engine() *Libbox       { return t.box }
func (t *LocalTunnel) InterfaceName() string { return t.iface }
func (t *LocalTunnel) Healthy() bool         { return !t.closed.Load() && t.box.IsRunning() }
func (t *LocalTunnel) Stop() error {
	var err error
	t.once.Do(func() {
		t.closed.Store(true)
		if t.cancel != nil {
			t.cancel()
		}
		t.peer.Close()
		err = t.box.Stop()
	})
	return err
}

func localTunProfile(directory, scenarioID, dnsJSON, profileJSON string, port int, global bool, underlay string) ([]byte, *config.Line, error) {
	var company, local *config.Profile
	var vpn *config.Line
	var err error
	var dns []string
	if json.Unmarshal([]byte(dnsJSON), &dns) != nil || len(dns) == 0 {
		return nil, nil, tunNetwork
	}
	if directory != "" {
		company, err = loadCompanyPreset(directory)
		if err != nil || global {
			return nil, nil, tunProfile
		}
		company.ActiveScenarioID = scenarioID
		vpn = company.ActiveVPNLine()
	}
	if profileJSON != "" {
		local, err = config.ParseProfile([]byte(profileJSON))
		if err != nil || local.ActiveScenario() == nil {
			return nil, nil, tunProfile
		}
		if global {
			local.ActiveScenario().Bindings = nil
			local.ActiveScenario().DefaultLineID = "local"
		}
	}
	raw, err := config.GenerateLocalTUN(company, local, port, dns, underlay)
	if err != nil {
		return nil, nil, tunProfile
	}
	return raw, vpn, nil
}

func configureLocalTun(box *Libbox, underlay string, fd int) error {
	snapshots, index, err := localInterfaces(underlay)
	if err != nil {
		return err
	}
	if err := box.platform.setNetworkInterfaces(snapshots); err != nil {
		return tunNetwork
	}
	box.SetDefaultInterface(underlay, index)
	box.SetUnderlayInterfaceBinding(true)
	box.SetTunFD(fd)
	// The helper owns routes and DNS. Never flush system DNS on teardown.
	box.platform.opener = func(o *tun.Options, po option.TunPlatformOptions) (tun.Tun, error) {
		o.EXP_ExternalConfiguration = true
		return box.platform.defaultTunOpener(o, po)
	}
	box.vpn = engine.NewVPNClientWithSocketControl(box.platform.AutoDetectInterfaceControl)
	return nil
}

func localInterfaces(underlay string) ([]platformNetworkInterfaceSnapshot, int, error) {
	interfaces, err := net.Interfaces()
	if err != nil {
		return nil, 0, tunNetwork
	}
	var snapshots []platformNetworkInterfaceSnapshot
	var index int
	for _, i := range interfaces {
		if i.Name == underlay {
			index = i.Index
		}
		snapshots = append(snapshots, platformNetworkInterfaceSnapshot{Name: i.Name, Index: i.Index, Type: "other"})
	}
	if index == 0 {
		return nil, 0, tunNetwork
	}
	return snapshots, index, nil
}

// Only one control byte can advance each phase. A failed check closes the
// lifetime channel, releasing the helper's DNS session and interface routes.
func (t *LocalTunnel) activate(peerOK, routesOK, dnsOK func(context.Context) bool) error {
	for _, phase := range []struct {
		code    byte
		timeout time.Duration
		check   func(context.Context) bool
		failure error
	}{
		{'P', 6 * time.Second, peerOK, tunProbeFailed},
		{'A', 5 * time.Second, routesOK, tunRouteFailed},
		{'D', 3 * time.Second, dnsOK, tunDNSFailed},
	} {
		t.peer.SetDeadline(time.Now().Add(3 * time.Second))
		if _, err := t.peer.Write([]byte{phase.code}); err != nil {
			return tunDevice
		}
		var reply [1]byte
		if _, err := io.ReadFull(t.peer, reply[:]); err != nil || reply[0] != phase.code {
			return tunDevice
		}
		ctx, cancel := context.WithTimeout(context.Background(), phase.timeout)
		ok := phase.check(ctx) && ctx.Err() == nil
		cancel()
		if !ok {
			return phase.failure
		}
	}
	t.peer.SetDeadline(time.Time{})
	return nil
}

func (t *LocalTunnel) supervise() {
	ctx, cancel := context.WithCancel(context.Background())
	t.cancel = cancel
	go t.monitorDNS(ctx, 5*time.Second, localTunDNSAlive)
	go func() {
		var reply [1]byte
		_, _ = t.peer.Read(reply[:])
		// Release the data plane's utun descriptor if the helper exits.
		_ = t.Stop()
	}()
}

func StartLocalTUN(directory, scenarioID, dnsJSON, profileJSON, username, password string, port int, global bool) (*LocalTunnel, error) {
	return startLocalTUN(directory, scenarioID, dnsJSON, profileJSON, username, password, port, global, "")
}

func startLocalTUN(directory, scenarioID, dnsJSON, profileJSON, username, password string, port int, global bool, expectedInterface string) (*LocalTunnel, error) {
	underlay, err := engine.DetectUnderlayInterface(context.Background())
	if err != nil || (expectedInterface != "" && underlay != expectedInterface) {
		return nil, tunNetwork
	}
	raw, vpn, err := localTunProfile(directory, scenarioID, dnsJSON, profileJSON, port, global, underlay)
	if err != nil {
		return nil, err
	}
	return openConfiguredTunnel(raw, vpn, username, password, underlay, expectedInterface)
}

func openConfiguredTunnel(raw []byte, vpn *config.Line, username, password, underlay, expectedInterface string) (*LocalTunnel, error) {
	if vpn != nil && (strings.TrimSpace(username) == "" || password == "") {
		return nil, errors.New("请先登录公司 VPN")
	}
	peer, fd, name, err := openLocalTun()
	if err != nil {
		return nil, err
	}
	defer unix.Close(fd) // The platform duplicates the descriptor for sing-tun.
	t := &LocalTunnel{box: newLocalEngine(), peer: peer, iface: name}
	ready := false
	defer func() {
		if !ready {
			_ = t.Stop()
		}
	}()
	current, err := engine.DetectUnderlayInterface(context.Background())
	if err != nil || current != underlay || underlay == name {
		return nil, tunNetwork
	}
	if err = configureLocalTun(t.box, underlay, fd); err != nil {
		return nil, err
	}
	if expectedInterface != "" {
		// Recovery and a future Wi-Fi change may use a different interface
		// than the initial Box. Never bind new VPN sockets to a retired Box.
		t.box.vpn = engine.NewVPNClientWithSocketControl(bindLocalVPN)
		err = t.box.startLocalAutomatic(raw, vpn, username, password)
	} else if vpn != nil {
		err = t.box.Start(vpn.VPNServer, username, password, string(raw))
	} else {
		err = t.box.StartStandalone(string(raw))
	}
	if err != nil {
		return nil, errors.New("TUN 线路启动失败，请检查端口、网络和登录信息")
	}
	if err = t.activate(t.verifyPeer, t.verifyForwarding, verifyLocalTunDNS); err != nil {
		return nil, err
	}
	t.supervise()
	ready = true
	return t, nil
}
