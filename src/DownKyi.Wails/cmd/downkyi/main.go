package main

import (
	"context"
	"encoding/json"
	"flag"
	"fmt"
	"os"
	"os/signal"
	"time"

	"downkyinext.local/app/download"
)

func main() {
	if err := run(); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}

func run() error {
	directory := flag.String("dir", "", "成品目录，留空时只解析视频")
	ffmpeg := flag.String("ffmpeg", "", "FFmpeg 可执行文件路径")
	container := flag.String("container", "mkv", "封装格式 mkv 或 mp4")
	cover := flag.Bool("cover", false, "同时保存封面")
	danmaku := flag.String("danmaku", "", "弹幕格式 ass 或 srt")
	aria := flag.String("aria2", "", "外部 Aria2 RPC 地址")
	ariaDir := flag.String("aria2-dir", "", "外部 Aria2 使用的共享目录路径")
	page := flag.Int("page", 0, "要下载的分集序号，默认采用链接中的序号或第一集")
	timeout := flag.Duration("timeout", 5*time.Minute, "本次操作的最长时间")
	flag.Parse()
	if flag.NArg() != 1 {
		flag.Usage()
		return fmt.Errorf("请提供一个 B 站链接、BV 号或 AV 号")
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt)
	defer stop()
	ctx, cancel := context.WithTimeout(ctx, *timeout)
	defer cancel()
	service := download.New()
	encoder := json.NewEncoder(os.Stdout)
	encoder.SetIndent("", "  ")
	if *directory == "" {
		video, err := service.Preview(ctx, flag.Arg(0))
		if err != nil {
			return err
		}
		return encoder.Encode(video)
	}
	result, err := service.Download(ctx, download.Request{
		Input: flag.Arg(0), Directory: *directory, Page: *page, FFmpegPath: *ffmpeg, Container: *container,
		Attachments: download.AttachmentOptions{Cover: *cover, Danmaku: *danmaku},
		External:    download.External{Endpoint: *aria, RemoteDirectory: *ariaDir, Secret: os.Getenv("DOWNKYI_ARIA_RPC_SECRET")},
	}, func(progress download.Progress) {
		fmt.Fprintf(os.Stderr, "%-12s %d B\n", progress.Stage, progress.Bytes)
	})
	if err != nil {
		return err
	}
	return encoder.Encode(result)
}
