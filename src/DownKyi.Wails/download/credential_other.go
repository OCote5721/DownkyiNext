//go:build !windows

package download

// The session file is created with owner-only permissions on Unix.
func protect(data []byte) ([]byte, error)   { return data, nil }
func unprotect(data []byte) ([]byte, error) { return data, nil }
