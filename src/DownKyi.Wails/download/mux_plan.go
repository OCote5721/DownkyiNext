package download

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
)

// A queue entry owns one work directory. Persist only local inputs and output
// metadata, never signed media URLs, credentials or the FFmpeg executable.
type muxPlan struct {
	RequestID   string
	Name        string
	Bytes       int64
	Result      Result
	Tracks      []string
	Attachments []attachment
	Files       map[string]string
}

func muxRequestID(req Request) string {
	// The output directory and encoder may change between attempts.
	data, _ := json.Marshal(Request{
		Input: req.Input, Page: req.Page, Content: req.Content, Container: req.Container,
		Choice: req.Choice, NamePattern: req.NamePattern, Attachments: req.Attachments,
	})
	return fmt.Sprintf("%x", sha256.Sum256(data))
}

func (p *muxPlan) save(work string, tracks []stream) error {
	p.Files = make(map[string]string)
	for _, track := range tracks {
		p.Tracks = append(p.Tracks, track.name)
		p.Files[track.name] = ""
	}
	for _, item := range p.Attachments {
		p.Files[filepath.Base(item.Path)] = ""
	}
	for name := range p.Files {
		id, err := fileID(filepath.Join(work, name))
		if err != nil {
			return fmt.Errorf("记录混流输入 %s: %w", name, err)
		}
		p.Files[name] = id
	}
	return writeJSON(filepath.Join(work, "mux.json"), p)
}

func loadMuxPlan(work string, req Request) (*muxPlan, error) {
	var p muxPlan
	err := readJSON(filepath.Join(work, "mux.json"), &p)
	if errors.Is(err, os.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, fmt.Errorf("读取混流计划: %w", err)
	}
	if p.RequestID != muxRequestID(req) || len(p.Tracks) == 0 || p.Name == "" || filenameText(p.Name, "", 210) != p.Name {
		return nil, errors.New("混流计划与当前任务不匹配")
	}
	for i, name := range p.Tracks {
		if name != "audio.m4s" && name != "video.m4s" && name != fmt.Sprintf("segment-%04d.media", i) {
			return nil, errors.New("混流计划中的媒体文件名无效")
		}
		if !verifiedFile(filepath.Join(work, name), p.Files[name]) {
			return nil, fmt.Errorf("混流源文件 %s 已移动或修改，请恢复原文件后重试", name)
		}
	}
	for i, item := range p.Attachments {
		name := fmt.Sprintf("attachment-%d%s", i, item.Extension)
		if filepath.Base(name) != name || item.Path != filepath.Join(work, name) || strings.ContainsAny(item.Suffix, `/\`) || !verifiedFile(item.Path, p.Files[name]) {
			return nil, errors.New("混流附件已移动或修改，请恢复原文件后重试")
		}
	}
	return &p, nil
}

func (p *muxPlan) finish(ctx context.Context, request Request, work, dir string, progress func(Progress)) (Result, error) {
	format, extension := outputFormat(request.Content, request.Container)
	ready := ""
	// Until publication.json is durable only this attempt owns the temporary output.
	staged := false
	defer func() {
		if !staged && ready != "" {
			_ = os.Remove(ready)
		}
	}()
	if extension != "" {
		ffmpeg, err := FFmpeg(request.FFmpegPath)
		if err != nil {
			return Result{}, err
		}
		if progress != nil {
			progress(Progress{Stage: "muxing", Bytes: p.Bytes, Total: p.Bytes, Playback: &PlaybackDetails{
				Quality: p.Result.Quality, Codec: p.Result.Codec, AudioQuality: p.Result.AudioQuality, Progressive: p.Result.Progressive,
			}})
		}
		if err := ctx.Err(); err != nil {
			return Result{}, err
		}
		ready, err = readyPath(work, dir, extension)
		if err != nil {
			return Result{}, err
		}
		tracks := make([]stream, len(p.Tracks))
		for i, name := range p.Tracks {
			tracks[i].name = name
		}
		if err := mux(ctx, ffmpeg, work, tracks, p.Attachments, ready, format, request.Content); err != nil {
			return Result{}, err
		}
	}
	state, err := prepareFrom(ready, p.Name, extension, p.Bytes, p.Result)
	if err != nil {
		return Result{}, err
	}
	for _, item := range p.Attachments {
		if !item.Embed {
			id, err := fileID(item.Path)
			if err != nil || p.Files != nil && p.Files[filepath.Base(item.Path)] != id {
				return Result{}, fmt.Errorf("无法核对附件 %s", item.Suffix)
			}
			state.Extra = append(state.Extra, item)
			state.ExtraIDs = append(state.ExtraIDs, id)
		}
	}
	if err := state.save(work); err != nil {
		return Result{}, err
	}
	staged = true
	if progress != nil {
		progress(Progress{Stage: "publishing", Bytes: p.Bytes, Total: p.Bytes})
	}
	return state.deliverAll(ctx, work, dir)
}
