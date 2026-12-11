#!/bin/sh
# install.sh — put Super-AutoRecon on a machine, or take it off again.
#
#   ./install.sh                   install or update, for the account running it
#   ./install.sh --dry-run         print every step, change nothing
#   ./install.sh --uninstall       restore config backups and remove what this repo installed
#   sudo ./install.sh --root       do the same for root, so `sudo autorecon` runs this code too
#
# The engine, the plugin set, the configuration and the wordlist all live in this repository, so
# there is no upstream download and no patch to apply. This script installs the package, refreshes
# the per-user plugin and config directories (AutoRecon only seeds those when they are absent, so an
# existing install would otherwise keep its old plugins), and puts the launcher, the ident helper and
# the SysReptor commands on PATH. Nothing here needs root.
set -eu

REPO=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
SRC="$REPO/autorecon"
CFG="$HOME/.config/AutoRecon"
DATA="$HOME/.local/share/AutoRecon"
BIN="$HOME/.local/bin"
DRY=0
MODE=install
# Set in root mode: copies into root's tree must not keep the invoking user's ownership.
HARDEN=0

for a in "$@"; do
	case "$a" in
		--dry-run) DRY=1 ;;
		--uninstall) MODE=uninstall ;;
		--root) MODE=root ;;
		-h|--help) sed -n '2,8p' "$0"; exit 0 ;;
		*) echo "unknown option: $a" >&2; exit 2 ;;
	esac
done

VERSION=$(sed -n 's/^VERSION = "\(.*\)"$/\1/p' "$SRC/main.py")
[ -n "$VERSION" ] || { echo "cannot read VERSION from $SRC/main.py" >&2; exit 1; }
STAMP=$(date +%Y-%m-%d-%H%M%S)

say() { printf '  %s\n' "$*"; }
# A backup path that is not already in use. The stamp carries the time, so two installs on the same
# day no longer land on one name; the counter covers two inside the same second. Nothing is deleted
# to make room: --uninstall restores the NEWEST backup, so overwriting the older one threw away the
# only record of the state before the first install of the day.
uniq_path() {
	_p=$1 _i=1
	while [ -e "$_p" ]; do _p="$1-$_i"; _i=$((_i + 1)); done
	printf '%s\n' "$_p"
}
step() { printf '\n[%s] %s\n' "$1" "$2"; }
run() {
	if [ "$DRY" = 1 ]; then printf '  would run: %s\n' "$*"; else "$@"; fi
}

# Refresh a per-user directory from the repository. AutoRecon seeds $DATA/plugins and the two .toml
# files only when they do not exist yet, so an install that already has them would never see this
# repository's versions. Anything replaced is kept beside it as .bak-<date>.
refresh_plugins() {
	d=$1
	step "$2" "Plugins -> $d"
	say "$(ls -1 "$SRC"/default-plugins/*.py | wc -l | tr -d ' ') files"
	if [ -d "$d" ]; then
		b=$(uniq_path "$d.bak-$STAMP")
		say "keeping the current directory as $(basename "$b")"
		run cp -a "$d" "$b"
		run rm -rf "$d"
	fi
	run mkdir -p "$(dirname "$d")"
	# Plain cp, not cp -a/-p: this repo lives in the invoking user's home, and preserving ownership
	# would leave root importing and running files that user owns and can rewrite.
	run cp -R "$SRC/default-plugins" "$d"
	# The stamp goes next to the plugins, in the data directory: main.py warns when
	# <data_dir>/VERSION-<version> is absent, and the config directory is not what it looks at.
	run touch "$(dirname "$d")/VERSION-$VERSION"
	harden_tree "$d"
}

