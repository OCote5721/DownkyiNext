//go:build !darwin && !windows

package download

import "os"

func moveExclusive(from, to string) error {
	return os.Link(from, to)
}
