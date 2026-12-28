package winupdate

import (
	"errors"
	"os"
	"path"
	"slices"
)

// Check the destination tree before changing anything. Never follow a user
// junction into another directory, even when it lies inside the same root.
func Preflight(root *os.Root, files []string) error {
	for _, name := range files {
		if !allowed(name, true) {
			return ErrLayout
		}
		for dir := path.Dir(name); dir != "."; dir = path.Dir(dir) {
			if st, err := root.Lstat(dir); err == nil {
				if !st.IsDir() || st.Mode()&os.ModeSymlink != 0 {
					return ErrLayout
				}
			} else if !errors.Is(err, os.ErrNotExist) {
				return err
			}
		}
		if st, err := root.Lstat(name); err == nil {
			if !st.Mode().IsRegular() {
				return ErrLayout
			}
		} else if !errors.Is(err, os.ErrNotExist) {
			return err
		}
	}
	return nil
}

var ErrRecovery = errors.New("旧版未能完整恢复，请保留备份")
var ErrUnconfirmed = errors.New("新版仍在运行但未确认启动，已保留备份")

// Apply installs the executable last. Roll back only files already touched,
// including newly introduced files. Never remove an unrelated directory.
func Apply(root *os.Root, slot string, files []string, launch func() error) (err error) {
	if !Slot.MatchString(slot) || len(files) == 0 || files[len(files)-1] != Program {
		return ErrLayout
	}
	if err = Preflight(root, files); err != nil {
		return err
	}
	backup := slot + "/old/"
	if err = root.Mkdir(slot+"/old", 0700); err != nil {
		return err
	}
	type change struct {
		name             string
		saved, installed bool
	}
	var changes []change
	defer func() {
		if err == nil || errors.Is(err, ErrUnconfirmed) {
			return
		}
		var recovery error
		for _, c := range slices.Backward(changes) {
			if c.installed {
				recovery = errors.Join(recovery, root.Remove(c.name))
			}
			if c.saved {
				recovery = errors.Join(recovery, root.Rename(backup+c.name, c.name))
			}
		}
		if recovery != nil {
			err = errors.Join(err, ErrRecovery, recovery)
		}
	}()
	for _, name := range files {
		if err = root.MkdirAll(path.Dir(name), 0700); err != nil {
			return err
		}
		if err = root.MkdirAll(path.Dir(backup+name), 0700); err != nil {
			return err
		}
		c := change{name: name}
		if err = root.Rename(name, backup+name); err == nil {
			c.saved = true
		} else if !errors.Is(err, os.ErrNotExist) {
			return err
		}
		changes = append(changes, c)
		if err = root.Rename(slot+"/new/"+name, name); err != nil {
			return err
		}
		changes[len(changes)-1].installed = true
	}
	return launch()
}