refresh_config() {
	d=$1
	step "$2" "Configuration -> $d"
	run mkdir -p "$d"
	# global.toml ships @WORDLISTS@ rather than an absolute path, because AutoRecon expands neither ~
	# nor $HOME inside a config value. The real directory goes in here. Comparing the substituted
	# text, not the repo file, keeps a re-run a no-op when nothing actually changed.
	TMPC=$(mktemp -d)
	for n in config.toml global.toml; do
		sed "s|@WORDLISTS@|$WORDLISTS|g" "$SRC/$n" > "$TMPC/$n"
		if [ -f "$d/$n" ] && ! cmp -s "$TMPC/$n" "$d/$n"; then
			b=$(uniq_path "$d/$n.bak-$STAMP")
			say "backing up the existing $n as $(basename "$b")"
			run cp -p "$d/$n" "$b"
		fi
		run cp "$TMPC/$n" "$d/$n"
	done
	rm -rf "$TMPC"
	say "wordlist directory written as $WORDLISTS"
	# main.py checks for a stamp in BOTH trees, separately: <config_dir>/VERSION-<version> for the
	# .toml files and <data_dir>/VERSION-<version> for the plugins. Missing either one makes it tell
	# the operator to delete that directory. refresh_plugins writes the other.
	run touch "$d/VERSION-$VERSION"
	harden_tree "$d"
}

refresh_wordlists() {
	d=$1
	step "$2" "Wordlists -> $d"
	run mkdir -p "$d"
	run cp "$SRC"/wordlists/* "$d/"
	harden_tree "$d"
}

# In root mode, make everything just copied into root's tree root-owned and not group-writable.
# cp over a file that already exists keeps the owner it had, so this is also what repairs an
# install made by an earlier version of this script.
harden_tree() {
	[ "$HARDEN" = 1 ] || return 0
	run chown -R root:root "$1"
	run chmod -R go-w "$1"
	say "owned by root, not group-writable"
}

if [ "$MODE" = root ]; then
	# AutoRecon only scans UDP as root, so `sudo autorecon` is effectively a second installation:
	# root has its own config, its own plugins directory, and on Kali its own copy of the package
	# under /usr/lib/python3/dist-packages. Without this step `autorecon` and `sudo autorecon`
	# disagree about the output layout, and root's config alone is worse than neither — the stock
	# code ignores results-dir-name and leaves basedir where it was, scattering the report files.
	[ "$(id -u)" = 0 ] || { echo "--root needs root: sudo $0 --root" >&2; exit 2; }
	RCFG=/root/.config/AutoRecon
	RDATA=/root/.local/share/AutoRecon
	HARDEN=1
	WORDLISTS="$RDATA/wordlists"

	step 1 "Finding the AutoRecon root runs"
	# From inside this repository, 'import autorecon' finds ./autorecon rather than root's installed
	# package, and the engine step would then decide there was nothing to copy. Ask from elsewhere.
	RPKG=$(cd / && python3 -c 'import autorecon, os; print(os.path.dirname(autorecon.__file__))' 2>/dev/null || true)
	[ -n "${RPKG:-}" ] && [ -d "$RPKG" ] || { echo "  root has no importable autorecon; install it first" >&2; exit 1; }
	say "package: $RPKG"
	say "launcher: $(command -v autorecon || echo '(not on PATH)')"

	step 2 "Engine -> $RPKG"
	if [ "$RPKG" = "$SRC" ]; then
		say "root already imports this repository; nothing to copy"
	else
		BK=$(uniq_path "$RDATA/package-backup-$STAMP")
		say "backing the originals up to $BK"
		run mkdir -p "$BK"
		for f in config.py main.py io.py plugins.py targets.py; do
			[ -f "$RPKG/$f" ] && run cp -p "$RPKG/$f" "$BK/"
		done
		# Plain cp, then chown: cp -p here would leave the engine root executes owned by the
		# invoking user, at this file's mode, inside a world-traversable directory -- that user
		# could then rewrite what sudo autorecon runs. cp over an existing file keeps its old
		# owner, so the chown is what matters, not the copy.
		run cp "$SRC"/config.py "$SRC"/main.py "$SRC"/io.py "$SRC"/plugins.py "$SRC"/targets.py "$RPKG/"
		run cp "$SRC/config.toml" "$SRC/global.toml" "$RPKG/"
		# The report's custom-tool disclosure diffs the active plugins against the vendored
		# upstream baseline. Without it here, sudo autorecon finds no baseline and falls back to
		# Kali's apt-packaged default-plugins, so an apt upgrade of autorecon would silently
		# change what counts as a local modification. Data only: nothing under it is imported
		# or executed. The case guard is why this is not a bare rm -rf on a variable.
		if [ -d "$SRC/upstream-baseline" ]; then
			case "$RPKG" in
				/*/autorecon)
					[ -d "$RPKG/upstream-baseline" ] && run rm -rf "$RPKG/upstream-baseline"
					run cp -R "$SRC/upstream-baseline" "$RPKG/"
					run chown -R root:root "$RPKG/upstream-baseline"
					run find "$RPKG/upstream-baseline" -type d -exec chmod 755 {} +
					run find "$RPKG/upstream-baseline" -type f -exec chmod 644 {} +
					say "upstream baseline for the report's disclosure: $(ls -1 "$SRC"/upstream-baseline/default-plugins/*.py | wc -l | tr -d ' ') files"
					;;
				*) say "NOT copying the upstream baseline: unexpected package path $RPKG" ;;
			esac
		fi
		for f in config.py main.py io.py plugins.py targets.py config.toml global.toml; do
			run chown root:root "$RPKG/$f"
			run chmod 644 "$RPKG/$f"
		done
		say "owned by root, mode 644"
		say "note: on Kali this is a distribution package, so upgrading it reverts these files"
		say "      re-run this afterwards; check with: sudo autorecon --help | grep results-dir-name"
	fi

	refresh_plugins "$RDATA/plugins" 3
	refresh_config "$RCFG" 4
	refresh_wordlists "$RDATA/wordlists" 5

	if [ "$DRY" = 1 ]; then
		printf '\nDry run only; nothing changed.\n'
	else
		printf '\nDone. sudo autorecon now runs the same code, plugins and layout.\n'
		printf 'Check it:  sudo autorecon --help | grep -c results-dir-name\n'
		printf '           diff <(autorecon --list) <(sudo autorecon --list)\n'
	fi
	exit 0
