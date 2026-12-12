#!/usr/bin/env bash
# Builds a Linux x86_64 Wine WoW64 archive from an upstream wine-mirror/wine commit with the
# changes in patches/.
#
#   build.sh <commit-sha> <out-dir>
#
# Writes wine-wow64-linux-x86_64.tar.xz, SHA256SUMS, and notes.md to <out-dir>.
# Exit 3 means a patch does not fit this upstream commit; any other failure is the build's.
set -euo pipefail
export LC_ALL=C
shopt -s nullglob

ref=${1:?usage: build.sh <commit-sha> <out-dir>}
[[ $ref =~ ^[0-9a-f]{7,40}$ ]] || { echo "Expected a git commit SHA: $ref" >&2; exit 1; }
mkdir -p "${2:?usage: build.sh <commit-sha> <out-dir>}"
out=$(cd "$2" && pwd)
here=$(cd "$(dirname "$0")" && pwd)
upstream=wine-mirror/wine
archive=wine-wow64-linux-x86_64.tar.xz
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

say() { printf '\n== %s\n' "$*"; }

say "fetch upstream $upstream @ $ref"
mkdir -p "$work/src"
git -C "$work/src" init --quiet
git -C "$work/src" remote add origin "https://github.com/$upstream.git"
git -C "$work/src" fetch --quiet --depth 1 origin "$ref"
git -C "$work/src" checkout --quiet FETCH_HEAD
commit=$(git -C "$work/src" rev-parse HEAD)
short=${commit:0:7}
version=$(sed -n 's/^Wine version //p' "$work/src/VERSION" | tr -cd 'A-Za-z0-9._-')
[ -n "$version" ] || { echo "Could not parse VERSION file." >&2; exit 1; }
echo "Upstream Wine $version ($commit)"

cd "$work/src"
git config user.name "wine-fork build"
git config user.email "build@wine-fork.invalid"

