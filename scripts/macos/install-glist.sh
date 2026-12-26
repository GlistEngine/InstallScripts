version="0.9.0"
echo "Installation script version $version"

# ---- helper: pull values from metadata JSON ----
# jq-free, BSD-grep-friendly extraction. Each "key" maps to a JSON string field.
metadata_get() {
    local json="$1"
    local key="$2"
    printf '%s' "$json" | sed -n "s/.*\"$key\"[[:space:]]*:[[:space:]]*\"\\([^\"]*\\)\".*/\\1/p" | head -1
}

# ---- args ----
# Each can also come from the environment, for runs that cannot pass flags
# (Glist Studio sets them):
#   --skip-brew                                      leave Homebrew (MacPorts on Intel) and its packages alone
#   --github-user NAME   GLIST_GITHUB_USERNAME=NAME  clone NAME's forks (default: GlistEngine)
#   --unattended         GLIST_UNATTENDED=1          ask nothing; sudo may still ask for a password
#   --no-eclipse         GLIST_NO_ECLIPSE=1          skip Eclipse: no Gatekeeper change, signing or /Applications link
skip_brew=false
username="${GLIST_GITHUB_USERNAME:-}"
unattended="${GLIST_UNATTENDED:-}"
no_eclipse="${GLIST_NO_ECLIPSE:-}"
while [ $# -gt 0 ]; do
  case "$1" in
    --skip-brew) skip_brew=true ;;
    --github-user) username="$2"; shift ;;
    --unattended) unattended=1 ;;
    --no-eclipse) no_eclipse=1 ;;
  esac
  shift
done

# Unattended, git fails on a repository it cannot read instead of asking for a login.
[ -n "$unattended" ] && export GIT_TERMINAL_PROMPT=0

# ---- progress ----
# Steps print as "==> [n/total] name", and the run ends with "==> Done: ..." or
# "==> Failed: ...", the same in all three installers, so a front end can follow.
step_total=7
step_index=0
step() {
    step_index=$((step_index + 1))
    echo ""
    echo "==> [$step_index/$step_total] $*"
}
fail() {
    echo "==> Failed: $*"
    exit 1
}

brew_prefix=""

# Homebrew no longer supports Intel Macs, so they get MacPorts instead. uname
# says x86_64 under Rosetta too, so ask the hardware.
ports_prefix="/opt/local"
use_ports=true
if [ "$(uname -m)" = "arm64" ] || [ "$(sysctl -n sysctl.proc_translated 2>/dev/null)" = "1" ]; then
    use_ports=false
fi

clt_installed() {
    xcode-select -p >/dev/null 2>&1 && [ -f "$(xcode-select -p)/usr/bin/clang" ]
}

# lldb-dap, the debugger Glist Studio uses, comes with the Command Line Tools
# for Xcode 16 and newer, which need macOS 14.5.
has_lldb_dap() {
    xcrun --find lldb-dap >/dev/null 2>&1
}
lldb_dap_possible() {
    local version major minor
    version=$(sw_vers -productVersion)
    major=${version%%.*}
    minor=$(printf '%s' "$version" | cut -s -d. -f2)
    [ "$major" -gt 14 ] || { [ "$major" -eq 14 ] && [ "${minor:-0}" -ge 5 ]; }
}
# Whether xcode-select points at the Command Line Tools rather than an Xcode.
clt_selected() {
    case "$(xcode-select -p)" in */CommandLineTools) return 0 ;; esac
    return 1
}

# Homebrew before 7 makes sudo forget the password on every run, so update it
# before asking for one. Its git needs the Command Line Tools.
if ! $use_ports && ! $skip_brew && clt_installed && command -v brew >/dev/null 2>&1; then
    echo "Updating Homebrew..."
    brew update --quiet || echo "Could not update Homebrew, going on with the installed version"
fi

# ---- sudo: prompt once, keep alive for the rest of the script ----
# Saves us from getting prompted again mid-install (e.g. before codesign). Only
# needed for the Command Line Tools (or an update that brings lldb-dap), a first
# Homebrew install, MacPorts and Eclipse, so an Apple Silicon Mac that has the
# first two and skips Eclipse is not asked for a password.
if ! clt_installed || { lldb_dap_possible && clt_selected && ! has_lldb_dap; } \
    || { ! $skip_brew && { $use_ports || ! command -v brew >/dev/null 2>&1; }; } || [ -z "$no_eclipse" ]; then
    sudo -v || fail "Administrator access is needed"
    ( while true; do sudo -n true; sleep 60; kill -0 $$ 2>/dev/null || exit; done ) >/dev/null 2>&1 &
    sudo_keeper_pid=$!
    trap 'kill $sudo_keeper_pid 2>/dev/null' EXIT