fi

if [ "$MODE" = uninstall ]; then
	step 1 "Restoring the previous plugins directory, if there is one"
	# Sorted by NAME, not mtime: the directories are copied with cp -a, which preserves the source's
	# timestamp, so a backup's mtime says when its contents last changed and not when it was taken.
	# The names end in the stamp, so a lexical sort is chronological, and a legacy date-only name
	# sorts before the timestamped ones taken the same day, which is the right order for it.
	b=$(ls -1d "$DATA"/plugins.bak-* 2>/dev/null | sort | tail -1 || true)
	if [ -n "${b:-}" ]; then
		say "plugins <- $(basename "$b")"
		run rm -rf "$DATA/plugins"
		run cp -a "$b" "$DATA/plugins"
	else
		say "no backup of the plugins directory; removing the files this repo installed"
		for f in "$SRC"/default-plugins/*.py; do
			t="$DATA/plugins/$(basename "$f")"
			[ -f "$t" ] && run rm -f "$t"
		done
	fi

	step 2 "Restoring the newest config backup, if there is one"
	for n in config.toml global.toml; do
		b=$(ls -1 "$CFG/$n".bak-* 2>/dev/null | sort | tail -1 || true)
		if [ -n "${b:-}" ]; then say "$n <- $(basename "$b")"; run cp -p "$b" "$CFG/$n"
		else say "no backup of $n; leaving it as it is"; fi
	done

	step 3 "Removing the launcher, helper, wordlist and SysReptor commands"
	for t in "$BIN/autorecon-exam" "$BIN/ident-query" "$DATA/wordlists/darkweb2017-top100.txt" \
	         "$BIN/sysreptor-push" "$BIN/sysreptor-start" "$BIN/sysreptor-stop"; do
		[ -f "$t" ] && run rm -f "$t"
	done

	SRD="${SYSREPTOR_DEPLOY:-$HOME/sysreptor/deploy}"
	if [ -d "$SRD/custom_plugins/autoreconimport" ]; then
		step 4 "Removing the SysReptor plugin from $SRD/custom_plugins"
		run rm -rf "$SRD/custom_plugins/autoreconimport"
		say "your docker-compose.override.yml is left as it is; delete it to unset PLUGIN_DIRS"
		say "your stored API token in ~/.config/sysreptor-push is left alone too"
	fi

	step 5 "Super-AutoRecon itself is left alone"
	say "remove it with: pipx uninstall super-autorecon"
	printf '\nDone.%s\n' "$([ "$DRY" = 1 ] && printf ' (dry run: nothing changed)' || true)"
	exit 0
fi

WORDLISTS="$DATA/wordlists"

step 1 "Super-AutoRecon $VERSION via pipx"
if ! command -v pipx >/dev/null 2>&1; then
	echo "  pipx is not on PATH; install it first (apt install pipx)" >&2
	exit 1
fi
if pipx list --short 2>/dev/null | awk '$1=="autorecon"{found=1} END{exit !found}'; then
	say "pipx has upstream 'autorecon' installed; it provides the same 'autorecon' command"
	say "remove it first so the two do not fight over ~/.local/bin/autorecon:"
	say "  pipx uninstall autorecon"
	exit 1
fi
run pipx install --force "$REPO"
say "command: $BIN/autorecon"

refresh_plugins "$DATA/plugins" 2
refresh_config "$CFG" 3
refresh_wordlists "$DATA/wordlists" 4

step 5 "Launcher and helper -> $BIN"
run mkdir -p "$BIN"
run cp -p "$REPO/launchers/autorecon-exam" "$BIN/autorecon-exam"
run cp -p "$REPO/helpers/ident-query" "$BIN/ident-query"
run chmod +x "$BIN/autorecon-exam" "$BIN/ident-query"
case ":$PATH:" in *":$BIN:"*) ;; *) say "note: $BIN is not on your PATH" ;; esac

step 6 "SysReptor add-on (optional)"
run cp -p "$REPO/sysreptor/bin/sysreptor-push" "$REPO/sysreptor/bin/sysreptor-start" "$REPO/sysreptor/bin/sysreptor-stop" "$BIN/"
run chmod +x "$BIN/sysreptor-push" "$BIN/sysreptor-start" "$BIN/sysreptor-stop"
SRD="${SYSREPTOR_DEPLOY:-$HOME/sysreptor/deploy}"
if [ -d "$SRD" ]; then
	run mkdir -p "$SRD/custom_plugins/autoreconimport"
	run cp -R "$REPO/sysreptor/plugin/autoreconimport/." "$SRD/custom_plugins/autoreconimport/"
	say "plugin -> $SRD/custom_plugins/autoreconimport"
	if [ -f "$SRD/docker-compose.override.yml" ]; then
		say "keeping your own docker-compose.override.yml"
		grep -q custom_plugins "$SRD/docker-compose.override.yml" 2>/dev/null || \
			say "warning: it has no custom_plugins mount; compare it with sysreptor/docker-compose.override.yml"
	else
		run cp -p "$REPO/sysreptor/docker-compose.override.yml" "$SRD/"
	fi
	say "restart SysReptor to load it:  sysreptor-start"
else
	say "no SysReptor deploy folder at $SRD, so only the commands were installed"
	say "install SysReptor first, then re-run this, or see sysreptor/README.md"
fi

if [ "$DRY" = 1 ]; then
	printf '\nDry run only; nothing changed.\n'
else
	printf '\nDone. Check it with:  autorecon --list | head\n'
	printf 'Then:  mkdir -p ~/lab/TARGET && cd ~/lab/TARGET && autorecon TARGET\n'
	printf 'Results land in ./Scan_Results — read _triage.md first.\n'
fi