dirs=("$here"/patches/*/)
printf 'Upstream commit: [%s](https://github.com/%s/commit/%s) (Wine %s).\n\n' \
  "$short" "$upstream" "$commit" "$version" > "$work/notes.md"

if ((${#dirs[@]} > 0)); then
  echo "Built with these changes:" >> "$work/notes.md"
  echo >> "$work/notes.md"
  for dir in "${dirs[@]}"; do
    name=$(basename "$dir")
    title=$(head -n 1 "$dir/title")
    say "patches/$name: $title"
    fitted=
    for patch in "$dir"*.patch; do
      if git apply --index --3way "$patch" > "$work/apply.log" 2>&1 &&
        [ -z "$(git diff --name-only --diff-filter=U)" ]; then
        fitted=$(basename "$patch")
        break
      fi
      echo "$(basename "$patch") does not fit:"
      tail -n 20 "$work/apply.log"
      git reset --quiet --hard
      git clean --quiet -fd
    done
    if [ -z "$fitted" ]; then
      echo "No patch in patches/$name fits $commit. Add one for this commit." >&2
      exit 3
    fi
    git -c commit.gpgsign=false commit --quiet --no-verify -m "carry patches/$name ($fitted)"
    echo "carried as $fitted"
    printf -- "- %s (\`patches/%s\`)\n" "$title" "$name" >> "$work/notes.md"
  done
else
  echo "Built directly from upstream without local patches." >> "$work/notes.md"
fi

# Use ccache transparently when available on the runner.
if command -v ccache >/dev/null 2>&1; then
  mkdir -p "$work/ccache-bin"
  for tool in gcc g++ x86_64-w64-mingw32-gcc i686-w64-mingw32-gcc; do
    if command -v "$tool" >/dev/null 2>&1; then
      ln -sf "$(command -v ccache)" "$work/ccache-bin/$tool"
    fi
  done
  export PATH="$work/ccache-bin:$PATH"
  export CCACHE_BASEDIR="$work"
  export CCACHE_NOHASHDIR=1
  export CCACHE_SLOPPINESS=time_macros
  ccache -z || true
fi

say "configure Wine WoW64 (x86_64,i386)"
mkdir -p "$work/build" "$work/stage"
cd "$work/build"
export CFLAGS="-O2"
export CROSSCFLAGS="-O2"
"$work/src/configure" \
  --prefix=/usr \
  --enable-archs=x86_64,i386 \
  --disable-tests \
  --with-x \
  --with-freetype \
  --with-fontconfig \
  --with-mingw \
  --without-alsa \
  --without-capi \
  --without-coreaudio \
  --without-cups \
  --without-dbus \
  --without-ffmpeg \
  --without-gettext \
  --without-gettextpo \
  --without-gphoto \
  --without-gnutls \
  --without-gssapi \
  --without-gstreamer \
  --without-hwloc \
  --without-krb5 \
  --without-netapi \
  --without-opencl \
  --without-opengl \
  --without-oss \
  --without-pcap \
  --without-pcsclite \
  --without-pulse \
  --without-sane \
  --without-sdl \
  --without-udev \
  --without-usb \
  --without-v4l2 \
  --without-va \
  --without-vulkan \
  --without-wayland

say "compile Wine WoW64"
make -j"$(nproc)"

say "install to staging tree"
make install DESTDIR="$work/stage"

if command -v ccache >/dev/null 2>&1; then
  ccache -s || true
fi

say "audit ELF shared library dependencies"
allowed='^(libc|libm|libdl|libpthread|librt|libresolv|libgcc_s|libunwind|libX11|libXext|libfreetype|libfontconfig|ld-linux-x86-64|ntdll|win32u)\.so(\.[0-9]+)*$'
bad_deps=()
while IFS= read -r -d '' elf; do
  if readelf -h "$elf" >/dev/null 2>&1; then
    while IFS= read -r lib; do
      if ! [[ $lib =~ $allowed ]]; then
        bad_deps+=("${elf#"$work/stage/usr/"} -> $lib")
      fi
    done < <(readelf -d "$elf" | sed -n 's/.*(NEEDED).*Shared library: \[\(.*\)\]/\1/p')
  fi
done < <(find "$work/stage/usr/bin" "$work/stage/usr/lib/wine/x86_64-unix" -type f -print0)
if ((${#bad_deps[@]} > 0)); then
  printf 'Unexpected shared library dependency:\n' >&2
  printf '  %s\n' "${bad_deps[@]}" >&2
  exit 1
fi
echo "ELF dependencies clean."

say "headless smoke and patch checks"
export WINEPREFIX="$work/prefix"
export WINEDEBUG=-all
export WINEDLLOVERRIDES='mscoree,mshtml=;winemenubuilder.exe=d'
wine_bin="$work/stage/usr/bin/wine"
wineserver_bin="$work/stage/usr/bin/wineserver"

actual_version=$("$wine_bin" --version)
echo "wine --version: $actual_version"
[[ $actual_version == *"wine-$version"* ]] || {
  echo "Expected wine-$version in version output, got: $actual_version" >&2
  exit 1
}

# Build a small 32-bit test executable verifying our patched winhlp32 resources, riched20 table
# cell painting, and mono font metrics.
cat > "$work/check.c" <<'CEOF'
#include <windows.h>
#include <richedit.h>
#include <stdio.h>
#include <string.h>

static DWORD CALLBACK stream_in(DWORD_PTR cookie, LPBYTE buf, LONG cb, LONG *pcb)
{
    const char **p = (const char **)cookie;
    size_t rem = strlen(*p);
    LONG n = (LONG)(rem < (size_t)cb ? rem : (size_t)cb);
    memcpy(buf, *p, n);
    *p += n;
    *pcb = n;
    return 0;
}

static int check_winhlp32_resources(void)
{
    HMODULE mod = LoadLibraryExA("C:\\windows\\system32\\winhlp32.exe", NULL, LOAD_LIBRARY_AS_DATAFILE);
    HRSRC idx, srch;
    if (!mod) { fprintf(stderr, "FAIL: cannot load winhlp32.exe\n"); return 1; }
    idx = FindResourceA(mod, MAKEINTRESOURCEA(0x150), RT_DIALOG);
    srch = FindResourceA(mod, MAKEINTRESOURCEA(0x152), RT_DIALOG);
    if (!idx || !srch) { fprintf(stderr, "FAIL: missing IDD_INDEX or IDD_SEARCH\n"); FreeLibrary(mod); return 1; }
    /* Verify "Not yet implemented" is gone from IDD_SEARCH dialog template. */
    HGLOBAL hg = LoadResource(mod, srch);
    DWORD sz = SizeofResource(mod, srch);
    const WCHAR *p = (const WCHAR *)LockResource(hg);
    const WCHAR needle[] = L"Not yet implemented";
    size_t nlen = wcslen(needle);
    for (DWORD i = 0; i + nlen <= sz / sizeof(WCHAR); i++)
    {
        if (!memcmp(p + i, needle, nlen * sizeof(WCHAR)))
        {
            fprintf(stderr, "FAIL: IDD_SEARCH still says Not yet implemented\n");
            FreeLibrary(mod);
            return 1;
        }
    }
    FreeLibrary(mod);
    printf("PASS: winhlp32 Index and Search dialog resources present\n");
    return 0;
}

