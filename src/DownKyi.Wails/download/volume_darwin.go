//go:build darwin && cgo

package download

/*
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/attr.h>
#include <unistd.h>

static int volumeUUID(const char *path, unsigned char *uuid) {
	struct attrlist attrs = {0};
	attrs.bitmapcount = ATTR_BIT_MAP_COUNT;
	attrs.volattr = ATTR_VOL_INFO | ATTR_VOL_UUID;
	struct { uint32_t length; unsigned char uuid[16]; } result = {0};
	if (getattrlist(path, &attrs, &result, sizeof(result), FSOPT_NOFOLLOW) != 0 || result.length < sizeof(result)) {
		return 0;
	}
	memcpy(uuid, result.uuid, 16);
	return 1;
}
*/
import "C"

import (
	"encoding/hex"
	"unsafe"
)

func volumeID(path string) string {
	cpath := C.CString(path)
	defer C.free(unsafe.Pointer(cpath))
	var uuid [16]byte
	if C.volumeUUID(cpath, (*C.uchar)(unsafe.Pointer(&uuid[0]))) == 0 || uuid == [16]byte{} {
		return ""
	}
	return hex.EncodeToString(uuid[:])
}