fi

# ---- Xcode Command Line Tools (BEFORE brew, since Homebrew's installer would
# otherwise pop the GUI CLT installer itself) ----
# We only need CLT (clang, git, make) for cmake-driven builds. Full Xcode is
# only required for iOS targeting and is left to the user — install via
# `brew install xcodes && xcodes install --latest` if needed.

# `softwareupdate` only lists CLT while this sentinel exists; the trick is
# documented across e.g. Homebrew's own install script.
clt_sentinel=/tmp/.com.apple.dt.CommandLineTools.installondemand.in-progress

# The label of the newest Command Line Tools softwareupdate offers, as
# "Command Line Tools for Xcode-16.2".
clt_label() {
    softwareupdate --list 2>&1 \
        | grep -E "\\*.*Command Line Tools" \
        | sed -E 's/^[* ]*Label:[[:space:]]*//; s/[[:space:]]+$//' \
        | awk '{ v = $0; sub(/.*Xcode[- ]*/, "", v); split(v, n, "."); k = n[1] * 1000 + n[2]; if (k >= best) { best = k; label = $0 } } END { print label }'
}
clt_major() {
    printf '%s' "$1" | sed -nE 's/.*Xcode[- ]*([0-9]+).*/\1/p'
}

install_xcode_clt() {
    if clt_installed; then
        echo "Xcode Command Line Tools already installed"
        return 0
    fi

    echo "Installing Xcode Command Line Tools (this can take 5-15 minutes)..."
    sudo touch "$clt_sentinel"
    local pkg
    pkg=$(clt_label)

    if [ -n "$pkg" ]; then
        echo "Installing package: $pkg"
        sudo softwareupdate -i "$pkg" --verbose
        sudo rm -f "$clt_sentinel"
    else
        # Last-resort: trigger GUI installer and poll until it completes.
        sudo rm -f "$clt_sentinel"
        echo "Could not find CLT in softwareupdate; triggering GUI installer."
        echo "Click 'Install' in the dialog and wait — this script will resume automatically."
        xcode-select --install 2>/dev/null || true
        local waited=0
        while ! xcode-select -p >/dev/null 2>&1; do
            sleep 5
            waited=$((waited + 5))
            if [ $waited -ge 1800 ]; then
                fail "Timed out waiting for the Command Line Tools (30 min). Install them, then run this again."
            fi
        done
    fi
}

# Command Line Tools from before Xcode 16 have no lldb-dap, so they are updated
# where macOS takes newer ones.
update_clt_for_debugger() {
    clt_installed && ! has_lldb_dap || return 0
    if ! lldb_dap_possible; then
        echo "No debugger for Glist Studio: lldb-dap comes with the Command Line Tools for Xcode 16, which need macOS 14.5."
        return 0
    fi
    if ! clt_selected; then
        echo "No debugger for Glist Studio: $(xcode-select -p) has no lldb-dap. Update Xcode to 16 or newer."
        return 0
    fi
    sudo touch "$clt_sentinel"
    local pkg
    pkg=$(clt_label)
    if [ "$(clt_major "$pkg")" -ge 16 ] 2>/dev/null; then
        echo "Updating the Command Line Tools for the debugger: $pkg"
        sudo softwareupdate -i "$pkg" --verbose || echo "Could not update the Command Line Tools; Glist Studio's debugger needs version 16 or newer"
    else
        echo "No debugger for Glist Studio: softwareupdate offers no Command Line Tools 16 or newer."
    fi
    sudo rm -f "$clt_sentinel"
}

step "Xcode Command Line Tools"
install_xcode_clt
update_clt_for_debugger

# Once, rather than a new line on every run.
add_to_zprofile() {
    grep -qsxF "$1" ~/.zprofile || printf '\n%s\n' "$1" >> ~/.zprofile
}

