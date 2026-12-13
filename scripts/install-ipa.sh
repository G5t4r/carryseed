#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later

# Install an unencrypted .ipa via the Docker web panel or a connected Android device.
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: scripts/install-ipa.sh [--serial SERIAL] <path/to/app.ipa>
       scripts/install-ipa.sh --docker [URL] <path/to/app.ipa>

With --docker, upload an unencrypted IPA to the web panel (default http://127.0.0.1:8080)
and wait up to 60 seconds for the guest installer.

Otherwise, unpack Payload/ from an unencrypted .ipa on the PC and install it into
iDroid's inbox on the connected Android device (requires root `su` or debuggable `run-as`).
The app icon appears on the iOS Home Screen automatically once idroid-installd processes it.

Environment:
  IDROID_WEB_PORT  Local web panel port when URL is omitted (default: 8080)
  ANDROID_SERIAL   Target adb device serial (default: auto-detect USB device)
EOF
}

SERIAL="${ANDROID_SERIAL:-}"
IPA=""
WEB=""

while [ "$#" -gt 0 ]; do
  case "$1" in
    -h|--help)
      usage
      exit 0
      ;;
    --docker)
      WEB="http://127.0.0.1:${IDROID_WEB_PORT:-8080}"
      shift
      case "${1:-}" in
        http://*|https://*) WEB="${1%/}"; shift ;;
      esac
      ;;
    -s|--serial)
      [ "$#" -ge 2 ] || { echo "error: --serial requires an argument" >&2; exit 2; }
      SERIAL="$2"
      shift 2
      ;;
    -*)
      echo "error: unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
    *)
      [ -z "$IPA" ] || { echo "error: unexpected extra argument: $1" >&2; exit 2; }
      IPA="$1"
      shift
      ;;
  esac
done

[ -n "$IPA" ] || { usage >&2; exit 2; }
[ -f "$IPA" ] || { echo "error: file not found: $IPA" >&2; exit 1; }

if [ -n "$WEB" ]; then
  # --upload-file streams from disk even for multi-gigabyte IPAs.
  job="$(curl --fail-with-body -sS -X POST -H 'Content-Type: application/octet-stream' \
    --upload-file "$IPA" "$WEB/api/install")" || { echo "$job" >&2; exit 1; }
  entry="$(python3 -c 'import json,sys; print(json.load(sys.stdin)["entry"])' <<<"$job")"
  echo "$job"
  deadline=$((SECONDS + 60))
  while (( (remaining = deadline - SECONDS) > 0 )); do
    result="$(curl -fsS --max-time "$remaining" "$WEB/api/install/$entry")"
    status="$(python3 -c 'import json,sys
r = json.load(sys.stdin)
print(r["state"] if r.get("done") else "pending")' <<<"$result")"
    if [ "$status" != pending ]; then
      echo "$result"
      [ "$status" = installed ] && exit 0
      exit 1
    fi
    sleep 1
  done
  echo "Timed out waiting for $entry. Last result: $result" >&2
  exit 1
fi

if [ -z "$SERIAL" ]; then
  # Prefer USB-connected device, falling back to first ready device.
  SERIAL="$(adb devices -l | awk 'NR>1 && $2=="device" && /usb:/ {print $1; exit}')"
  if [ -z "$SERIAL" ]; then
    SERIAL="$(adb devices -l | awk 'NR>1 && $2=="device" {print $1; exit}')"
  fi