static int check_riched20_table_clip(void)
{
    HMODULE re = LoadLibraryA("riched20.dll");
    HWND hwnd;
    const char *rtf =
        "{\\rtf1\\ansi{\\fonttbl{\\f0 Arial;}}"
        "\\trowd\\cellx2400\\cellx4800"
        "\\intbl\\f0\\fs24\\sb0\\sa0 MMMMMMMM\\par MMMMMMMM\\par MMMMMMMM\\cell"
        "\\intbl\\f0\\fs24\\sb240\\sa240 Right\\par Right\\cell\\row}";
    const char *cur = rtf;
    EDITSTREAM es = { (DWORD_PTR)&cur, 0, stream_in };
    HDC hdc;
    BITMAPINFO bmi;
    void *bits = NULL;
    HBITMAP bmp, old;
    int x, y, dark = 0;

    if (!re) { fprintf(stderr, "FAIL: cannot load riched20.dll\n"); return 1; }
    hwnd = CreateWindowExA(0, "RichEdit20A", "", WS_POPUP | ES_MULTILINE, 0, 0, 400, 200, NULL, NULL, NULL, NULL);
    if (!hwnd) { fprintf(stderr, "FAIL: cannot create RichEdit20A\n"); return 1; }
    SendMessageA(hwnd, EM_STREAMIN, SF_RTF, (LPARAM)&es);
    memset(&bmi, 0, sizeof(bmi));
    bmi.bmiHeader.biSize = sizeof(bmi.bmiHeader);
    bmi.bmiHeader.biWidth = 400;
    bmi.bmiHeader.biHeight = -200;
    bmi.bmiHeader.biPlanes = 1;
    bmi.bmiHeader.biBitCount = 32;
    hdc = CreateCompatibleDC(NULL);
    bmp = CreateDIBSection(hdc, &bmi, DIB_RGB_COLORS, &bits, NULL, 0);
    old = SelectObject(hdc, bmp);
    PatBlt(hdc, 0, 0, 400, 200, WHITENESS);
    SendMessageA(hwnd, WM_PRINTCLIENT, (WPARAM)hdc, PRF_CLIENT | PRF_ERASEBKGND);

    /* Column 0 spans roughly x=0..150; check that lines 1..2 (y=12..40) still have text pixels
     * rather than being wiped by column 1's \sb240/\sa240 PatBlt. */
    for (y = 12; y < 48; y++)
    {
        const DWORD *row = (const DWORD *)bits + y * 400;
        for (x = 4; x < 120; x++)
            if ((row[x] & 0x00FFFFFF) != 0x00FFFFFF) dark++;
    }
    SelectObject(hdc, old);
    DeleteObject(bmp);
    DeleteDC(hdc);
    DestroyWindow(hwnd);
    if (dark < 20)
    {
        fprintf(stderr, "FAIL: riched20 table left column erased (dark=%d)\n", dark);
        return 1;
    }
    printf("PASS: riched20 table cell decoration clipped (dark=%d)\n", dark);
    return 0;
}

