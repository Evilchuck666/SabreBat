#!/bin/sh
# Install SabreBat on GNU/Linux with one command:
#
#   curl -fsSL https://evilchuck666.github.io/SabreBat/install.sh | sh
#   wget -qO- https://evilchuck666.github.io/SabreBat/install.sh | sh
#
# What it installs:
#   Arch Linux and derivatives  the sabrebat AUR package, with an AUR helper (paru,
#                               yay, pikaur, trizen) or with makepkg: the udev rule,
#                               the desktop entry, the icon, Python and libnotify
#   Other distributions         the SabreBat package from PyPI with uv, the desktop
#                               entry and the icon in your home folder, and the udev
#                               rule in /etc/udev/rules.d (with sudo)
#
# SabreBat reads the mouse through the Linux kernel's hidraw, so there is nothing to
# install on macOS or Windows. Run it again to update.

set -eu

REPO="Evilchuck666/SabreBat"
RELEASES="https://github.com/$REPO/releases"
RAW="https://raw.githubusercontent.com/$REPO"
AUR_PACKAGE="sabrebat"
AUR_REPOSITORY="https://aur.archlinux.org/$AUR_PACKAGE.git"
PYPI_PACKAGE="SabreBat"
TOOL_NAME="sabrebat" # uv names the tool after PYPI_PACKAGE, normalized
UV_INSTALLER="https://astral.sh/uv/install.sh"
UDEV_RULE="/etc/udev/rules.d/70-sabrebat.rules"

WORKDIR=""

# --------------------------------------------------------------------------------------
# Common helpers
# --------------------------------------------------------------------------------------

say() {
    printf '==> %s\n' "$*"
}

warn() {
    printf 'warning: %s\n' "$*" >&2
}

die() {
    printf 'error: %s\n' "$*" >&2
    exit 1
}

has() {
    command -v "$1" >/dev/null 2>&1
}

# download URL DEST: save a file with curl or wget, whichever the system has.
download() {
    if has curl; then
        curl -fsSL --retry 3 -o "$2" "$1"
    elif has wget; then
        wget -q -O "$2" "$1"
    else
        die "Install curl or wget first."
    fi
}

# fetch_text URL: print a small text resource.
fetch_text() {
    if has curl; then
        curl -fsSL --retry 3 "$1"
    elif has wget; then
        wget -q -O - "$1"
    else
        die "Install curl or wget first."
    fi
}

# latest_version: the version of the latest GitHub release, without the v.
# releases/latest redirects to releases/tag/vX.Y.Z. Unlike the GitHub API, that has no
# per-IP limit for anonymous requests, which shared IPs (offices, CI) run into.
latest_version() {
    if has curl; then
        tag_url=$(curl -fsSLI -o /dev/null -w '%{url_effective}' "$RELEASES/latest" 2>/dev/null) ||
            tag_url=""
        case "$tag_url" in
            */releases/tag/*)
                printf '%s' "${tag_url##*/releases/tag/}" | sed 's/^v//'
                return 0
                ;;
        esac
    fi
    fetch_text "https://api.github.com/repos/$REPO/releases/latest" |
        sed -n 's/^[[:space:]]*"tag_name":[[:space:]]*"v\{0,1\}\([^"]*\)".*/\1/p' |
        head -n 1
}

make_workdir() {
    WORKDIR=$(mktemp -d 2>/dev/null || mktemp -d -t sabrebat)
    trap 'rm -rf "$WORKDIR"' EXIT
    trap 'exit 130' INT TERM
}

# When this script comes through a pipe, its stdin is the script itself, so commands
# that ask questions read the terminal instead. Without one (CI), they must not ask.
tty_available() {
    # A subshell: a failed redirection must not stop this script.
    (true </dev/tty) 2>/dev/null
}

# run_interactive COMMAND...: run a command that may ask the user something.
run_interactive() {
    if tty_available; then
        "$@" </dev/tty
    else
        "$@"
    fi
}

# confirm_flag: --noconfirm for pacman-style tools when nobody can answer.
confirm_flag() {
    if tty_available; then
        printf ''
    else
        printf '%s' '--noconfirm'
    fi
}

os_release_value() {
    [ -r /etc/os-release ] || return 0
    # shellcheck disable=SC1091
    (. /etc/os-release && eval "printf '%s' \"\${$1:-}\"")
}

linux_is_arch_based() {
    for word in $(os_release_value ID) $(os_release_value ID_LIKE); do
        [ "$word" = "arch" ] && return 0
    done
    has pacman && has makepkg
}

# --------------------------------------------------------------------------------------
# GNU/Linux: Arch Linux and derivatives (AUR package)
# --------------------------------------------------------------------------------------

arch_find_aur_helper() {
    for helper in paru yay pikaur trizen; do
        if has "$helper"; then
            printf '%s' "$helper"
            return 0
        fi
    done
    return 1
}

arch_install_with_helper() {
    say "Installing $AUR_PACKAGE from the AUR with $1"
    # shellcheck disable=SC2046  # an empty flag must vanish
    run_interactive "$1" -S --needed $(confirm_flag) "$AUR_PACKAGE"
}

