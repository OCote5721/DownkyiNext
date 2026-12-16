package main

import (
	"context"
	"encoding/base64"
	"errors"

	"downkyinext.local/app/download"
	qrcode "github.com/skip2/go-qrcode"
)

type QRCode struct {
	Key   string `json:"key"`
	Image string `json:"image"`
}

func (s *DesktopService) Account(ctx context.Context) (download.Account, error) {
	return s.downloads.Account(ctx)
}

func (s *DesktopService) StartLogin(ctx context.Context) (QRCode, error) {
	code, err := s.downloads.StartLogin(ctx)
	if err != nil {
		return QRCode{}, err
	}
	image, err := qrcode.Encode(code.URL, qrcode.Medium, 196)
	if err != nil {
		return QRCode{}, errors.New("无法生成登录二维码")
	}
	return QRCode{Key: code.Key, Image: "data:image/png;base64," + base64.StdEncoding.EncodeToString(image)}, nil
}

func (s *DesktopService) PollLogin(ctx context.Context, key string) (download.LoginState, error) {
	state, err := s.downloads.PollLogin(ctx, key, s.profile)
	if err == nil && state.Code == 0 {
		s.app.Event.Emit("account:changed")
	}
	return state, err
}

func (s *DesktopService) Logout() error {
	if err := s.downloads.Logout(s.profile); err != nil {
		return err
	}
	s.app.Event.Emit("account:changed")
	return nil
}
func (s *DesktopService) Folders(ctx context.Context) ([]download.Folder, error) {
	return s.downloads.Folders(ctx)
}
func (s *DesktopService) Library(ctx context.Context, section string, id int64, cursor download.LibraryCursor) (download.LibraryPage, error) {
	return s.downloads.Library(ctx, section, id, cursor)
}
