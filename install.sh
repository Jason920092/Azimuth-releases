#!/bin/bash
# shellcheck disable=SC2016  # the JavaScript passed to js() is meant to stay unexpanded
# EXPERIMENTAL: never run on a Mac yet (2026-12-19); keep the full output of the first try.
# Azimuth installer for macOS: installs the tested 3D Slicer, the newest Azimuth release,
# DentalSegmentator and Azimuth's Python packages, and an Azimuth app in ~/Applications.
#
# Run (no administrator password needed; safe to run again: what is already there is kept):
#   bash install.sh
# In one line, from the public copy:
#   curl -fsSL https://raw.githubusercontent.com/Jason920092/Azimuth-releases/main/install.sh | bash
#
# Where it looks for the release (the three assets tools/build_release.py makes):
#   1. Jason920092/Azimuth-releases (public; no token)
#   2. Jason920092/Azimuth (private): asks once for a read-only fine-grained token, kept in
#      ~/.azimuth/update.json (readable by this user only), where the in-app update reads it.
#
# What goes where (the layout of azimuth/apps/update.py; its install root on a Mac):
#   ~/Applications/3D Slicer <x.y.z>/Slicer.app   the Slicer the release was tested on, by Slicer's
#                                                 official installer (https://download.slicer.org/install.sh)
#   ~/.local/share/Azimuth/                       current.txt, previous.txt, versions/<v>/
#   ~/Applications/Azimuth.app                    opens versions/<current.txt> in that Slicer
#
# On a Mac: no NVIDIA graphics, so automatic segmentation does not run and is
# replaced by a threshold; the PDF report needs a PDF engine the Windows package bundles (the
# HTML report works). Azimuth is tested on Windows only.
#
# Environment overrides (all optional):
#   AZIMUTH_REPO            only this repository (owner/name), instead of the two above
#   AZIMUTH_TOKEN           token to use (not saved), instead of asking
#   AZIMUTH_PRERELEASE      1: take the newest pre-release (beta) even when a stable one exists
#   AZIMUTH_NO_SEGMENTATOR  1: skip DentalSegmentator (install later from the Extensions Manager)
#
# Everything is inside main(), called on the last line, so a cut-off download runs nothing.

set -eu

PUBLIC_REPO="Jason920092/Azimuth-releases"
PRIVATE_REPO="Jason920092/Azimuth"
API="https://api.github.com"
SLICER_INSTALLER="https://download.slicer.org/install.sh"
ROOT="$HOME/.local/share/Azimuth"
SETTINGS="$HOME/.azimuth/update.json"
APPS="$HOME/Applications"

say() { printf '\033[36m==> %s\033[0m\n' "$1"; }
note() { printf '    %s\n' "$1"; }
warn() { printf '\033[33m注意：%s\033[0m\n' "$1" >&2; }
fail() { printf '\n\033[31m安裝沒有完成：%s\n已安裝的部分會保留；問題排除後再執行一次即可。\033[0m\n' "$1" >&2; exit 1; }

# JSON with the JavaScript that comes with macOS (no jq or Python needed).
# js SCRIPT FILE [ARG...]: SCRIPT sees `data` (FILE parsed) and `args`; what it returns is printed.
js() {
  local script="$1"; shift
  /usr/bin/osascript -l JavaScript - "$@" <<EOF
ObjC.import('Foundation');
function run(argv) {
  const text = $.NSString.stringWithContentsOfFileEncodingError(argv[0], $.NSUTF8StringEncoding, null);
  const data = text.isNil() ? null : JSON.parse(text.js);
  const args = argv.slice(1);
  ${script}
}
EOF
}

gh_get() {  # gh_get URL OUT [TOKEN]: HTTP status on stdout
  local h=(-H "Accept: application/vnd.github+json" -H "User-Agent: azimuth-installer" -H "X-GitHub-Api-Version: 2022-11-28")
  if [ -n "${3:-}" ]; then h+=(-H "Authorization: Bearer $3"); fi
  curl -sS -o "$2" -w '%{http_code}' "${h[@]}" "$1" || echo 000
}