# arch_aur_version DIR: pkgver-pkgrel of the AUR package cloned in DIR.
arch_aur_version() {
    pkgver=$(sed -n 's/^[[:space:]]*pkgver = //p' "$1/.SRCINFO" | head -n 1)
    pkgrel=$(sed -n 's/^[[:space:]]*pkgrel = //p' "$1/.SRCINFO" | head -n 1)
    printf '%s-%s' "$pkgver" "$pkgrel"
}

arch_installed_version() {
    pacman -Q "$AUR_PACKAGE" 2>/dev/null | awk '{ print $2 }'
}

arch_install_with_makepkg() {
    say "No AUR helper found: building $AUR_PACKAGE with makepkg"
    if ! has makepkg || ! has fakeroot || ! has git; then
        say "Installing base-devel and git (makepkg and the AUR need them)"
        # shellcheck disable=SC2046
        run_interactive sudo pacman -S --needed $(confirm_flag) base-devel git
    fi
    git clone --quiet --depth 1 "$AUR_REPOSITORY" "$WORKDIR/$AUR_PACKAGE"
    if [ "$(arch_aur_version "$WORKDIR/$AUR_PACKAGE")" = "$(arch_installed_version)" ]; then
        say "$AUR_PACKAGE $(arch_installed_version) is up to date."
        return 0
    fi
    # makepkg installs the dependencies with pacman, builds the wheel and installs the
    # package with its udev rule, desktop entry and icon.
    # shellcheck disable=SC2046
    (cd "$WORKDIR/$AUR_PACKAGE" && run_interactive makepkg -si --needed $(confirm_flag))
}

arch_install() {
    if [ "$(id -u)" -eq 0 ]; then
        die "Run this as your normal user, not root: it uses sudo when it needs to."
    fi
    if helper=$(arch_find_aur_helper); then
        arch_install_with_helper "$helper"
    else
        arch_install_with_makepkg
    fi
    pacman -Q "$AUR_PACKAGE" >/dev/null 2>&1 || die "$AUR_PACKAGE did not get installed."
    say "Installed $(pacman -Q "$AUR_PACKAGE"), with its udev rule, menu entry and icon."
    say "Unplug the receiver and plug it back in, so the udev rule applies."
    say "Then run sabre-bat, or open \"Sabre v2 Pro Battery\" from your application menu."
    say "To uninstall: sudo pacman -R $AUR_PACKAGE"
}

# --------------------------------------------------------------------------------------
# GNU/Linux: other distributions (PyPI package with uv)
# --------------------------------------------------------------------------------------

UV=""
DATA_URL=""
UDEV_PENDING=""

# as_root COMMAND...: run a command as root, through sudo unless this already is root.
as_root() {
    if [ "$(id -u)" -eq 0 ]; then
        "$@"
    elif has sudo; then
        run_interactive sudo "$@"
    else
        return 1
    fi
}

linux_ensure_uv() {
    if has uv; then
        UV=$(command -v uv)
    elif [ -x "$HOME/.local/bin/uv" ]; then
        UV="$HOME/.local/bin/uv"
    else
        say "Installing uv (https://docs.astral.sh/uv/) to install SabreBat"
        download "$UV_INSTALLER" "$WORKDIR/uv-install.sh"
        sh "$WORKDIR/uv-install.sh" --quiet </dev/null
        for candidate in "${XDG_BIN_HOME:-}/uv" "$HOME/.local/bin/uv" "$HOME/.cargo/bin/uv"; do
            if [ -x "$candidate" ]; then
                UV="$candidate"
                break
            fi
        done
        [ -n "$UV" ] || die "uv was installed, but its executable was not found."
    fi
}

# SabreBat has no dependencies: uv uses the system's Python 3.10 or newer, or
# downloads one.
linux_install_from_pypi() {
    say "Installing $PYPI_PACKAGE from PyPI with uv"
    "$UV" tool install --upgrade "$PYPI_PACKAGE"
}

linux_installed_version() {
    "$("$UV" tool dir)/$TOOL_NAME/bin/python" -I -c \
        "from importlib.metadata import version; print(version('$PYPI_PACKAGE'))" 2>/dev/null
}

# The wheel holds only the Python package; the udev rule, the desktop entry and the
# icon come from data/ at the tag of the release that was installed.
linux_set_data_url() {
    version=$(linux_installed_version) || version=""
    [ -n "$version" ] || version=$(latest_version) || version=""
    if [ -n "$version" ]; then
        DATA_URL="$RAW/v$version/data"
    else
        DATA_URL="$RAW/main/data"
    fi
}

