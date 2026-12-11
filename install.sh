#!/bin/sh
# cmdmark installer: install the desktop GUI, the CLI only, or remove every installed trace.
set -eu

REPOSITORY='d1lanX/cmdmark'
CLI_ASSET='cmdmark-linux-x86_64'
GUI_ASSET='cmdmark-gui-linux-x86_64'

mode=''
install_dir=${BINDIR:-}
assume_yes=0
want_menu=0
interactive=0
use_tty=0
downloader=''
from_source=0
restart_daemon=0

# The checkout containing this script, when it is run from a file rather than piped into sh.
script_dir=''
case "$0" in
	*/*)
		script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" 2>/dev/null && pwd) || script_dir=''
		;;
	*)
		if [ -f "$0" ]; then
			script_dir=$(CDPATH= cd -- "$(dirname -- "$(pwd)/$0")" 2>/dev/null && pwd) || script_dir=''
		fi
		;;
esac

temporary_cli=''
temporary_gui=''
temporary_alias=''

# XDG locations, resolved once so install and uninstall agree on every path.
state_home=''
if [ -n "${XDG_STATE_HOME:-}" ]; then
	state_home=$XDG_STATE_HOME
elif [ -n "${HOME:-}" ]; then
	state_home=$HOME/.local/state
fi
config_home=''
if [ -n "${XDG_CONFIG_HOME:-}" ]; then
	config_home=$XDG_CONFIG_HOME
elif [ -n "${HOME:-}" ]; then
	config_home=$HOME/.config
fi
share_home=''
if [ -n "${XDG_DATA_HOME:-}" ]; then
	share_home=$XDG_DATA_HOME
elif [ -n "${HOME:-}" ]; then
	share_home=$HOME/.local/share
fi
cache_home=''
if [ -n "${XDG_CACHE_HOME:-}" ]; then
	cache_home=$XDG_CACHE_HOME
elif [ -n "${HOME:-}" ]; then
	cache_home=$HOME/.cache
fi

if [ -t 1 ]; then
	bold=$(printf '\033[1m')
	red=$(printf '\033[31m')
	green=$(printf '\033[32m')
	yellow=$(printf '\033[33m')
	reset=$(printf '\033[0m')
else
	bold='' red='' green='' yellow='' reset=''
fi

usage() {
	cat <<'EOF'
Install, or completely remove, cmdmark.

Usage: install.sh [OPTION]...

With a terminal and no options, install.sh shows an interactive menu that installs the
desktop GUI (which includes the CLI and daemon), the CLI only, or removes cmdmark.

Modes:
  --cli             install the command-line tool and daemon (no menu)
  --gui             install the desktop GUI plus the CLI and daemon (no menu)
  --uninstall       remove cmdmark binaries, desktop entry, service and all local data
  --menu            force the interactive menu

Options:
  --install-dir DIR install into DIR instead of ~/.local/bin (or $BINDIR)
  --source          build from this checkout instead of downloading a release (needs Bun)
  --restart         stop a running cmdmarkd before installing (terminates active runs)
  -y, --yes         accept defaults and skip confirmation prompts
  -h, --help        show this help

If no GitHub release is available, install.sh offers to build from the checkout it is run
from. Use --source to request that explicitly.

When stdin is not a terminal (for example `curl ... | sh`), install.sh installs the CLI
non-interactively. Run it from a terminal to get the menu.
EOF
}

die() {
	if [ -n "$red" ]; then
		printf '%sinstall.sh: %s%s\n' "$red" "$*" "$reset" >&2
	else
		printf 'install.sh: %s\n' "$*" >&2
	fi
	exit 1
}

warn() {
	if [ -n "$yellow" ]; then
		printf '%swarning:%s %s\n' "$yellow" "$reset" "$*" >&2
	else
		printf 'warning: %s\n' "$*" >&2
	fi
}

note() {
	if [ -n "$green" ]; then
		printf '%s%s%s\n' "$green" "$*" "$reset"
	else
		printf '%s\n' "$*"
	fi
}

say_tty() {
	if [ "$use_tty" = 1 ]; then
		printf '%s\n' "$*" >&3
	else
		printf '%s\n' "$*"
	fi
}

cleanup() {
	[ -z "$temporary_cli" ] || rm -f -- "$temporary_cli"
	[ -z "$temporary_gui" ] || rm -f -- "$temporary_gui"
	[ -z "$temporary_alias" ] || rm -f -- "$temporary_alias"
}
trap cleanup 0
trap 'exit 1' HUP INT TERM

set_mode() {
	if [ -n "$mode" ] && [ "$mode" != "$1" ]; then
		die "conflicting modes: --$mode and --$1"
	fi
	mode=$1
}

while [ "$#" -gt 0 ]; do
	case "$1" in
		--cli)
			set_mode cli
			shift
			;;
		--gui)
			set_mode gui
			shift
			;;
		--uninstall)
			set_mode uninstall
			shift
			;;
		--install-dir)
			if [ "$#" -lt 2 ] || [ -z "$2" ]; then
				die '--install-dir requires a directory'
			fi
			install_dir=$2
			shift 2
			;;
		--source)
			from_source=1
			shift
			;;
		--restart)
			restart_daemon=1
			shift
			;;
		--yes|-y)
			assume_yes=1
			shift
			;;
		--menu)
			want_menu=1
			shift
			;;
		--help|-h)
			usage
			exit 0
			;;
		*)
			die "unknown option: $1"
			;;
	esac
done

# The piped installer must stay non-interactive. A terminal, or an explicit --menu, opens a
# prompt stream on /dev/tty so the menu never consumes a script arriving on stdin.
if [ -t 0 ]; then
	interactive=1
fi
if [ "$want_menu" = 1 ]; then
	interactive=1
fi
if [ "$interactive" = 1 ]; then
	if (exec 3<>/dev/tty) 2>/dev/null; then
		exec 3<>/dev/tty
		use_tty=1
	elif [ ! -t 0 ]; then
		die '--menu requires a terminal'
	fi
fi

ask() {
	ask_question=$1
	ask_default=${2-}
	REPLY=''
	input_eof=0
	if [ "$use_tty" = 1 ]; then
		printf '%s' "$ask_question" >&3
		IFS= read -r REPLY <&3 || input_eof=1
	else
		printf '%s' "$ask_question"
		IFS= read -r REPLY || input_eof=1
	fi
	if [ -z "$REPLY" ]; then
		REPLY=$ask_default
	fi
}

confirm() {
	confirm_question=$1
	confirm_default=$2
	case "$confirm_default" in
		y) confirm_hint='[Y/n]' ;;
		*) confirm_hint='[y/N]' ;;
	esac
	while :; do
		ask "$confirm_question $confirm_hint " ''
		[ "$input_eof" = 0 ] || return 1
		confirm_answer=$(printf '%s' "$REPLY" | tr '[:upper:]' '[:lower:]')
		case "$confirm_answer" in
			y|yes)
				return 0
				;;
			n|no)
				return 1
				;;
			'')
				case "$confirm_default" in
					y) return 0 ;;
					*) return 1 ;;
				esac
				;;
			*)
				warn 'please answer y or n'
				;;
		esac
	done
}

choose_mode() {
	while :; do
		say_tty ''
		say_tty "${bold}cmdmark setup${reset}"
		say_tty ''
		say_tty '  1) Install the desktop GUI (includes the CLI and daemon)'
		say_tty '  2) Install the command-line tool only'
		say_tty '  3) Uninstall cmdmark (removes all local data)'
		say_tty '  4) Quit'
		say_tty ''
		ask 'Select an option [1-4]: ' ''
		if [ "$input_eof" = 1 ]; then
			printf 'Cancelled.\n'
			exit 0
		fi
		case "$REPLY" in
			1) set_mode gui; return 0 ;;
			2) set_mode cli; return 0 ;;
			3) set_mode uninstall; return 0 ;;
			4) printf 'Nothing changed.\n'; exit 0 ;;
			'') ;;
			*) warn 'enter 1, 2, 3 or 4' ;;
		esac
	done
}

ensure_platform() {
	if [ "$(uname -s)" != 'Linux' ]; then
		die 'prebuilt cmdmark executables are currently available only for Linux x86_64'
	fi
	machine=$(uname -m)
	if [ "$machine" != 'x86_64' ] && [ "$machine" != 'amd64' ]; then
		die "unsupported architecture: $machine (need x86_64)"
	fi
}

choose_downloader() {
	if command -v curl >/dev/null 2>&1; then
		downloader=curl
	elif command -v wget >/dev/null 2>&1; then
		downloader=wget
	else
		die 'curl or wget is required'
	fi
}

download() {
	if [ "$downloader" = curl ]; then
		curl --fail --location --silent --retry 3 --output "$2" "$1"
	else
		wget --quiet --tries=3 --output-document="$2" "$1"
	fi
}

verify_binary() {
	if [ ! -s "$1" ]; then
		die "downloaded file is empty: $1"
	fi
	magic=$(head -c 4 "$1" | od -An -tx1 | tr -d ' \n')
	if [ "$magic" != '7f454c46' ]; then
		die "downloaded file is not a Linux executable: $1"
	fi
}

is_checkout() {
	[ -n "$script_dir" ] || return 1
	[ -f "$script_dir/package.json" ] || return 1
	[ -f "$script_dir/packages/cli/src/main.ts" ] || return 1
	[ -f "$script_dir/packages/gui/standalone.ts" ] || return 1
}

copy_binary() {
	cp -- "$1" "$2" || die "could not copy $1"
	chmod 0755 "$2"
}

check_source_prerequisites() {
	if ! is_checkout; then
		die 'building from source requires running install.sh from a cmdmark checkout'
	fi
	if ! command -v bun >/dev/null 2>&1; then
		die 'Bun is required to build cmdmark from source; install Bun 1.4.0 or newer'
	fi
}

build_from_source() {
	build_mode=$1
	check_source_prerequisites
	printf 'Building cmdmark from %s...\n' "$script_dir"
	if [ "$build_mode" = gui ]; then
		build_script=build
	else
		build_script=build:cli
	fi
	if ! (cd "$script_dir" && bun install --frozen-lockfile && bun run "$build_script"); then
		die 'build failed'
	fi
	[ -f "$script_dir/dist/cmdmark" ] || die "build did not produce $script_dir/dist/cmdmark"
	if [ "$build_mode" = gui ] && [ ! -f "$script_dir/dist/cmdmark-gui" ]; then
		die "build did not produce $script_dir/dist/cmdmark-gui"
	fi
}

# Downloads are the normal path. When no release exists yet, a checkout can build instead.
fallback_to_source() {
	fallback_mode=$1
	if ! is_checkout; then
		warn 'no release was downloaded, and this is not a cmdmark checkout'
		return 1
	fi
	if ! command -v bun >/dev/null 2>&1; then
		warn 'no release was downloaded, and Bun is not installed for a local build'
		return 1
	fi
	if [ "$interactive" = 0 ] && [ "$assume_yes" = 0 ]; then
		return 1
	fi
	if [ "$interactive" = 1 ] && [ "$assume_yes" = 0 ]; then
		printf '\n'
		confirm 'The latest release could not be downloaded. Build from this checkout instead?' y \
			|| return 1
	fi
	from_source=1
	build_from_source "$fallback_mode"
	return 0
}

expand_tilde() {
	case "$install_dir" in
		'~')
			[ -n "${HOME:-}" ] || die 'HOME is not set; pass an absolute --install-dir'
			install_dir=$HOME
			;;
		'~/'*)
			[ -n "${HOME:-}" ] || die 'HOME is not set; pass an absolute --install-dir'
			install_dir=$HOME/${install_dir#'~/'}
			;;
	esac
}

resolve_install_dir() {
	install_question=${1:-Install directory}
	if [ -z "$install_dir" ]; then
		if [ -n "${HOME:-}" ]; then
			default_install_dir=$HOME/.local/bin
		else
			default_install_dir=''
		fi
		if [ "$interactive" = 1 ] && [ "$assume_yes" = 0 ]; then
			if [ -n "$default_install_dir" ]; then
				ask "$install_question [$default_install_dir]: " "$default_install_dir"
			else
				ask "$install_question: " ''
			fi
			install_dir=$REPLY
		else
			[ -n "$default_install_dir" ] || die 'HOME is not set; pass --install-dir'
			install_dir=$default_install_dir
		fi
	fi
	expand_tilde
	[ -n "$install_dir" ] || die 'install directory is empty'
	case "$install_dir" in
		/*) ;;
		*) install_dir=$(pwd)/$install_dir ;;
	esac
}

manifest_path() {
	if [ -n "$state_home" ]; then
		printf '%s/cmdmark/install.manifest' "$state_home"
	fi
}

write_manifest() {
	[ -n "$state_home" ] || return 0
	manifest_dir=$state_home/cmdmark
	if ! mkdir -p "$manifest_dir" 2>/dev/null; then
		warn "could not record the install location in $manifest_dir"
		return 0
	fi
	chmod 700 "$manifest_dir" 2>/dev/null || true
	manifest=$(manifest_path)
	# Keep the "we created this directory" flag across reinstalls into our own directory.
	if [ -f "$manifest" ]; then
		previous=$(sed -n 's/^created_install_dir=//p' "$manifest" | head -n 1)
		if [ "$previous" = 1 ]; then
			created_install_dir=1
		fi
	fi
	if {
		printf '# cmdmark install manifest; used by install.sh --uninstall\n'
		printf 'install_dir=%s\n' "$install_dir"
		printf 'created_install_dir=%s\n' "$created_install_dir"
		printf 'installed_gui=%s\n' "$1"
	} > "$manifest.tmp" 2>/dev/null && mv -f -- "$manifest.tmp" "$manifest" 2>/dev/null; then
		:
	else
		rm -f -- "$manifest.tmp"
		warn "could not record the install location in $manifest"
	fi
}

# The standalone CLI is one binary; cmdmarkd is a tiny alias, like the build produces.
install_daemon_alias() {
	alias_path=$install_dir/cmdmarkd
	if [ -L "$alias_path" ]; then
		target=$(readlink "$alias_path")
		case "$target" in
			cmdmark|"$install_dir/cmdmark") ;;
			*) die "refusing to replace user symlink $alias_path" ;;
		esac
		rm -f -- "$alias_path"
	elif [ -e "$alias_path" ]; then
		if ! grep -q 'cmdmarkd alias' "$alias_path" 2>/dev/null; then
			die "refusing to replace existing file $alias_path"
		fi
	fi
	temporary_alias=$(mktemp "$install_dir/.cmdmarkd.XXXXXX")
	cat > "$temporary_alias" <<'EOF'
#!/bin/sh
# cmdmarkd alias: delegate to the single cmdmark binary
exec "$(dirname -- "$0")/cmdmark" daemon --foreground "$@"
EOF
	chmod 0755 "$temporary_alias"
	mv -f -- "$temporary_alias" "$alias_path"
	temporary_alias=''
}

install_desktop_entry() {
	if [ -z "$share_home" ]; then
		warn 'HOME is not set; skipping the desktop menu entry'
		desktop_file=''
		return 0
	fi
	applications_dir=$share_home/applications
	if ! mkdir -p "$applications_dir" 2>/dev/null; then
		warn "could not create $applications_dir; skipping the desktop menu entry"
		desktop_file=''
		return 0
	fi
	desktop_file=$applications_dir/cmdmark.desktop
	if cat > "$desktop_file.tmp" <<EOF
[Desktop Entry]
Type=Application
Name=cmdmark
Comment=Command bookmarks and process manager
Exec="$install_dir/cmdmark-gui"
Icon=utilities-terminal
Terminal=false
Categories=Utility;
StartupNotify=true
EOF
	then
		mv -f -- "$desktop_file.tmp" "$desktop_file"
	else
		rm -f -- "$desktop_file.tmp"
		warn "could not write $desktop_file; skipping the desktop menu entry"
		desktop_file=''
	fi
}

check_gui_libraries() {
	command -v ldconfig >/dev/null 2>&1 || return 0
	missing=''
	for library in libxcb.so.1 libxkbcommon.so.0 libxkbcommon-x11.so.0; do
		if ! ldconfig -p 2>/dev/null | grep -Fq "$library"; then
			missing="$missing $library"
		fi
	done
	if [ -n "$missing" ]; then
		warn "the GUI needs libraries that are not installed:$missing"
		warn 'on Debian/Ubuntu: sudo apt install libxcb1 libxkbcommon0 libxkbcommon-x11-0'
		if [ "$interactive" = 1 ] && [ "$assume_yes" = 0 ]; then
			if ! confirm 'Continue installing the GUI anyway?' y; then
				printf 'Cancelled.\n'
				exit 0
			fi
		fi
	fi
}

report_install() {
	printf '\n'
	note "Installed cmdmark in $install_dir"
	printf '  %s\n' "$install_dir/cmdmark"
	printf '  %s\n' "$install_dir/cmdmarkd"
	if [ "$1" = gui ]; then
		printf '  %s\n' "$install_dir/cmdmark-gui"
		[ -z "$desktop_file" ] || printf '  %s\n' "$desktop_file"
	fi
	printf '\ncmdmark starts its daemon on demand; there is no service to enable.\n'
	printf 'Run %scmdmark%s in a terminal to pick and run a saved command.\n' "$bold" "$reset"
	case ":${PATH:-}:" in
		*":$install_dir:"*) ;;
		*)
			printf '\n%s%s%s is not on your PATH.\n' "$bold" "$install_dir" "$reset"
			printf 'Add it to your shell profile, for example:\n'
			printf '  export PATH="%s:$PATH"\n' "$install_dir"
			;;
	esac
	if [ "$1" = gui ]; then
		printf '\nLaunch cmdmark from your application menu or run %s.\n' "$install_dir/cmdmark-gui"
	fi
	running=$(daemon_pids "$install_dir/cmdmark")
	if [ -n "$running" ]; then
		printf '\nA cmdmarkd from the previous install is still running.\n'
		printf 'Stop it (active runs end) to load the new daemon, or rerun this script with --restart.\n'
	fi
}

install_cli() {
	ensure_platform
	if [ "$from_source" = 1 ]; then
		check_source_prerequisites
	else
		choose_downloader
	fi
	resolve_install_dir
	created_install_dir=0
	if [ ! -d "$install_dir" ]; then
		created_install_dir=1
	fi
	mkdir -p "$install_dir" 2>/dev/null || die "could not create install directory: $install_dir"
	[ -w "$install_dir" ] || die "install directory is not writable: $install_dir"
	if [ "$restart_daemon" = 1 ]; then
		stop_daemon "$install_dir/cmdmark"
	fi

	temporary_cli=$(mktemp "$install_dir/.cmdmark.XXXXXX")
	if [ "$from_source" = 1 ]; then
		printf 'Building and installing the cmdmark CLI...\n'
		build_from_source cli
		copy_binary "$script_dir/dist/cmdmark" "$temporary_cli"
	else
		printf 'Downloading the cmdmark CLI...\n'
		if ! download "https://github.com/$REPOSITORY/releases/latest/download/$CLI_ASSET" "$temporary_cli"; then
			if ! fallback_to_source cli; then
				die 'download failed: no cmdmark release is available; run ./install.sh --source from a checkout to build locally'
			fi
			copy_binary "$script_dir/dist/cmdmark" "$temporary_cli"
		fi
	fi
	verify_binary "$temporary_cli"
	chmod 0755 "$temporary_cli"
	mv -f -- "$temporary_cli" "$install_dir/cmdmark"
	temporary_cli=''

	install_daemon_alias
	write_manifest cli
	report_install cli
}

install_gui() {
	ensure_platform
	if [ "$from_source" = 1 ]; then
		check_source_prerequisites
	else
		choose_downloader
	fi
	check_gui_libraries
	resolve_install_dir
	created_install_dir=0
	if [ ! -d "$install_dir" ]; then
		created_install_dir=1
	fi
	mkdir -p "$install_dir" 2>/dev/null || die "could not create install directory: $install_dir"
	[ -w "$install_dir" ] || die "install directory is not writable: $install_dir"
	if [ "$restart_daemon" = 1 ]; then
		stop_daemon "$install_dir/cmdmark"
	fi

	temporary_cli=$(mktemp "$install_dir/.cmdmark.XXXXXX")
	temporary_gui=$(mktemp "$install_dir/.cmdmark-gui.XXXXXX")
	if [ "$from_source" = 1 ]; then
		printf 'Building and installing the cmdmark CLI and desktop GUI...\n'
		build_from_source gui
		copy_binary "$script_dir/dist/cmdmark" "$temporary_cli"
		copy_binary "$script_dir/dist/cmdmark-gui" "$temporary_gui"
	else
		printf 'Downloading the cmdmark CLI and desktop GUI...\n'
		cli_downloaded=0
		gui_downloaded=0
		if download "https://github.com/$REPOSITORY/releases/latest/download/$CLI_ASSET" "$temporary_cli"; then
			cli_downloaded=1
		fi
		if download "https://github.com/$REPOSITORY/releases/latest/download/$GUI_ASSET" "$temporary_gui"; then
			gui_downloaded=1
		fi
		if [ "$cli_downloaded" = 0 ] || [ "$gui_downloaded" = 0 ]; then
			if ! fallback_to_source gui; then
				die 'download failed: no cmdmark release is available; run ./install.sh --source from a checkout to build locally'
			fi
			copy_binary "$script_dir/dist/cmdmark" "$temporary_cli"
			copy_binary "$script_dir/dist/cmdmark-gui" "$temporary_gui"
		fi
	fi
	verify_binary "$temporary_cli"
	verify_binary "$temporary_gui"
	chmod 0755 "$temporary_cli" "$temporary_gui"
	mv -f -- "$temporary_cli" "$install_dir/cmdmark"
	temporary_cli=''
	mv -f -- "$temporary_gui" "$install_dir/cmdmark-gui"
	temporary_gui=''

	install_daemon_alias
	install_desktop_entry
	write_manifest gui
	report_install gui
}

daemon_pids() {
	cli_path=$1
	pids=''
	[ -n "$cli_path" ] || { printf '%s' "$pids"; return 0; }
	cli_real=$(readlink -f "$cli_path" 2>/dev/null) || cli_real=$cli_path
	for proc in /proc/[0-9]*; do
		[ -d "$proc" ] || continue
		exe=$(readlink "$proc/exe" 2>/dev/null) || continue
		case "$exe" in
			"$cli_path"|"$cli_real"|"$cli_path (deleted)"|"$cli_real (deleted)") ;;
			*) continue ;;
		esac
		cmdline=$(tr '\0' ' ' < "$proc/cmdline" 2>/dev/null) || continue
		case "$cmdline" in
			*daemon*) pids="$pids ${proc#/proc/}" ;;
		esac
	done
	printf '%s' "$pids"
}

stop_daemon() {
	cli_path=$1
	cli_real=$(readlink -f "$cli_path" 2>/dev/null) || cli_real=$cli_path
	pids=$(daemon_pids "$cli_path")
	[ -n "$pids" ] || return 0
	printf 'Stopping cmdmarkd...\n'
	for pid in $pids; do
		kill -TERM "$pid" 2>/dev/null || true
	done
	remaining=''
	attempt=0
	while [ "$attempt" -lt 5 ]; do
		remaining=''
		for pid in $pids; do
			if kill -0 "$pid" 2>/dev/null; then
				remaining="$remaining $pid"
			fi
		done
		[ -n "$remaining" ] || break
		sleep 1
		attempt=$((attempt + 1))
	done
	for pid in $remaining; do
		exe=$(readlink "/proc/$pid/exe" 2>/dev/null) || continue
		case "$exe" in
			"$cli_path"|"$cli_real"|"$cli_path (deleted)"|"$cli_real (deleted)")
				kill -KILL "$pid" 2>/dev/null || true
				;;
		esac
	done
}

remove_path() {
	path=$1
	[ -n "$path" ] || return 0
	if [ -e "$path" ] || [ -L "$path" ]; then
		printf '  remove %s\n' "$path"
		rm -rf -- "$path"
	fi
}

read_manifest() {
	if [ -n "$state_home" ]; then
		manifest=$(manifest_path)
		if [ -f "$manifest" ]; then
			value=$(sed -n 's/^install_dir=//p' "$manifest" | head -n 1)
			if [ -n "$value" ]; then
				install_dir=$value
			fi
			value=$(sed -n 's/^created_install_dir=//p' "$manifest" | head -n 1)
			case "$value" in
				0|1) created_install_dir=$value ;;
			esac
		fi
	fi
}

uninstall_cmdmark() {
	if [ "$interactive" = 0 ] && [ "$assume_yes" = 0 ]; then
		die 'refusing to uninstall without confirmation; pass --yes'
	fi
	created_install_dir=0
	if [ -z "$install_dir" ]; then
		read_manifest
	fi
	resolve_install_dir 'Install directory to remove'

	case "$install_dir" in
		'/'|'') die 'refusing to uninstall from an unsafe directory' ;;
	esac

	state_dir=''
	[ -z "$state_home" ] || state_dir=$state_home/cmdmark
	socket_path=''
	[ -z "${XDG_RUNTIME_DIR:-}" ] || socket_path=${XDG_RUNTIME_DIR%/}/cmdmark.sock
	desktop_file=''
	[ -z "$share_home" ] || desktop_file=$share_home/applications/cmdmark.desktop
	autostart_file=''
	[ -z "$config_home" ] || autostart_file=$config_home/autostart/cmdmark.desktop
	unit_file=''
	[ -z "$config_home" ] || unit_file=$config_home/systemd/user/cmdmarkd.service
	config_dir=''
	[ -z "$config_home" ] || config_dir=$config_home/cmdmark
	data_dir=''
	[ -z "$share_home" ] || data_dir=$share_home/cmdmark
	cache_dir=''
	[ -z "$cache_home" ] || cache_dir=$cache_home/cmdmark

	found=0
	printf 'The following will be removed:\n'
	for path in \
		"$install_dir/cmdmark" \
		"$install_dir/cmdmarkd" \
		"$install_dir/cmdmark-gui" \
		"$desktop_file" \
		"$autostart_file" \
		"$unit_file" \
		"$state_dir" \
		"$config_dir" \
		"$data_dir" \
		"$cache_dir" \
		"$socket_path"
	do
		[ -n "$path" ] || continue
		if [ -e "$path" ] || [ -L "$path" ]; then
			printf '  %s\n' "$path"
			found=1
		fi
	done
	if [ "$found" = 0 ]; then
		printf '  (nothing found)\n'
	fi

	if [ "$assume_yes" = 0 ]; then
		printf '\nThis deletes the cmdmark database, saved commands, run logs and settings.\n'
		if ! confirm 'Remove cmdmark and all of its local data?' n; then
			printf 'Cancelled.\n'
			exit 0
		fi
	fi

	if [ -f "$unit_file" ] && grep -q 'cmdmark' "$unit_file" 2>/dev/null; then
		if command -v systemctl >/dev/null 2>&1; then
			systemctl --user disable --now cmdmarkd.service >/dev/null 2>&1 || true
		fi
	fi
	stop_daemon "$install_dir/cmdmark"

	remove_path "$install_dir/cmdmark"
	remove_path "$install_dir/cmdmarkd"
	remove_path "$install_dir/cmdmark-gui"
	remove_path "$desktop_file"
	remove_path "$autostart_file"
	if [ -n "$unit_file" ]; then
		remove_path "$unit_file"
		for link in "$config_home"/systemd/user/*.wants/cmdmarkd.service; do
			[ -e "$link" ] || [ -L "$link" ] || continue
			remove_path "$link"
		done
		if command -v systemctl >/dev/null 2>&1; then
			systemctl --user daemon-reload >/dev/null 2>&1 || true
		fi
	fi
	remove_path "$state_dir"
	remove_path "$config_dir"
	remove_path "$data_dir"
	remove_path "$cache_dir"
	remove_path "$socket_path"
	if [ "$created_install_dir" = 1 ]; then
		rmdir -- "$install_dir" 2>/dev/null || true
	fi

	printf '\n'
	note 'cmdmark has been removed.'
}

if [ -z "$mode" ]; then
	if [ "$interactive" = 1 ]; then
		choose_mode
	else
		mode=cli
	fi
fi

case "$mode" in
	cli) install_cli ;;
	gui) install_gui ;;
	uninstall) uninstall_cmdmark ;;
	*) die "unknown mode: $mode" ;;
esac
