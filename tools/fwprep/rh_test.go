// SPDX-License-Identifier: GPL-3.0-or-later

package main

import (
	"io"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

var machO = string([]byte{0xcf, 0xfa, 0xed, 0xfe, 1, 2, 3, 4})

// A fake roothide bootstrap and Sileo package, with rhInputs pointing at them.
func fakeRoothideInputs(t *testing.T, cache string) {
	t.Helper()
	boot := makeTar(t, []tarEntry{
		{name: "./", dir: true},
		{name: "./.jbroot", link: "."},
		{name: "./bin/", dir: true},
		{name: "./bin/sh", body: machO},
		{name: "./usr/bin/", dir: true},
		{name: "./usr/bin/dpkg", body: machO},
		{name: "./sbin/", dir: true},
		{name: "./usr/bin/launchctl", body: "stock launchctl"},
		{name: "./usr/lib/", dir: true},
		{name: "./usr/lib/.jbroot", link: "../../.jbroot"},
		{name: "./Library/dpkg/", dir: true},
		{name: "./Library/dpkg/status", body: "Package: dpkg\nStatus: install ok installed\nVersion: 1\n", mode: 0o644},
		{name: "./etc/apt/sources.list.d/", dir: true},
		{name: "./etc/apt/sources.list.d/procursus.sources", body: "URIs: https://apt.procurs.us/\n", mode: 0o644},
		{name: "./private/", dir: true},
		{name: "./private/var", link: "../var"},
		{name: "./var/", dir: true},
		{name: "./var/lib/", dir: true},
		{name: "./var/lib/dpkg", link: ".jbroot/Library/dpkg"},
		{name: "./var/mobile/", dir: true},
		{name: "./var/tmp", link: "../tmp"},
		{name: "./tmp/", dir: true},
		{name: "./../escape", body: "no"},
	})
	ctl := gz(makeTar(t, []tarEntry{{name: "./control", body: "Package: org.coolstar.sileo\nVersion: 2.5.1-12\n", mode: 0o644}}))
	data := gz(makeTar(t, []tarEntry{
		{name: "./Applications/", dir: true},
		{name: "./Applications/Sileo.app/", dir: true},
		{name: "./Applications/Sileo.app/Info.plist", body: "plist", mode: 0o644},
		{name: "./Applications/Sileo.app/Sileo", body: machO},
		{name: "./Applications/Sileo.app/giveMeRoot", body: machO, mode: 0o4755},
		{name: "./Applications/Sileo.app/Frameworks/", dir: true},
		{name: "./Applications/Sileo.app/Frameworks/A.dylib", body: machO},
	}))
	deb := makeDeb(ctl, data)
	os.MkdirAll(cache, 0o755)
	os.WriteFile(filepath.Join(cache, "rh-bootstrap.tar"), boot, 0o644)
	os.WriteFile(filepath.Join(cache, "rh-sileo.deb"), deb, 0o644)
	saved := rhInputs
	t.Cleanup(func() { rhInputs = saved })
	rhInputs = []struct{ name, url, sha256 string }{
		{"rh-bootstrap.tar", "https://invalid/bootstrap.tar", sum(boot)},
		{"rh-sileo.deb", "https://invalid/sileo.deb", sum(deb)},
	}
}

func link(t *testing.T, p string) string {
	t.Helper()
	l, err := os.Readlink(p)
	if err != nil {
		t.Fatal(err)
	}
	return l
}

func TestRoothideName(t *testing.T) {
	for i := 0; i < 50; i++ {
		name, err := rhNewName()
		if err != nil || !rhIsName(name) {
			t.Fatalf("%q is not a jbroot name (%v)", name, err)
		}
	}
	// Bootstrap's own: the one the survey laid out by hand.
	if !rhIsName(".jbroot-C3667980CD5566A2") {
		t.Error("a valid name is refused")
	}
	for _, bad := range []string{".jbroot-C3667980CD5566A3", ".jbroot-c3667980cd5566a2", ".jbroot-C3667980CD5566A", "jbroot-C3667980CD5566A2"} {
		if rhIsName(bad) {
			t.Errorf("%q is taken for a jbroot name", bad)
		}
	}
}

func TestRoothideInstallAndRefresh(t *testing.T) {
	dir := t.TempDir()
	root, cache := filepath.Join(dir, "root"), filepath.Join(dir, "cache")
	fakeRoothideInputs(t, cache)
	os.MkdirAll(filepath.Join(root, "usr/libexec"), 0o755)
	os.WriteFile(filepath.Join(root, "usr/libexec/idroid-pkgclient"), []byte("client"), 0o755)
	if err := rhInstallOrRefresh(root, cache, false); err != nil {
		t.Fatal(err)
	}
	name := rhFind(root)
	if name == "" || !rhInstalled(root) {
		t.Fatalf("no jbroot after installing (%q)", name)
	}
	jb, sec := filepath.Join(rhBundleDir(root), name), filepath.Join(rhSharedDir(root), name)

	if _, err := os.Lstat(filepath.Join(dir, "escape")); err == nil {
		t.Error("an entry escaped the jbroot")
	}
	// var and tmp live in the second directory, as Bootstrap lays them out.
	if l := link(t, filepath.Join(jb, "var")); l != "private/var" {
		t.Errorf("var -> %s", l)
	}
	if l := link(t, filepath.Join(jb, "private/var")); l != "/var/mobile/Containers/Shared/AppGroup/"+name+"/var" {
		t.Errorf("private/var -> %s", l)
	}
	if l := link(t, filepath.Join(jb, "tmp")); l != "var/tmp" {
		t.Errorf("tmp -> %s", l)
	}
	if l := link(t, filepath.Join(sec, ".jbroot")); l != rhGuest(name) {
		t.Errorf("the second directory's .jbroot -> %s", l)
	}
	for _, d := range []string{"var/lib/apt/lists/partial", "var/cache/apt/archives/partial", "var/tmp", "var/mobile/Library/Preferences"} {
		if !isDir(filepath.Join(sec, d)) {
			t.Errorf("%s is missing", d)
		}
	}
	// Sileo, its .jbroot links where its Mach-Os are, and its records in dpkg's database.
	if l := link(t, filepath.Join(jb, "Applications/Sileo.app/.jbroot")); l != "../../.jbroot" {
		t.Errorf("Sileo.app/.jbroot -> %s", l)
	}
	if l := link(t, filepath.Join(jb, "Applications/Sileo.app/Frameworks/.jbroot")); l != "../../../.jbroot" {
		t.Errorf("Frameworks/.jbroot -> %s", l)
	}
	if _, err := os.Lstat(filepath.Join(jb, "Applications/.jbroot")); err == nil {
		t.Error("a directory without a Mach-O got a .jbroot link")
	}
	status := read(t, filepath.Join(jb, "Library/dpkg/status"))
	for _, want := range []string{"Package: org.coolstar.sileo\nStatus: install ok installed\nVersion: 2.5.1-12\n",
		"Package: firmware\n", "Architecture: iphoneos-arm64e\n"} {
		if !strings.Contains(status, want) {
			t.Errorf("status has no %q:\n%s", want, status)
		}
	}
	if list := read(t, filepath.Join(jb, "Library/dpkg/info/org.coolstar.sileo.list")); !strings.Contains(list, "\n/Applications/Sileo.app/Sileo\n") {
		t.Errorf("Sileo's list:\n%s", list)
	}
	if s := read(t, filepath.Join(jb, "etc/apt/sources.list.d/procursus.sources")); !strings.Contains(s, "roothide.github.io/procursus") {
		t.Errorf("procursus.sources:\n%s", s)
	}
	// The helpers are the package client, diverted as dpkg sees them from the jbroot.
	for _, p := range []string{"usr/bin/sbreload", "usr/bin/launchctl", "sbin/reboot", "Applications/Sileo.app/giveMeRoot"} {
		if got := read(t, filepath.Join(jb, p)); got != "client" {
			t.Errorf("%s is %q", p, got)
		}
	}
	if st, _ := os.Stat(filepath.Join(jb, "Applications/Sileo.app/giveMeRoot")); st.Mode()&os.ModeSetuid != 0 {
		t.Error("giveMeRoot is still set-user-ID")
	}
	if got := read(t, filepath.Join(jb, "usr/bin/launchctl.distrib")); got != "stock launchctl" {
		t.Errorf("launchctl.distrib is %q", got)
	}
	if div := read(t, filepath.Join(jb, "Library/dpkg/diversions")); !strings.Contains(div, "/usr/bin/uicache\n/usr/bin/uicache.distrib\n:\n") {
		t.Errorf("diversions:\n%s", div)
	}
	if u := read(t, filepath.Join(jb, "usr/bin/uicache")); !strings.Contains(u, "d=/rootfs/private/var/mobile/Media/iDroidInbox\n") || !strings.Contains(u, "> $d/.wake") {
		t.Errorf("uicache:\n%s", u)
	}
	if _, err := os.Lstat(filepath.Join(root, "bin/sh")); err == nil {
		t.Error("roothide made iOS a /bin/sh")
	}

	// A second start keeps the jbroot and what the user changed.
	os.WriteFile(filepath.Join(jb, "etc/apt/sources.list.d/mine.sources"), []byte("mine"), 0o644)
	if err := rhInstallOrRefresh(root, cache, false); err != nil {
		t.Fatal(err)
	}
	if rhFind(root) != name || read(t, filepath.Join(jb, "etc/apt/sources.list.d/mine.sources")) != "mine" {
		t.Error("refreshing replaced the jbroot")
	}

	// Rootless cannot go in beside it.
	if err := jbCmd([]string{"-root", root, "-cache", cache, "-offline"}); err == nil || !strings.Contains(err.Error(), "roothide") {
		t.Errorf("rootless installed beside roothide: %v", err)
	}
}

func TestRoothideRefusedBesideRootless(t *testing.T) {
	dir := t.TempDir()
	root, cache := filepath.Join(dir, "root"), filepath.Join(dir, "cache")
	fakeRoothideInputs(t, cache)
	os.MkdirAll(filepath.Join(root, "private/var/jb"), 0o755)
	if err := rhInstallOrRefresh(root, cache, false); err == nil || !strings.Contains(err.Error(), "rootless") {
		t.Errorf("roothide installed beside rootless: %v", err)
	}
	if rhPresent(root) {
		t.Error("roothide left something behind")
	}
}

func TestRoothideInterruptedFirstInstallIsRedone(t *testing.T) {
	dir := t.TempDir()
	root, cache := filepath.Join(dir, "root"), filepath.Join(dir, "cache")
	fakeRoothideInputs(t, cache)
	if err := rhInstallOrRefresh(root, cache, false); err != nil {
		t.Fatal(err)
	}
	name := rhFind(root)
	jb := filepath.Join(rhBundleDir(root), name)
	// Cut short after the bootstrap: the marker is there, Sileo is not.
	os.WriteFile(rhPending(root), []byte(name+"\n"), 0o644)
	os.RemoveAll(filepath.Join(jb, "Applications"))
	if rhInstalled(root) {
		t.Fatal("a cut-short unpacking counts as installed")
	}
	if err := rhInstallOrRefresh(root, cache, false); err != nil {
		t.Fatal(err)
	}
	if rhFind(root) != name || !isFile(filepath.Join(jb, "Applications/Sileo.app/Sileo")) || !rhInstalled(root) {
		t.Error("the unpacking was not done again under the same name")
	}
}

func TestRoothideRemove(t *testing.T) {
	dir := t.TempDir()
	root, cache := filepath.Join(dir, "root"), filepath.Join(dir, "cache")
	fakeRoothideInputs(t, cache)
	if err := rhInstallOrRefresh(root, cache, false); err != nil {
		t.Fatal(err)
	}
	name := rhFind(root)
	// An app's own container beside the jbroot stays.
	app := filepath.Join(rhBundleDir(root), "0D9E2B54-0000-4000-8000-000000000000")
	os.MkdirAll(app, 0o755)
	if out := captureStdout(t, func() { jbCmd([]string{"-status", "-root", root}) }); out != "roothide "+rhGuest(name)+"\n" {
		t.Errorf("status: %q", out)
	}
	if err := jbCmd([]string{"-remove", "-root", root, "-cache", cache}); err != nil {
		t.Fatal(err)
	}
	for _, p := range []string{filepath.Join(rhBundleDir(root), name), filepath.Join(rhSharedDir(root), name), rhRemoving(root), cache} {
		if _, err := os.Lstat(p); err == nil {
			t.Errorf("%s is still there", p)
		}
	}
	if !isDir(app) {
		t.Error("removing roothide took an app's container")
	}
	if rhPresent(root) || jbPresent(root) {
		t.Error("packages still present after removal")
	}
	if out := captureStdout(t, func() { jbCmd([]string{"-status", "-root", root}) }); out != "" {
		t.Errorf("status after removal: %q", out)
	}
}

func TestRoothideRemoveFinishesCutShortRemoval(t *testing.T) {
	root := t.TempDir()
	os.MkdirAll(filepath.Join(rhRemoving(root), "0.jbroot-C3667980CD5566A2/usr"), 0o755)
	if !rhPresent(root) {
		t.Fatal("a cut-short removal does not count as present")
	}
	if err := rhRemove(root); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Lstat(rhRemoving(root)); err == nil {
		t.Error("the cut-short removal was not finished")
	}
}

func captureStdout(t *testing.T, f func()) string {
	t.Helper()
	r, w, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	saved := os.Stdout
	os.Stdout = w
	f()
	os.Stdout = saved
	w.Close()
	out, _ := io.ReadAll(r)
	return string(out)
}