static BOOL is_above(HWND a, HWND b)
{
    HWND h;
    for (h = GetWindow(a, GW_HWNDNEXT); h; h = GetWindow(h, GW_HWNDNEXT))
        if (h == b) return TRUE;
    return FALSE;
}

static int check_activate_zorder(void)
{
    HWND w1, w2, owned;
    int rc = 0;

    w1 = CreateWindowExA(0, "Static", "w1", WS_OVERLAPPEDWINDOW | WS_VISIBLE,
                         20, 20, 300, 200, NULL, NULL, NULL, NULL);
    owned = CreateWindowExA(0, "Static", "owned", WS_POPUP | WS_CAPTION | WS_VISIBLE,
                            40, 40, 200, 120, w1, NULL, NULL, NULL);
    w2 = CreateWindowExA(0, "Static", "w2", WS_OVERLAPPEDWINDOW | WS_VISIBLE,
                         60, 60, 300, 200, NULL, NULL, NULL, NULL);
    if (!w1 || !owned || !w2)
    {
        fprintf(stderr, "FAIL: cannot create test windows for Z-order check\n");
        return 1;
    }

    SetForegroundWindow(w2);
    if (!is_above(w2, w1))
    {
        fprintf(stderr, "FAIL: activating w2 did not raise w2 above w1\n");
        rc = 1;
    }

    SetForegroundWindow(w1);
    if (!is_above(owned, w1) || !is_above(w1, w2))
    {
        fprintf(stderr, "FAIL: activating w1 did not keep owned above w1 and w1 above w2\n");
        rc = 1;
    }

    SetForegroundWindow(w2);
    if (!is_above(w2, w1))
    {
        fprintf(stderr, "FAIL: re-activating w2 did not raise w2 back above w1\n");
        rc = 1;
    }

    DestroyWindow(owned);
    DestroyWindow(w2);
    DestroyWindow(w1);
    if (!rc) printf("PASS: activated windows raise in Z-order while keeping owned windows above owner\n");
    return rc;
}

int main(void)
{
    int rc = 0;
    rc |= check_winhlp32_resources();
    rc |= check_riched20_table_clip();
    rc |= check_activate_zorder();
    return rc;
}
CEOF
i686-w64-mingw32-gcc -O2 -Wall -o "$work/check.exe" "$work/check.c" -lgdi32 -luser32

xvfb_pid=
if [ -z "${DISPLAY:-}" ]; then
  Xvfb :99 -screen 0 1024x768x24 -nolisten tcp >/dev/null 2>&1 &
  xvfb_pid=$!
  export DISPLAY=:99
  sleep 1
fi
cleanup_display() {
  "$wineserver_bin" -k >/dev/null 2>&1 || true
  if [ -n "$xvfb_pid" ]; then kill "$xvfb_pid" >/dev/null 2>&1 || true; fi
  rm -rf "$work"
}
trap cleanup_display EXIT

"$wine_bin" wineboot --init
"$wineserver_bin" --wait
"$wine_bin" cmd /c "echo wine-ok" | grep -q 'wine-ok'
"$wine_bin" "$work/check.exe"
"$wineserver_bin" --wait

say "package $archive"
tar -C "$work/stage/usr" -cJf "$out/$archive" bin lib share
cp "$work/notes.md" "$out/notes.md"
(cd "$out" && sha256sum "$archive" > SHA256SUMS)
say "done: $(cat "$out/SHA256SUMS")"