# The newest installable release: "version<TAB>prerelease<TAB>json-asset-id" or nothing.
pick_release() {
  js '
    const key = v => { const m = /^(\d+)\.(\d+)\.(\d+)(?:(a|b|rc)(\d+))?$/.exec(v); if (!m) return null;
      const s = {a: 0, b: 1, rc: 2}[m[4]]; return [+m[1], +m[2], +m[3], s === undefined ? 3 : s, +(m[5] || 0)]; };
    const cmp = (x, y) => { for (let i = 0; i < 5; i++) if (x[i] !== y[i]) return x[i] - y[i]; return 0; };
    const ok = (Array.isArray(data) ? data : []).filter(r => !r.draft).map(r => {
      const v = String(r.tag_name).replace(/^v/, ""), k = key(v);
      const info = (r.assets || []).find(a => a.name === `Azimuth-${v}.json`);
      return k && info ? {v, k, pre: !!r.prerelease} : null; }).filter(Boolean);
    const stable = ok.filter(r => !r.pre);
    const pool = stable.length && args[0] !== "1" ? stable : ok;
    pool.sort((x, y) => cmp(y.k, x.k));
    return pool.length ? `${pool[0].v}\t${pool[0].pre ? 1 : 0}` : "";
  ' "$1" "${AZIMUTH_PRERELEASE:-0}"
}

# asset_field RELEASES-FILE VERSION NAME FIELD (url | browser_download_url | size)
asset_field() {
  js '
    const r = data.find(r => String(r.tag_name).replace(/^v/, "") === args[0]);
    const a = r && (r.assets || []).find(a => a.name === args[1]);
    return a ? String(a[args[2]]) : "";
  ' "$1" "$2" "$3" "$4"
}

download_asset() {  # download_asset RELEASES VERSION NAME OUT TOKEN
  local url
  if [ -n "$5" ]; then
    # API URL with the token; curl does not send it on to GitHub's file storage (another host)
    url="$(asset_field "$1" "$2" "$3" url)"
    [ -n "$url" ] || fail "發行版本缺少 $3"
    curl -fsSL -H "Accept: application/octet-stream" -H "User-Agent: azimuth-installer" \
      -H "Authorization: Bearer $5" -o "$4" "$url" || fail "下載 $3 失敗"
  else
    url="$(asset_field "$1" "$2" "$3" browser_download_url)"
    [ -n "$url" ] || fail "發行版本缺少 $3"
    curl -fsSL -H "User-Agent: azimuth-installer" -o "$4" "$url" || fail "下載 $3 失敗"
  fi
}

sha256() { /usr/bin/shasum -a 256 "$1" | cut -d' ' -f1; }

saved_token() {
  [ -f "$SETTINGS" ] || return 0
  js 'return data && data.token ? data.token : "";' "$SETTINGS"
}

ask_token() {
  {
    printf '\n\033[33m第一次安裝要貼一組 Azimuth 的 token（之後開啟 Azimuth 檢查更新也用它）。\033[0m\n'
    printf '  token 請向提供 Azimuth 給你的人索取。\n'
    printf '  （repo 擁有者自己產生：GitHub → Settings → Developer settings → Fine-grained tokens，只選 %s，Contents 選 Read-only）\n\n' "$PRIVATE_REPO"
    printf '貼上 token（畫面不會顯示）：'
  } >/dev/tty
  local t
  IFS= read -rs t </dev/tty
  printf '\n' >/dev/tty
  printf '%s' "$t" | tr -d '[:space:]'
}

save_token() {
  mkdir -p "$(dirname "$SETTINGS")"
  (umask 077; printf '{"token": "%s"}' "$1" >"$SETTINGS")
  chmod 600 "$SETTINGS"
}

# ------------------------------------------------------------------ install the package (update.py install)
# 0.8.0b4 and earlier kept the cases in versions/<v>/cases (azimuth/model/caselocation.py)
move_cases_out() {  # move_cases_out VERSION-DIR: fails when one cannot be moved
  local dest="$HOME/Azimuth Cases" item to k
  [ -d "$1/cases" ] || return 0
  mkdir -p "$dest" || return 1
  while IFS= read -r -d '' item; do
    to="$dest/$(basename "$item")"; k=2
    while [ -e "$to" ]; do to="$dest/$(basename "$item")-$k"; k=$((k + 1)); done
    mv "$item" "$to" || return 1
    note "病例已搬到 $to"
  done < <(find "$1/cases" -mindepth 1 -maxdepth 1 -print0)
}

