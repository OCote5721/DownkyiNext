package download

import (
	"context"
	"errors"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

// importStreams only reads native files. It seeds a private Wails checkpoint
// after validating the current source and copying the reusable bytes.
func (s *Service) importStreams(ctx context.Context, legacy, work string, streams []stream) {
	if !filepath.IsAbs(legacy) {
		return
	}
	for _, stream := range streams {
		if ctx.Err() != nil {
			return
		}
		if stream.name != "audio.m4s" && stream.name != "video.m4s" {
			continue
		}
		destination := filepath.Join(work, stream.name)
		if _, err := os.Lstat(destination); !errors.Is(err, os.ErrNotExist) {
			continue
		}
		_ = s.importStream(ctx, filepath.Join(legacy, stream.name), destination, stream)
	}
}

func (s *Service) importStream(ctx context.Context, source, destination string, stream stream) error {
	input, err := os.Open(source)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	defer input.Close()
	info, err := input.Stat()
	if err != nil || !info.Mode().IsRegular() || info.Size() <= 0 {
		return err
	}
	var mac struct {
		Identity, Validator string
		Completed           int64
	}
	var windows struct {
		ETag     string
		Date     time.Time
		Total    int64
		Complete bool
	}
	macOK := readJSON(source+".resume.json", &mac) == nil
	winOK := readJSON(source+".http.json", &windows) == nil
	full := macOK && mac.Completed == info.Size() || winOK && windows.Complete && windows.Total == info.Size()
	checkpoint := transferCheckpoint{Key: stream.key}
	if full {
		if !s.verifyMissingAria(ctx, source, stream.addresses, info.Size()) {
			return nil
		}
		checkpoint.Total, checkpoint.Finished = info.Size(), true
	} else {
		if macOK {
			checkpoint.ETag = strongETag(mac.Validator)
			if checkpoint.ETag == "" {
				checkpoint.Modified = mac.Validator
			}
		} else if winOK {
			checkpoint.ETag = strongETag(windows.ETag)
			if checkpoint.ETag == "" && !windows.Date.IsZero() {
				checkpoint.Modified = windows.Date.UTC().Format(http.TimeFormat)
			}
		}
		if checkpoint.validator() == "" || info.Size() < 2 {
			return nil
		}
		for _, address := range stream.addresses {
			response, err := s.mediaResponse(ctx, address, info.Size()-1, checkpoint.validator())
			if err != nil {
				continue
			}
			_, total, found := strings.Cut(response.Header.Get("Content-Range"), "/")
			checkpoint.Total, _ = strconv.ParseInt(total, 10, 64)
			valid := found && checkpoint.Total > info.Size() && (windows.Total == 0 || windows.Total == checkpoint.Total) && matchesRange(response, info.Size()-1, checkpoint)
			response.Body.Close()
			if valid {
				break
			}
			checkpoint.Total = 0
		}
		if checkpoint.Total <= info.Size() {
			return nil
		}
	}
	file, err := os.CreateTemp(filepath.Dir(destination), ".native-copy-")
	if err != nil {
		return err
	}
	defer os.Remove(file.Name())
	copied, copyErr := io.Copy(file, contextReader{ctx, io.NewSectionReader(input, 0, info.Size())})
	if err := errors.Join(copyErr, file.Sync(), file.Close()); err != nil {
		return err
	}
	if final, err := input.Stat(); err != nil || copied != info.Size() || final.Size() != info.Size() || !final.ModTime().Equal(info.ModTime()) {
		return nil
	}
	if err := os.Rename(file.Name(), destination); err != nil {
		return err
	}
	destinationInfo, err := os.Stat(destination)
	if err != nil {
		return err
	}
	checkpoint.WriteTime = destinationInfo.ModTime().UnixNano()
	return writeJSON(destination+".json", checkpoint)
}
