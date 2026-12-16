package download

import (
	"context"
	"errors"
	"fmt"
	"hash/crc32"
	"slices"
	"strconv"
	"strings"
)

const bvAlphabet = "fZodR9XQDSUm21yCkr6zBqiveYah8bt4xsWpHnJE7jL5VG3guMTKNPAwcF"
const bvMask, bvOffset = 177451812, 8728348608

var bvPositions = []int{11, 10, 3, 8, 4, 6}
var conversionError = errors.New("此编号不适用原版 AV/BV 转换算法")

func ConvertID(text string) (string, error) {
	input, err := parseInput(text)
	if err != nil || input.short != nil || input.kind != "" {
		return "", errors.New("请输入 AV、BV 或对应的视频链接")
	}
	if aid := input.query.Get("aid"); aid != "" {
		number, _ := strconv.ParseUint(aid, 10, 64)
		return encodeBV(number)
	}
	code := input.query.Get("bvid")
	var value uint64
	for i := len(bvPositions) - 1; i >= 0; i-- {
		digit := strings.IndexByte(bvAlphabet, code[bvPositions[i]])
		if digit < 0 {
			return "", conversionError
		}
		value = value*58 + uint64(digit)
	}
	if value < bvOffset {
		return "", conversionError
	}
	aid := (value - bvOffset) ^ bvMask
	encoded, err := encodeBV(aid)
	if err != nil || encoded != code {
		return "", conversionError
	}
	return fmt.Sprintf("av%d", aid), nil
}

func encodeBV(aid uint64) (string, error) {
	if aid == 0 || aid >= 38_068_692_544 {
		return "", conversionError
	}
	value := (aid ^ bvMask) + bvOffset
	if value >= 38_068_692_544 {
		return "", conversionError
	}
	code := []byte("BV1  4 1 7  ")
	for _, position := range bvPositions {
		code[position] = bvAlphabet[value%58]
		value /= 58
	}
	return string(code), nil
}

func FindSenders(ctx context.Context, hash string) ([]uint64, error) {
	hash = strings.TrimSpace(hash)
	crc, err := strconv.ParseUint(hash, 16, 32)
	if len(hash) > 8 || err != nil {
		return nil, errors.New("请输入一到八位十六进制哈希")
	}
	table := crc32.MakeTable(crc32.IEEE)
	var reverse [256]uint32
	for index, value := range table {
		reverse[value>>24] = uint32(index)
	}
	const initial = ^uint32(0)
	target := uint32(crc) ^ initial
	prefixes := make(map[uint32]uint64, 90000)
	var results []uint64
	for prefix := uint64(1); prefix < 100000; prefix++ {
		if prefix%1000 == 0 && ctx.Err() != nil {
			return nil, ctx.Err()
		}
		key := crc32.ChecksumIEEE([]byte(strconv.FormatUint(prefix, 10))) ^ initial
		if prefix >= 10000 {
			prefixes[key] = prefix
		}
		if key == target {
			results = append(results, prefix)
		}
	}
	var suffixes func(uint32, uint64, uint64, int)
	suffixes = func(state uint32, suffix, factor uint64, depth int) {
		if depth > 0 && prefixes[state] != 0 {
			results = append(results, prefixes[state]*factor+suffix)
		}
		if depth == 6 || depth <= 2 && ctx.Err() != nil {
			return
		}
		index := reverse[state>>24]
		high := (state ^ table[index]) << 8
		for digit := uint64(0); digit <= 9; digit++ {
			suffixes(high|(index^uint32(digit+48)), suffix+digit*factor, factor*10, depth+1)
		}
	}
	suffixes(target, 0, 1, 0)
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	slices.Sort(results)
	return results, nil
}
