// SPDX-License-Identifier: GPL-3.0-or-later

package main

import (
	"flag"
	"path/filepath"
)

func drawingCmd(args []string) error {
	fl := flag.NewFlagSet("drawing", flag.ExitOnError)
	root := fl.String("root", "", "the root")
	accelerated := fl.String("accelerated", "", "false for bitmap backing stores, true to restore WebKit's default")
	fl.Parse(args)
	if *root == "" || fl.NArg() != 0 || (*accelerated != "false" && *accelerated != "true") {
		usage()
	}
	global := filepath.Join(*root, "private/var/mobile/Library/Preferences/.GlobalPreferences.plist")
	var override any // nil removes the override on a GPU host.
	if *accelerated == "false" {
		override = false
	}
	return mergePlist(global, map[string]any{"WebKitDebugAcceleratedDrawingEnabled": override})
}
