//go:build !darwin && !windows && !linux

package download

import "errors"

func fileID(string) (string, error) {
	return "", errors.New("当前平台不支持核对成品身份")
}