install_package() {  # install_package ZIP VERSION
  local zip="$1" v="$2" versions="$ROOT/versions" partial unpack
  partial="$versions/$v.partial"
  unpack="$(mktemp -d)"
  rm -rf "$partial"; mkdir -p "$versions"
  /usr/bin/unzip -Z1 "$zip" | while IFS= read -r name; do
    case "$name" in Azimuth/*) ;; *) echo "安裝包結構不正確：$name" >&2; exit 1 ;; esac
    case "/$name/" in */../*) echo "安裝包含不安全的路徑：$name" >&2; exit 1 ;; esac
  done || { rm -rf "$unpack"; fail "安裝包結構不正確"; }
  /usr/bin/ditto -x -k "$zip" "$unpack" || { rm -rf "$unpack"; fail "解壓縮失敗"; }
  mv "$unpack/Azimuth" "$partial"; rm -rf "$unpack"
  say "驗證每個檔案"
  local digest rel
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    digest="${line%%  *}"; rel="${line#*  }"
    if [ ! -f "$partial/$rel" ] || [ "$(sha256 "$partial/$rel")" != "$digest" ]; then
      rm -rf "$partial"; fail "安裝包檔案驗證失敗：$rel"
    fi
  done <"$partial/MANIFEST.sha256"
  local built; built="$(head -n1 "$partial/VERSION")"; built="${built%%+*}"
  [ "$built" = "$v" ] || { rm -rf "$partial"; fail "安裝包內的版本 $built 與發行資訊 $v 不符"; }
  if [ -d "$versions/$v" ]; then
    move_cases_out "$versions/$v" || { rm -rf "$partial"; fail "$versions/$v 裡有病例搬不出來，未安裝"; }
  fi
  rm -rf "${versions:?}/$v"
  mv "$partial" "$versions/$v"
  local old=""
  [ -f "$ROOT/current.txt" ] && old="$(tr -d '[:space:]' <"$ROOT/current.txt")"
  if [ -n "$old" ] && [ "$old" != "$v" ]; then printf '%s\n' "$old" >"$ROOT/previous.txt"; fi
  printf '%s\n' "$v" >"$ROOT/current.txt.tmp" && mv -f "$ROOT/current.txt.tmp" "$ROOT/current.txt"
}

# ------------------------------------------------------------------ 3D Slicer (official installer)
install_slicer() {  # install_slicer VERSION: prints the Slicer executable
  local dir="$APPS/3D Slicer $1" exe
  exe="$dir/Slicer.app/Contents/MacOS/Slicer"
  if [ -x "$exe" ]; then say "3D Slicer $1 已安裝" >&2; printf '%s' "$exe"; return; fi
  say "下載並安裝 3D Slicer $1（官方安裝程式，約 300 MB，會核對 SHA-512）" >&2
  local script; script="$(mktemp)"
  curl -fsSL -o "$script" "$SLICER_INSTALLER" || fail "下載 Slicer 官方安裝程式失敗"
  SLICER_VERSION="$1" SLICER_INSTALL_DIR="$dir" SLICER_NONINTERACTIVE=1 SLICER_IF_EXISTING=reinstall \
    sh "$script" </dev/null >&2 || { rm -f "$script"; fail "3D Slicer 官方安裝程式失敗"; }
  rm -f "$script"
  [ -x "$exe" ] || fail "安裝後找不到 $exe"
  printf '%s' "$exe"
}

# ------------------------------------------------------------------ Azimuth's packages and DentalSegmentator
# BEGIN slicer-setup (the same Python in install.ps1; tests/test_installer.py checks they match)
read -r -d '' SETUP_PY <<'PYEOF' || true
"""Run by the Azimuth installer inside 3D Slicer (--no-main-window --exit-after-startup)."""
import json
import os
import sys

import slicer

app = os.environ["AZIMUTH_SETUP_APP"]
out = {}
try:
    sys.path.insert(0, os.path.join(app, "slicer", "Azimuth"))
    from AzimuthLib import deps

    out["deps"] = "ok" if deps.ensure_dependencies(prompt=False) else "failed"
except Exception as e:  # noqa: BLE001 - reported to the installer, which tells the clinician
    out["deps"] = f"failed: {e}"
if os.environ.get("AZIMUTH_SETUP_SEGMENTATOR", "1") == "1":
    try:
        em = slicer.app.extensionsManagerModel()
        em.interactive = False
        if em.isExtensionInstalled("DentalSegmentator"):
            out["segmentator"] = "already"
        else:
            em.updateExtensionsMetadataFromServer(True, True)
            ok = em.downloadAndInstallExtensionByName("DentalSegmentator", True, True)
            out["segmentator"] = "installed" if ok else "failed"
    except Exception as e:  # noqa: BLE001
        out["segmentator"] = f"failed: {e}"
with open(os.environ["AZIMUTH_SETUP_RESULT"], "w", encoding="utf-8") as f:
    json.dump(out, f)
PYEOF
# END slicer-setup

slicer_setup() {  # slicer_setup SLICER-EXE APP-DIR
  local seg=1; [ "${AZIMUTH_NO_SEGMENTATOR:-0}" = "1" ] && seg=0
  if [ "$seg" = 1 ]; then say "安裝 Azimuth 需要的 Python 套件與 DentalSegmentator 擴充"; else say "安裝 Azimuth 需要的 Python 套件"; fi
  note "第一次約需幾分鐘，畫面上不會有視窗。"
  local dir; dir="$(mktemp -d)"
  printf '%s\n' "$SETUP_PY" >"$dir/setup.py"
  AZIMUTH_SETUP_APP="$2" AZIMUTH_SETUP_RESULT="$dir/result.json" AZIMUTH_SETUP_SEGMENTATOR="$seg" \
    "$1" --no-splash --no-main-window --exit-after-startup --python-script "$dir/setup.py" </dev/null >/dev/null 2>&1 || true
  if [ ! -f "$dir/result.json" ]; then
    warn "沒有完成套件安裝；第一次開 Azimuth 時會再問一次。"
  else
    local deps segr
    deps="$(js 'return data.deps || "";' "$dir/result.json")"
    segr="$(js 'return data.segmentator || "";' "$dir/result.json")"
    [ "$deps" = "ok" ] || warn "Python 套件沒裝好（$deps）；第一次開 Azimuth 時會再問一次。"
    case "$segr" in
      "") ;;
      installed) note "DentalSegmentator 已安裝；Mac 沒有 NVIDIA 顯示卡，不能自動分割，請改用閾值，或開啟在有顯示卡的電腦分割過的病例。" ;;
      already) note "DentalSegmentator 已安裝過。" ;;
      *) warn "DentalSegmentator 沒裝好（$segr）；可之後在 Slicer 的 Extensions Manager 安裝。" ;;
    esac
  fi
  rm -rf "$dir"
}

# ------------------------------------------------------------------ the Azimuth app (the Mac's Azimuth.exe)
make_app() {  # make_app APP-ICON-PNG
  local app="$APPS/Azimuth.app"
  rm -rf "$app"
  mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
  cat >"$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Azimuth</string>
  <key>CFBundleDisplayName</key><string>Azimuth</string>
  <key>CFBundleIdentifier</key><string>local.azimuth.launcher</string>
  <key>CFBundleExecutable</key><string>Azimuth</string>
  <key>CFBundleIconFile</key><string>Azimuth</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>11.0</string>
</dict>
</plist>
PLIST
  # Same start-up as Azimuth.exe (slicer/launcher/AzimuthLauncher.cs): the tested Slicer only.
  cat >"$app/Contents/MacOS/Azimuth" <<'LAUNCH'
#!/bin/bash
ROOT="$HOME/.local/share/Azimuth"
alert() { /usr/bin/osascript -e "display alert \"Azimuth\" message \"$1\" as critical" >/dev/null; exit 1; }
v="$(tr -d '[:space:]' <"$ROOT/current.txt" 2>/dev/null)" || alert "找不到已安裝的 Azimuth，請重新執行安裝程式。"
APP="$ROOT/versions/$v"
[ -f "$APP/slicer/Azimuth/Azimuth.py" ] || alert "找不到 Azimuth $v，請重新執行安裝程式。"
sv="$(tr -d '[:space:]' <"$APP/slicer/slicer-version.txt")"
SLICER="$HOME/Applications/3D Slicer $sv/Slicer.app/Contents/MacOS/Slicer"
[ -x "$SLICER" ] || alert "找不到 3D Slicer $sv（應在 ~/Applications/3D Slicer $sv），請重新執行安裝程式。"
export AZIMUTH_APP=1
exec "$SLICER" --no-splash --additional-module-paths "$APP/slicer/Azimuth" \
  --python-code "from AzimuthLib.ui.startup import enter_app; enter_app()" "$@"
LAUNCH
  chmod +x "$app/Contents/MacOS/Azimuth"
  if [ -f "$1" ]; then
    /usr/bin/sips -s format icns "$1" --out "$app/Contents/Resources/Azimuth.icns" >/dev/null 2>&1 || true
  fi
  printf '%s' "$app"
}

main() {
  [ "$(uname -s)" = "Darwin" ] || fail "這個安裝程式是給 Mac 用的；Windows 請用 install.ps1。"
  for t in curl osascript ditto unzip shasum hdiutil; do
    command -v "$t" >/dev/null 2>&1 || fail "缺少系統工具 $t"
  done
  printf '\nAzimuth — Implant Planning 安裝程式（Mac，實驗性：尚未在 Mac 上測試過）\n\n'

  TMP_DIR="$(mktemp -d)"
  trap 'rm -rf "$TMP_DIR"' EXIT
  local tmp="$TMP_DIR"
  local releases="$tmp/releases.json"

  # 1. find the release
  say "尋找最新版 Azimuth"
  local repos repo code pick="" token="" new_token=0
  if [ -n "${AZIMUTH_REPO:-}" ]; then repos="$AZIMUTH_REPO"; else repos="$PUBLIC_REPO $PRIVATE_REPO"; fi
  for repo in $repos; do
    token="${AZIMUTH_TOKEN:-}"
    code="$(gh_get "$API/repos/$repo/releases?per_page=30" "$releases" "$token")"
    case "$code" in
      200) ;;
      401|403|404)
        if [ "$repo" = "$PUBLIC_REPO" ] && [ -z "${AZIMUTH_REPO:-}" ]; then continue; fi  # public repo not there (yet)
        [ -n "$token" ] || token="$(saved_token)"
        if [ -z "$token" ]; then token="$(ask_token)"; new_token=1; fi
        code="$(gh_get "$API/repos/$repo/releases?per_page=30" "$releases" "$token")"
        if [ "$code" != 200 ] && [ -z "${AZIMUTH_TOKEN:-}" ] && [ "$new_token" = 0 ]; then
          note "之前存的 token 已失效（過期或被撤銷），請貼一組新的。"  # one try with a new token
          token="$(ask_token)"; new_token=1
          code="$(gh_get "$API/repos/$repo/releases?per_page=30" "$releases" "$token")"
        fi
        [ "$code" = 200 ] || fail "GitHub 拒絕存取：token 無效、過期，或沒有這個 repo 的讀取權限。"
        ;;
      *) fail "連不到 GitHub（HTTP $code）：請確認網路" ;;
    esac
    pick="$(pick_release "$releases")"
    [ -n "$pick" ] && break
  done
  [ -n "$pick" ] || fail "還沒有可安裝的 Azimuth 發行版本（GitHub Releases 是空的）。"
  local v pre; v="$(printf '%s' "$pick" | cut -f1)"; pre="$(printf '%s' "$pick" | cut -f2)"
  if [ "$pre" = 1 ]; then note "Azimuth $v（beta），來自 $repo"; else note "Azimuth $v，來自 $repo"; fi

  local info="$tmp/Azimuth-$v.json"
  download_asset "$releases" "$v" "Azimuth-$v.json" "$info" "$token"
  local iv sv zipname zipsha zipsize
  iv="$(js 'return data.version || "";' "$info")"
  [ "$iv" = "$v" ] || fail "版本資訊檔與版號不符（$iv ≠ $v）"
  sv="$(js 'return data.slicer || "";' "$info")"
  zipname="$(js 'return data.zip || "";' "$info")"
  zipsha="$(js 'return (data.sha256 || "").toLowerCase();' "$info")"
  zipsize="$(js 'return String(Math.round((data.size || 0) / 1048576));' "$info")"

  # 2. 3D Slicer
  local slicer_exe; slicer_exe="$(install_slicer "$sv")"

  # 3. Azimuth (kept when this version is already installed and intact)
  local cur=""
  [ -f "$ROOT/current.txt" ] && cur="$(tr -d '[:space:]' <"$ROOT/current.txt")"
  if [ "$cur" = "$v" ] && [ -f "$ROOT/versions/$v/MANIFEST.sha256" ]; then
    say "Azimuth $v 已安裝"
  else
    say "下載 Azimuth $v（$zipsize MB）"
    local zip="$tmp/$zipname"
    download_asset "$releases" "$v" "$zipname" "$zip" "$token"
    say "驗證下載檔"
    [ "$(sha256 "$zip")" = "$zipsha" ] || fail "下載檔的 SHA-256 與發行資訊不符：檔案損毀或被更改，未安裝"
    say "安裝到 $ROOT"
    install_package "$zip" "$v"
  fi

  # 4. Python packages, DentalSegmentator
  slicer_setup "$slicer_exe" "$ROOT/versions/$v"

  # 5. the app, token
  local app; app="$(make_app "$ROOT/versions/$v/slicer/Azimuth/Resources/Icons/Azimuth.png")"
  note "已建立 $app（可從 Launchpad 或 Spotlight 開啟，也可拖到 Dock）。"
  if [ "$new_token" = 1 ] && [ -n "$token" ]; then save_token "$token"; note "已把 token 存好（只有這個使用者能讀），之後開啟時的更新檢查會用它。"; fi

  printf '\n\033[32m完成：Azimuth %s 與 3D Slicer %s 已安裝。從「應用程式」裡的 Azimuth 開啟。\033[0m\n' "$v" "$sv"
  note "Azimuth 只在 Windows 上完整測試過；Mac 上自動分割會很慢，PDF 報表可能無法產生（HTML 報表可用）。"
}

main "$@"