# Quote a path for the Exec key of a .desktop file.
linux_desktop_quote() {
    printf '"%s"' "$(printf '%s' "$1" | sed 's/[\\"`$]/\\&/g')"
}

# The same desktop entry and icon as the AUR package, with the full path of the
# command, since uv's bin folder may not be in the menu's PATH.
linux_create_menu_entry() {
    data_home="${XDG_DATA_HOME:-$HOME/.local/share}"
    executable="$("$UV" tool dir --bin)/sabre-bat"
    [ -x "$executable" ] || die "$executable is missing after the installation."

    mkdir -p "$data_home/applications" "$data_home/icons/hicolor/scalable/apps"
    if ! download "$DATA_URL/sabrebat.svg" "$data_home/icons/hicolor/scalable/apps/sabrebat.svg"; then
        warn "Could not download SabreBat's icon; the menu entry will use a generic one."
    fi
    download "$DATA_URL/sabre-bat.desktop" "$WORKDIR/sabre-bat.desktop" ||
        die "Could not download the desktop entry from $DATA_URL."
    exec_line="Exec=$(linux_desktop_quote "$executable") --notify"
    sed -e "s|^Exec=.*|$(printf '%s' "$exec_line" | sed 's/[|&\\]/\\&/g')|" \
        -e "/^Exec=/i\\
TryExec=$executable" \
        "$WORKDIR/sabre-bat.desktop" >"$data_home/applications/sabre-bat.desktop"

    if has update-desktop-database; then
        update-desktop-database -q "$data_home/applications" 2>/dev/null || true
    fi
    if has gtk-update-icon-cache && [ -f "$data_home/icons/hicolor/index.theme" ]; then
        gtk-update-icon-cache -q -t "$data_home/icons/hicolor" 2>/dev/null || true
    fi
    say "Added \"Sabre v2 Pro Battery\" to your application menu."
}

# Without the udev rule, a normal user can't open the receiver's hidraw node.
linux_install_udev_rule() {
    download "$DATA_URL/70-sabrebat.rules" "$WORKDIR/70-sabrebat.rules" ||
        die "Could not download the udev rule from $DATA_URL."
    if [ -f "$UDEV_RULE" ] && cmp -s "$UDEV_RULE" "$WORKDIR/70-sabrebat.rules"; then
        say "The udev rule $UDEV_RULE is already installed."
        return 0
    fi
    # sudo needs a terminal for the password, unless it doesn't ask for one.
    if [ "$(id -u)" -eq 0 ] || tty_available || sudo -n true 2>/dev/null; then
        say "Installing the udev rule $UDEV_RULE (sudo may ask for your password)"
        if as_root install -D -m 644 "$WORKDIR/70-sabrebat.rules" "$UDEV_RULE"; then
            if has udevadm; then
                as_root udevadm control --reload 2>/dev/null || true
                as_root udevadm trigger --subsystem-match=hidraw 2>/dev/null || true
            fi
            return 0
        fi
    fi
    UDEV_PENDING=1
    warn "Could not install the udev rule; SabreBat can't read the mouse without it."
    warn "Install it with:"
    warn "  curl -fsSL $DATA_URL/70-sabrebat.rules | sudo tee $UDEV_RULE"
    warn "  sudo udevadm control --reload"
}

# --notify runs notify-send (libnotify); the PyPI package can't install it.
linux_check_notify() {
    has notify-send && return 0
    family=" $(os_release_value ID) $(os_release_value ID_LIKE) "
    case "$family" in
        *" debian "* | *" ubuntu "*) command="sudo apt install libnotify-bin" ;;
        *" fedora "*) command="sudo dnf install libnotify" ;;
        *" suse "* | *" opensuse "*) command="sudo zypper install libnotify-tools" ;;
        *) command="" ;;
    esac
    warn "notify-send is missing; the menu entry and --notify need it (libnotify)."
    if [ -n "$command" ]; then
        warn "Install it with: $command"
    else
        warn "Install libnotify with your distribution's package manager."
    fi
}

# The command lives in uv's bin folder; say so if PATH lacks it.
linux_check_path() {
    bin_dir=$("$UV" tool dir --bin)
    case ":$PATH:" in
        *":$bin_dir:"*) ;;
        *) warn "$bin_dir is not in your PATH yet. Open a new terminal, or run: $UV tool update-shell" ;;
    esac
}

linux_install_other() {
    linux_ensure_uv
    linux_install_from_pypi
    linux_set_data_url
    linux_create_menu_entry
    linux_install_udev_rule
    linux_check_notify
    linux_check_path
    data_home="${XDG_DATA_HOME:-$HOME/.local/share}"
    say "Installed SabreBat $(linux_installed_version)."
    if [ -z "$UDEV_PENDING" ]; then
        say "Unplug the receiver and plug it back in, so the udev rule applies."
    fi
    say "Then run sabre-bat, or open \"Sabre v2 Pro Battery\" from your application menu."
    say "To uninstall: $UV tool uninstall $PYPI_PACKAGE && rm -f" \
        "$data_home/applications/sabre-bat.desktop" \
        "$data_home/icons/hicolor/scalable/apps/sabrebat.svg" \
        "&& sudo rm -f $UDEV_RULE"
}

# --------------------------------------------------------------------------------------
# Entry point
# --------------------------------------------------------------------------------------

main() {
    case "$(uname -s)" in
        Linux) ;;
        *) die "SabreBat works only on GNU/Linux: it reads the mouse through the Linux" \
            "kernel's hidraw." ;;
    esac
    make_workdir
    if linux_is_arch_based; then
        arch_install
    else
        linux_install_other
    fi
}

main "$@"