fi
[ -n "$SERIAL" ] || { echo "error: no connected adb device found" >&2; exit 1; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

APP_NAME="$(python3 - "$IPA" "$TMP" <<'PY'
import os, sys, zipfile

ipa_path, out_dir = sys.argv[1], sys.argv[2]
if not zipfile.is_zipfile(ipa_path):
    sys.stderr.write(f"error: not a valid ZIP/IPA archive: {ipa_path}\n")
    sys.exit(1)

found_payload = False
app_bundle = ""
out_real = os.path.realpath(out_dir)

with zipfile.ZipFile(ipa_path) as zf:
    for info in zf.infolist():
        name = info.filename
        if not name.startswith("Payload/"):
            continue
        found_payload = True
        parts = name.split("/")
        if len(parts) >= 2 and parts[1].endswith(".app") and not app_bundle:
            app_bundle = parts[1]
        dest = os.path.realpath(os.path.join(out_dir, name))
        if dest != out_real and not dest.startswith(out_real + os.sep):
            continue
        if info.is_dir():
            os.makedirs(dest, exist_ok=True)
            continue
        os.makedirs(os.path.dirname(dest), exist_ok=True)
        # Keep symlinks only when they resolve inside their .app bundle.
        mode = (info.external_attr >> 16) & 0o170000
        if mode == 0o120000:
            target = zf.read(info).decode("utf-8", errors="surrogateescape")
            if os.path.isabs(target):
                continue
            bundle_root = (
                os.path.realpath(os.path.join(out_real, "Payload", parts[1]))
                if len(parts) >= 2 and parts[1].endswith(".app")
                else out_real
            )
            resolved = os.path.realpath(os.path.join(os.path.dirname(dest), target))
            if resolved != bundle_root and not resolved.startswith(bundle_root + os.sep):
                continue
            if os.path.lexists(dest):
                os.unlink(dest)
            os.symlink(target, dest)
        else:
            with zf.open(info) as src, open(dest, "wb") as dst:
                while True:
                    chunk = src.read(65536)
                    if not chunk:
                        break
                    dst.write(chunk)
            perm = (info.external_attr >> 16) & 0o777
            if perm:
                os.chmod(dest, perm)

if not found_payload:
    sys.stderr.write(f"error: no Payload/ directory in {ipa_path}\n")
    sys.exit(1)

print(app_bundle or "unknown.app")
PY
)"

ENTRY="$(date +%Y%m%d-%H%M%S)-$$"

echo "Installing $APP_NAME to $SERIAL (inbox entry $ENTRY)..."

# Stream Payload/ into the selected guest's inbox under <entry>.part,
# fix ownership when running as root, rename atomically, and wake idroid-installd.
run_remote() {
  local mode="$1" files="$2"
  local chown_inbox="" chown_part=""
  if [ "$mode" = su ]; then
    chown_inbox='OWNER=$(stat -c %u:%g "$FILES"); chown "$OWNER" "$INBOX"; '
    chown_part='chown -R "$OWNER" "$PART"; '
  fi

  local script b64
  script="set -e; FILES=$files; HOME_DIR=\"\$FILES\"; if [ -f \"\$FILES/device\" ] && [ \"\$(tr -d '\\r\\n ' < \"\$FILES/device\")\" = iPad14,1 ]; then HOME_DIR=\"\$FILES/pad\"; fi; [ -d \"\$HOME_DIR/root\" ] || { echo error: iDroid root is not initialized yet >&2; exit 1; }; INBOX=\"\$HOME_DIR/root/private/var/mobile/Media/iDroidInbox\"; mkdir -p \"\$INBOX\"; ${chown_inbox}PART=\"\$INBOX/$ENTRY.part\"; trap 'rm -rf \"\$PART\"' EXIT; mkdir -p \"\$PART\"; tar -C \"\$PART\" -xf -; ${chown_part}mv \"\$PART\" \"\$INBOX/$ENTRY\"; trap - EXIT; if [ -p \"\$INBOX/.wake\" ]; then timeout 1 sh -c 'printf x > \"\$1\"' _ \"\$INBOX/.wake\" 2>/dev/null || true; fi"
  b64="$(printf '%s' "$script" | base64 | tr -d '\r\n')"

  # macOS's tar stores each file's extended attributes (the com.apple.provenance an unzipped
  # file gets) as an AppleDouble ._NAME beside it; the phone's tar unpacks those as files,
  # and Payload/._NAME.app makes idroid-installd see two apps. COPYFILE_DISABLE leaves them out.
  if [ "$mode" = su ]; then
    COPYFILE_DISABLE=1 tar -C "$TMP" -cf - Payload | adb -s "$SERIAL" shell "su -c \"eval \\\"\\\$(echo $b64 | base64 -d)\\\"\""
  else
    COPYFILE_DISABLE=1 tar -C "$TMP" -cf - Payload | adb -s "$SERIAL" shell "run-as dev.idroid.panel sh -c 'eval \"\$(echo $b64 | base64 -d)\"'"
  fi
}

if adb -s "$SERIAL" shell "su -c true" >/dev/null 2>&1; then
  run_remote su /data/data/dev.idroid.panel/files
elif adb -s "$SERIAL" shell "run-as dev.idroid.panel true" >/dev/null 2>&1; then
  run_remote run-as files
else
  echo "error: neither root (su) nor debuggable app (run-as dev.idroid.panel) is available on $SERIAL" >&2
  exit 1
fi

echo "Done! $APP_NAME queued in iDroidInbox ($ENTRY)."
echo "If iOS is running, it will appear on the Home Screen shortly; otherwise on next boot."
