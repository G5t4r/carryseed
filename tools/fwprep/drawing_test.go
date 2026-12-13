// SPDX-License-Identifier: GPL-3.0-or-later

package main

import (
	"path/filepath"
	"testing"
)

func TestDrawing(t *testing.T) {
	root := t.TempDir()
	global := filepath.Join(root, "private/var/mobile/Library/Preferences/.GlobalPreferences.plist")
	run := func(mode string) map[string]any {
		t.Helper()
		if err := drawingCmd([]string{"-root", root, "-accelerated=" + mode}); err != nil {
			t.Fatal(err)
		}
		return readDict(t, global)
	}
	if doc := run("true"); len(doc) != 0 {
		t.Fatalf("expected an empty plist, got %#v", doc)
	}
	if err := writePlist(global, map[string]any{"AppleLocale": "fr_FR"}); err != nil {
		t.Fatal(err)
	}
	for _, mode := range []string{"false", "false", "true", "true"} {
		doc := run(mode)
		value, present := doc["WebKitDebugAcceleratedDrawingEnabled"]
		if doc["AppleLocale"] != "fr_FR" || present != (mode == "false") || (present && value != false) {
			t.Fatalf("-accelerated=%s: %#v", mode, doc)
		}
	}
}
