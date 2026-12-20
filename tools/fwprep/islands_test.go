// SPDX-License-Identifier: GPL-3.0-or-later

package main

import "testing"

func TestDuoCSSC(t *testing.T) {
	const pc, at = 0x180008000, 0x181000000
	for _, base := range []uint32{0x5ac01800, 0x5ac01c00, 0x5ac02000, 0x1ac06000, 0x11c00000} {
		for _, sf := range []uint32{0, 1 << 31} {
			for _, dead := range []bool{true, false} {
				w := sf | base | 1<<5
				code, nop := islandCode(w, pc, at, dead)
				if nop || len(code) < 2 {
					t.Fatalf("未转换指令 %#x", w)
				}
				last := code[len(code)-1]
				dst := int64(at+4*(len(code)-1)) + int64(int32(last<<6)>>4)
				if last>>26 != 5 || dst != pc+4 {
					t.Fatalf("指令 %#x 返回地址错误 %#x", w, dst)
				}
				if _, nop := islandCode(w|31, pc, at, dead); !nop {
					t.Fatal("未处理零寄存器")
				}
			}
		}
	}
	if c, n := islandCode(0xd503201f, pc, at, false); n || len(c) != 0 {
		t.Fatal("误改普通指令")
	}
}