# ---- MacPorts (Intel) ----
# Its installer is made per macOS version. Intel Macs end at macOS 26, so the
# list is complete.
install_macports() {
    local major name tag pkg tmp
    major=$(sw_vers -productVersion | cut -d. -f1)
    case "$major" in
        11) name=BigSur ;;
        12) name=Monterey ;;
        13) name=Ventura ;;
        14) name=Sonoma ;;
        15) name=Sequoia ;;
        26) name=Tahoe ;;
        *) fail "MacPorts has no installer for macOS $(sw_vers -productVersion)" ;;
    esac
    tag=$(curl -fsSLI -o /dev/null -w '%{url_effective}' https://github.com/macports/macports-base/releases/latest)
    tag="${tag##*/}"
    case "$tag" in
        v[0-9]*) ;;
        *) fail "Could not find the latest MacPorts release" ;;
    esac
    pkg="MacPorts-${tag#v}-$major-$name.pkg"
    tmp=$(mktemp -d)
    echo "Downloading $pkg"
    curl -fL -o "$tmp/$pkg" "https://github.com/macports/macports-base/releases/download/$tag/$pkg" || fail "Could not download MacPorts"
    sudo installer -pkg "$tmp/$pkg" -target / || fail "Could not install MacPorts"
    rm -rf "$tmp"
}

if $use_ports; then
    step "MacPorts and libraries"
    if ! $skip_brew; then
        [ -x "$ports_prefix/bin/port" ] || install_macports
        port="$ports_prefix/bin/port"
        # Networks that block rsync stop this; the ports tree it has may still do.
        sudo "$port" -N selfupdate || echo "Could not update MacPorts, going on with its current ports"
        sudo "$port" -N install git openssl cmake glew glfw glm freetype assimp curl wget pkgconfig ninja \
            || fail "Could not install the MacPorts packages"
        # The engine builds without Vulkan, so these may fail on their own.
        sudo "$port" -N install vulkan-loader vulkan-headers MoltenVK vulkan-tools shaderc glslang \
            || echo "Could not install the Vulkan packages; the engine builds without Vulkan"
    else
        echo "Skipping MacPorts install step"
    fi
    if [ -x "$ports_prefix/bin/port" ]; then
        add_to_zprofile "export PATH=$ports_prefix/bin:$ports_prefix/sbin:\$PATH"
        export PATH="$ports_prefix/bin:$ports_prefix/sbin:$PATH"
    fi
    if [ -x /usr/local/bin/brew ]; then
        echo "Homebrew in /usr/local is no longer used. Its headers there can shadow MacPorts' in builds; uninstall it if a build fails."
    fi
else
    # ---- brew ----
    step "Homebrew and libraries"
    if ! $skip_brew; then
        if ! command -v brew >/dev/null 2>&1; then
            echo "Brew is not installed!"
            NONINTERACTIVE=1 /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)" || fail "Could not install Homebrew"
            # Fresh install won't be in PATH yet, init from known location
            if [[ "$(uname -m)" == "arm64" ]]; then
                eval "$(/opt/homebrew/bin/brew shellenv)"
            else
                eval "$(/usr/local/bin/brew shellenv)"
            fi
        else
            # Already installed, still need to init for this session
            eval "$(brew shellenv)"
        fi
        brew_prefix="$(brew --prefix)"
        # No y/n prompt, and no sudo: it would make sudo forget the password.
        HOMEBREW_NO_ASK=1 HOMEBREW_NO_SUDO=1 \
            brew install git openssl@3 cmake glew glfw glm freetype assimp curl wget pkg-config ninja vulkan-loader vulkan-headers molten-vk vulkan-tools shaderc glslang \
            || fail "Could not install the Homebrew packages"
    else
        echo "Skipping Homebrew install step"
        if command -v brew >/dev/null 2>&1; then
            brew_prefix="$(brew --prefix)"
        fi
    fi

    if [ -n "$brew_prefix" ]; then
        echo "OPENSSL VER:"
        ls "$brew_prefix/Cellar/openssl@3" 2>/dev/null || true

        echo "LLVM VER:"
        ls "$brew_prefix/Cellar/llvm" 2>/dev/null || true

        add_to_zprofile "export PATH=\$PATH:$brew_prefix/bin"
        export PATH="$PATH:$brew_prefix/bin"
    fi
fi

# ---- dirs ----
step "Folders"
mkdir -p ~/dev/glist ~/dev/glist/zbin ~/dev/glist/myglistapps || fail "Could not create ~/dev/glist"

# ---- github user ----
if [ -z "$username" ] && [ -z "$unattended" ] && [ -t 0 ]; then
    echo "Enter your GitHub Username (press enter to clone from the default repo): "
    read username
fi
[ -z "${username:-}" ] && username="GlistEngine"
echo "Cloning from: $username"

