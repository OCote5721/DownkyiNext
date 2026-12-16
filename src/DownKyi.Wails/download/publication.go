package download

import (
	"context"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"
)

var errMissingReady = errors.New("中转成品已移动或修改，无法核对")

type publication struct {
	Name        string
	Extension   string
	Bytes       int64
	Result      Result
	ReadyID     string
	ReadyPath   string
	Temporary   string
	Destination string
	TargetID    string
	Extra       []attachment
	ExtraIDs    []string `json:",omitempty"`
}

func readPublication(work string) (*publication, error) {
	var state publication
	err := readJSON(filepath.Join(work, "publication.json"), &state)
	if errors.Is(err, os.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, fmt.Errorf("读取成品检查点: %w", err)
	}
	if filepath.Base(state.Name) != state.Name || state.Name == "." || !slices.Contains([]string{"", ".mkv", ".mp4", ".m4a", ".ass", ".srt", ".jpg", ".png", ".webp"}, state.Extension) {
		return nil, errors.New("成品检查点格式无效")
	}
	return &state, nil
}

func preparePublication(work, name, extension string, bytes int64, result Result) (*publication, error) {
	return prepareFrom(filepath.Join(work, "ready"+extension), name, extension, bytes, result)
}

func prepareFrom(ready, name, extension string, bytes int64, result Result) (*publication, error) {
	state := publication{Name: name, Extension: extension, Bytes: bytes, Result: result, ReadyPath: ready}
	if extension != "" {
		id, err := fileID(ready)
		if err != nil {
			return nil, err
		}
		state.ReadyID = id
	}
	return &state, nil
}

func (p *publication) deliverAll(ctx context.Context, work, dir string) (Result, error) {
	result := p.Result
	stem := p.Name
	if p.Extension != "" {
		var err error
		result, err = p.deliver(ctx, work, dir)
		if err != nil {
			return Result{}, err
		}
		stem = strings.TrimSuffix(filepath.Base(result.Path), p.Extension)
	}
	for index, item := range p.Extra {
		child := filepath.Join(work, fmt.Sprintf("extra-%d", index))
		if err := os.MkdirAll(child, 0o700); err != nil {
			return Result{}, err
		}
		state, err := readPublication(child)
		if err != nil {
			return Result{}, err
		}
		var published Result
		if state != nil {
			// A collision in a different destination may have changed the media stem.
			state.Name = stem + item.Suffix
			published, err = state.deliver(ctx, child, dir)
		}
		if state == nil || errors.Is(err, errMissingReady) {
			if len(p.ExtraIDs) > 0 && (index >= len(p.ExtraIDs) || !verifiedFile(item.Path, p.ExtraIDs[index])) {
				return Result{}, fmt.Errorf("附件 %s 已移动或修改，已保留成品", item.Suffix)
			}
			state, err = prepareFrom(item.Path, stem+item.Suffix, item.Extension, 0, Result{})
			if err != nil {
				return Result{}, err
			}
			if err := state.save(child); err != nil {
				return Result{}, err
			}
			published, err = state.deliver(ctx, child, dir)
		}
		if err != nil {
			return Result{}, fmt.Errorf("交付附件 %s: %w", item.Suffix, err)
		}
		result.Attachments = append(result.Attachments, published.Path)
		if result.Path == "" {
			result.Path = published.Path
		}
	}
	size, err := os.Stat(result.Path)
	if err != nil {
		return Result{}, fmt.Errorf("检查已保存的文件: %w", err)
	}
	result.Size = size.Size()
	return result, nil
}

func (p *publication) save(work string) error {
	return writeJSON(filepath.Join(work, "publication.json"), p)
}

