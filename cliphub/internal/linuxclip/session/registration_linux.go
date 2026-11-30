package session

import (
	"context"
	"errors"
	"net"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"syscall"
	"time"
)

var (
	ErrNoSession          = errors.New("no matching graphical clipboard owner")
	ErrAmbiguousSession   = errors.New("multiple graphical clipboard owners match")
	ErrAlreadyRegistered  = errors.New("graphical clipboard owner is already registered")
	errUnsafeRegistration = errors.New("clipboard registration is outside a private runtime directory or is not a user-owned socket")
)

type Registration struct {
	listener *net.UnixListener
	lock     *os.File
	close    sync.Once
	closeErr error
}

// Register publishes a graphical clipboard owner within the current user's
// runtime directory. Its lock protects the live socket from duplicate owners.
func Register(runtimeDir string, kind Kind, id string) (*Registration, error) {
	if !kind.Valid() || !ValidID(id) {
		return nil, errors.New("invalid graphical clipboard session")
	}
	dir, err := socketDirectory(runtimeDir, true)
	if err != nil {
		return nil, err
	}
	path := filepath.Join(dir, string(kind)+"-"+id+".sock")
	lock, err := lockSocket(path + ".lock")
	if err != nil {
		return nil, err
	}
	listener, err := listenSocket(path)
	if err != nil {
		lock.Close()
		return nil, err
	}
	return &Registration{listener: listener, lock: lock}, nil
}

// Dial selects exactly one live owner of the requested display kind.
// Passing an empty ID requires the current owner to be unambiguous.
func Dial(ctx context.Context, runtimeDir string, kind Kind, id string) (*net.UnixConn, error) {
	if !kind.Valid() || (id != "" && !ValidID(id)) {
		return nil, errors.New("invalid graphical clipboard session")
	}
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	dir, err := socketDirectory(runtimeDir, false)
	if err != nil {
		return nil, err
	}
	entries, err := os.ReadDir(dir)
	if err != nil {
		return nil, err
	}
	var result *net.UnixConn
	for _, entry := range entries {
		prefix := string(kind) + "-"
		name := entry.Name()
		if !strings.HasPrefix(name, prefix) || !strings.HasSuffix(name, ".sock") {
			continue
		}
		sessionID := name[len(prefix) : len(name)-len(".sock")]
		if !ValidID(sessionID) || (id != "" && sessionID != id) {
			continue
		}
		conn, err := dialSocket(ctx, filepath.Join(dir, name))
		if missingSocket(err) {
			continue
		}
		if err != nil {
			if result != nil {
				result.Close()
			}
			return nil, err
		}
		if result != nil {
			conn.Close()
			result.Close()
			return nil, ErrAmbiguousSession
		}
		result = conn
	}
	if result == nil {
		return nil, ErrNoSession
	}
	return result, nil
}

func (r *Registration) Accept() (*net.UnixConn, error) {
	conn, err := r.listener.AcceptUnix()
	if err != nil {
		return nil, err
	}
	if err := checkPeer(conn); err != nil {
		conn.Close()
		return nil, err
	}
	return conn, nil
}

func (r *Registration) Close() error {
	r.close.Do(func() {
		r.closeErr = errors.Join(r.listener.Close(), r.lock.Close())
	})
	return r.closeErr
}

func socketDirectory(runtimeDir string, create bool) (string, error) {
	if !filepath.IsAbs(runtimeDir) {
		return "", errUnsafeRegistration
	}
	runtimeDir = filepath.Clean(runtimeDir)
	if err := checkPrivateDirectory(runtimeDir); err != nil {
		return "", err
	}
	dir := filepath.Join(runtimeDir, "sheprdr")
	if create {
		if err := os.Mkdir(dir, 0o700); err != nil && !errors.Is(err, os.ErrExist) {
			return "", err
		}
	}
	if err := checkPrivateDirectory(dir); err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return "", ErrNoSession
		}
		return "", err
	}
	return dir, nil
}

func checkPrivateDirectory(path string) error {
	info, err := os.Lstat(path)
	if err != nil {
		return err
	}
	if !info.IsDir() || !ownedByCurrentUser(info) || info.Mode().Perm() != 0o700 {
		return errUnsafeRegistration
	}
	return nil
}

func ownedByCurrentUser(info os.FileInfo) bool {
	stat, ok := info.Sys().(*syscall.Stat_t)
	return ok && stat.Uid == uint32(os.Geteuid())
}

func lockSocket(path string) (*os.File, error) {
	fd, err := syscall.Open(path, syscall.O_CLOEXEC|syscall.O_NOFOLLOW|syscall.O_CREAT|syscall.O_RDWR|syscall.O_NONBLOCK, 0o600)
	if err != nil {
		return nil, err
	}
	lock := os.NewFile(uintptr(fd), path)
	info, err := lock.Stat()
	if err != nil || !info.Mode().IsRegular() || !ownedByCurrentUser(info) || info.Mode().Perm() != 0o600 {
		lock.Close()
		return nil, errUnsafeRegistration
	}
	if err := syscall.Flock(fd, syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
		lock.Close()
		if errors.Is(err, syscall.EWOULDBLOCK) {
			return nil, ErrAlreadyRegistered
		}
		return nil, err
	}
	return lock, nil
}

func listenSocket(path string) (*net.UnixListener, error) {
	if _, err := os.Lstat(path); err == nil {
		conn, err := dialSocket(context.Background(), path)
		if err == nil {
			conn.Close()
			return nil, ErrAlreadyRegistered
		}
		if !missingSocket(err) {
			return nil, err
		}
		if err := os.Remove(path); err != nil && !errors.Is(err, os.ErrNotExist) {
			return nil, err
		}
	} else if !errors.Is(err, os.ErrNotExist) {
		return nil, err
	}
	listener, err := net.ListenUnix("unix", &net.UnixAddr{Name: path, Net: "unix"})
	if err != nil {
		return nil, err
	}
	if err := os.Chmod(path, 0o600); err != nil {
		listener.Close()
		return nil, err
	}
	return listener, nil
}

func dialSocket(ctx context.Context, path string) (*net.UnixConn, error) {
	info, err := os.Lstat(path)
	if err != nil {
		return nil, err
	}
	if info.Mode()&os.ModeSocket == 0 || !ownedByCurrentUser(info) {
		return nil, errUnsafeRegistration
	}
	dialer := net.Dialer{Timeout: 500 * time.Millisecond}
	connected, err := dialer.DialContext(ctx, "unix", path)
	if err != nil {
		return nil, err
	}
	conn := connected.(*net.UnixConn)
	if err := checkPeer(conn); err != nil {
		conn.Close()
		return nil, err
	}
	return conn, nil
}

func missingSocket(err error) bool {
	return errors.Is(err, os.ErrNotExist) || errors.Is(err, syscall.ECONNREFUSED)
}

func checkPeer(conn *net.UnixConn) error {
	raw, err := conn.SyscallConn()
	if err != nil {
		return err
	}
	var credentials *syscall.Ucred
	var credentialsErr error
	if err = raw.Control(func(fd uintptr) {
		credentials, credentialsErr = syscall.GetsockoptUcred(int(fd), syscall.SOL_SOCKET, syscall.SO_PEERCRED)
	}); err != nil {
		return err
	}
	if credentialsErr != nil {
		return credentialsErr
	}
	if credentials.Uid != uint32(os.Geteuid()) {
		return errUnsafeRegistration
	}
	return nil
}