# ---- clone repos ----
step "GlistEngine"
cd ~/dev/glist || fail "Could not open ~/dev/glist"
if [ -d GlistEngine ]; then
    echo "GlistEngine already exists, skipping"
else
    git clone "https://github.com/$username/GlistEngine" || fail "Could not clone GlistEngine from $username"
fi

step "GlistApp"
cd ~/dev/glist/myglistapps || fail "Could not open ~/dev/glist/myglistapps"
if [ -d GlistApp ]; then
    echo "GlistApp already exists, skipping"
else
    git clone "https://github.com/$username/GlistApp" || fail "Could not clone GlistApp from $username"
fi

# ---- zbin ----
step "Glist tools (zbin)"
cd ~/dev/glist/zbin || fail "Could not open ~/dev/glist/zbin"

# Single universal zbin for both arm64 and Intel Macs. The bundled
# GlistEngine.app launcher is a universal Mach-O that dispatches to either
# eclipsecpp-arm64/ or eclipsecpp-x86_64/ based on `uname -m`.
DIR="glistzbin-macos"
META_URL="https://raw.githubusercontent.com/GlistEngine/InstallScripts/main/metadata/zbin-macos.json"

META_JSON=$(curl -fsSL "$META_URL") || fail "Could not fetch the zbin metadata"
REPO=$(metadata_get "$META_JSON" repo)
PATTERN=$(metadata_get "$META_JSON" pattern)
META_VERSION=$(metadata_get "$META_JSON" version)
ZIP="$PATTERN"
ZBIN_URL="https://github.com/${REPO}/releases/download/${META_VERSION}/${PATTERN}"

# Zbins before 3.0.0 have no GlistEngine.app, and their Eclipse only works for the
# user it was packaged by (/Users/noyan). Move one aside, with its workspace, so
# the current zbin replaces it. Its zip can have the same name as the current one.
OLD="$DIR-old-$(date +%Y%m%d-%H%M%S)"
if [ -z "$no_eclipse" ] && [ -d "$DIR" ] && [ ! -d "$DIR/eclipse/GlistEngine.app" ]; then
    mv "$DIR" "$OLD" || fail "Could not move the old zbin aside"
    echo "Moved the old zbin to ~/dev/glist/zbin/$OLD"
fi
if [ ! -d "$DIR" ] && [ -f "$ZIP" ] && ! unzip -l "$ZIP" 2>/dev/null | grep "eclipse/GlistEngine.app/" >/dev/null; then
    mv "$ZIP" "$OLD.zip" || fail "Could not move the old zbin's zip aside"
    echo "Moved the old zbin's zip to ~/dev/glist/zbin/$OLD.zip"
fi

if [ ! -f "$ZIP" ]; then
    echo "Downloading zbin: $ZBIN_URL"
    wget --no-check-certificate --tries=inf --retry-connrefused --waitretry=1 -O "$ZIP" "$ZBIN_URL" || fail "Could not download the zbin"
fi

if [ ! -d "$DIR" ]; then
    unzip -q "$ZIP" -x '__MACOSX/*' '.git/*' || fail "Could not unzip the zbin"
else
    echo "Zbin already exists, skipping unzip"
fi

# ---- Eclipse ----
step "Eclipse"
if [ -n "$no_eclipse" ]; then
    echo "Skipped (--no-eclipse)"
else
    # Required so the ad-hoc-signed Eclipse + launcher .apps can be opened. Newer
    # macOS versions changed the flag name; try both, ignore failures.
    sudo spctl --master-disable 2>/dev/null || sudo spctl --global-disable 2>/dev/null || true

    cd "$DIR/eclipse" || fail "Could not open the zbin's eclipse folder"
    sudo xattr -cr eclipsecpp-arm64/Eclipse.app eclipsecpp-x86_64/Eclipse.app GlistEngine.app
    sudo codesign --force --deep --sign - eclipsecpp-arm64/Eclipse.app
    sudo codesign --force --deep --sign - eclipsecpp-x86_64/Eclipse.app
    sudo codesign --force --deep --sign - GlistEngine.app
    sudo ln -sf "$(pwd)/GlistEngine.app" "/Applications/GlistEngine.app"
    # The link that installers before the 3.0.0 zbin made, to the Eclipse in it.
    [ ! -L "/Applications/GlistEngine Eclipse" ] || sudo rm -f "/Applications/GlistEngine Eclipse"
fi

echo ""
echo "==> Done: Glist Engine is installed in ~/dev/glist"