func (p *publication) deliver(ctx context.Context, work, dir string) (Result, error) {
	dir = filepath.Clean(dir)
	if err := ctx.Err(); err != nil {
		return Result{}, err
	}
	delivered := p.TargetID != "" && verifiedFile(p.Destination, p.TargetID)
	if delivered && filepath.Dir(p.Destination) == dir {
		p.Result.Path = p.Destination
		return p.Result, nil
	}
	ready := p.ReadyPath
	if ready == "" {
		ready = filepath.Join(work, "ready"+p.Extension)
	}
	if delivered {
		// A previous attempt may have moved the only ready file into the old directory.
		ready = p.Destination
	} else if !verifiedFile(ready, p.ReadyID) {
		if !verifiedFile(p.Temporary, p.TargetID) {
			return Result{}, errMissingReady
		}
		ready = p.Temporary
	}
	if filepath.Dir(p.Temporary) != dir || !verifiedFile(p.Temporary, p.TargetID) {
		if p.TargetID != "" && p.Temporary != ready && p.Temporary != p.ReadyPath && verifiedFile(p.Temporary, p.TargetID) {
			_ = os.Remove(p.Temporary)
		}
		temp := ready
		if filepath.Dir(ready) != dir {
			var err error
			temp, err = stageFile(ctx, ready, dir, ".downkyi-"+filepath.Base(work)+".pending", !delivered)
			if err != nil {
				return Result{}, fmt.Errorf("准备目标目录的成品: %w", err)
			}
		}
		id, err := fileID(temp)
		if err != nil {
			if temp != ready {
				_ = os.Remove(temp)
			}
			return Result{}, err
		}
		p.Temporary, p.TargetID, p.Destination = temp, id, ""
	}
	for n := 1; ; n++ {
		if err := ctx.Err(); err != nil {
			if p.Destination == "" && p.Temporary != p.ReadyPath {
				_ = os.Remove(p.Temporary)
			}
			return Result{}, err
		}
		p.Destination = filepath.Join(dir, numberedName(p.Name, p.Extension, n))
		if err := p.save(work); err != nil {
			if p.Temporary != p.ReadyPath {
				_ = os.Remove(p.Temporary)
			}
			return Result{}, err
		}
		err := moveExclusive(p.Temporary, p.Destination)
		if errors.Is(err, os.ErrExist) {
			continue
		}
		if err != nil {
			return Result{}, fmt.Errorf("保存成品: %w", err)
		}
		if !verifiedFile(p.Destination, p.TargetID) {
			return Result{}, errors.New("保存后的文件与中转成品不匹配")
		}
		p.Result.Path = p.Destination
		return p.Result, nil
	}
}

func stageFile(ctx context.Context, ready, dir, name string, allowLink bool) (string, error) {
	// Two user-visible copies must remain independent after a directory change.
	if allowLink {
		destination := filepath.Join(dir, name)
		if err := os.Link(ready, destination); err == nil {
			return destination, nil
		}
	}
	input, err := os.Open(ready)
	if err != nil {
		return "", err
	}
	defer input.Close()
	file, err := os.CreateTemp(dir, name+"-")
	if err != nil {
		return "", err
	}
	_, copyErr := io.Copy(file, contextReader{ctx, input})
	if err := errors.Join(copyErr, file.Sync(), file.Close()); err != nil {
		_ = os.Remove(file.Name())
		return "", err
	}
	return file.Name(), nil
}

type contextReader struct {
	context.Context
	io.Reader
}

func (r contextReader) Read(buf []byte) (int, error) {
	if err := r.Err(); err != nil {
		return 0, err
	}
	return r.Reader.Read(buf)
}

func verifiedFile(path, id string) bool {
	actual, err := fileID(path)
	return err == nil && id != "" && actual == id
}

// Cleanup removes a pending delivery only after confirming its file identity.
func Cleanup(work string) {
	if state, err := readPublication(work); err == nil && state != nil {
		if verifiedFile(state.ReadyPath, state.ReadyID) && strings.HasPrefix(filepath.Base(state.ReadyPath), ".downkyi-") {
			_ = os.Remove(state.ReadyPath)
		}
		if verifiedFile(state.Temporary, state.TargetID) {
			_ = os.Remove(state.Temporary)
		}
		for index := range state.Extra {
			Cleanup(filepath.Join(work, fmt.Sprintf("extra-%d", index)))
		}
	}
	_ = os.RemoveAll(work)
}

// MoveOutput delivers a finished local media tool result without overwriting.
func MoveOutput(source, target string) error { return moveExclusive(source, target) }

// A filesystem that can hard-link within the two directories can deliver the
// ready file without copying it. Otherwise FFmpeg writes inside the target.
func readyPath(work, dir, extension string) (string, error) {
	probe, err := os.CreateTemp(work, ".link-test-")
	if err != nil {
		return "", err
	}
	probe.Close()
	defer os.Remove(probe.Name())
	link := filepath.Join(dir, filepath.Base(probe.Name()))
	if err := os.Link(probe.Name(), link); err == nil {
		_ = os.Remove(link)
		return filepath.Join(work, "ready"+extension), nil
	}
	file, err := os.CreateTemp(dir, ".downkyi-"+filepath.Base(work)+"-*"+extension)
	if err != nil {
		return filepath.Join(work, "ready"+extension), nil
	}
	return file.Name(), file.Close()
}
