#!/bin/bash
# NeSuSFSM - NewSuSFSManager build script
#
# WebUI is built IN PLACE (webui/ -> module/webroot) so:
#   - pnpm's node_modules is cached in webui/ and reused instead of reinstalled
#     into a throwaway build dir on every run
#   - a rebuild where nothing in webui/ changed does not run vite at all
#
# flags:
#   --force       ignore both caches
#   --skip-webui  do not build or check the WebUI, package module/ as-is
#   --clean       drop node_modules + caches first
set -e

MODULE_NAME="nesusfsm"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BUILD_DIR="${SCRIPT_DIR}/build"
WEBUI_DIR="${SCRIPT_DIR}/webui"
MODULE_DIR="${SCRIPT_DIR}/module"
CACHE_DIR="${SCRIPT_DIR}/.build-cache"
WEBROOT_DIR="${MODULE_DIR}/webroot"

FORCE=0
SKIP_WEBUI=0

for arg in "$@"; do
	case "$arg" in
		--force) FORCE=1 ;;
		--skip-webui) SKIP_WEBUI=1 ;;
		--clean)
			rm -rf "$WEBUI_DIR/node_modules" "$CACHE_DIR" "$WEBROOT_DIR"
			echo "[+] caches cleared"
			;;
		*) echo "[-] unknown flag: $arg"; exit 1 ;;
	esac
done

# static gate: nothing but the CLI and the installer may write the config dir
if [ -x "${SCRIPT_DIR}/tools/check-config-writes.sh" ]; then
	"${SCRIPT_DIR}/tools/check-config-writes.sh" || exit 1
fi

# the config merge touches user data: its cases run on every build
if [ -x "${SCRIPT_DIR}/tools/test-config-merge.sh" ]; then
	echo "[*] config merge cases"
	"${SCRIPT_DIR}/tools/test-config-merge.sh" || exit 1
fi

# the backup page's JSON parser runs against a captured 7z listing, since the
# archived tool itself is an Android binary that cannot run here
if [ -x "${SCRIPT_DIR}/tools/test-backup-json.sh" ]; then
	"${SCRIPT_DIR}/tools/test-backup-json.sh" || exit 1
fi

# core API gate: four-part version, shipped scripts fit it, and a changed
# surface must carry a bump. A script author cannot defend against a silent
# API change, so the build refuses to make one.
if [ -x "${SCRIPT_DIR}/tools/check-core-version.sh" ]; then
	"${SCRIPT_DIR}/tools/check-core-version.sh" || exit 1
fi

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

print_info() { echo -e "${GREEN}[+]${NC} $1"; }
print_warn() { echo -e "${YELLOW}[!]${NC} $1"; }
print_error() { echo -e "${RED}[-]${NC} $1"; }

deps_sig() {
	cat "$WEBUI_DIR/package.json" "$WEBUI_DIR/pnpm-lock.yaml" 2>/dev/null |
		md5sum | cut -d' ' -f1
}

webui_sig() {
	{
		find "$WEBUI_DIR" -type f \
			\( -name '*.js' -o -name '*.html' -o -name '*.css' -o -name '*.json' \
			-o -name '*.xml' -o -name '*.svg' -o -name '*.png' -o -name '*.md' \) \
			-not -path '*/node_modules/*' -not -path '*/webroot/*' \
			-print0 2>/dev/null |
			sort -z | xargs -0 md5sum 2>/dev/null
	} | md5sum | cut -d' ' -f1
}

check_prerequisites() {
	print_info "Checking prerequisites..."
	for bin in pnpm node zip; do
		command -v "$bin" >/dev/null 2>&1 || { print_error "$bin is not installed"; exit 1; }
	done
	[ -d "$MODULE_DIR" ] || { print_error "module dir not found: $MODULE_DIR"; exit 1; }
	[ -f "$MODULE_DIR/module.prop" ] || { print_error "module.prop not found"; exit 1; }
	[ -d "$WEBUI_DIR" ] || { print_warn "no webui dir"; SKIP_WEBUI=1; }
	mkdir -p "$CACHE_DIR"
}

install_deps() {
	local sig
	sig=$(deps_sig)
	if [ "$FORCE" != "1" ] && [ -d "$WEBUI_DIR/node_modules" ] &&
		[ -f "$CACHE_DIR/deps.md5" ] && [ "$(cat "$CACHE_DIR/deps.md5")" = "$sig" ]; then
		print_info "dependencies unchanged - reusing webui/node_modules"
		return
	fi

	print_info "Installing webui dependencies..."
	cd "$WEBUI_DIR"
	if [ -f pnpm-lock.yaml ]; then
		pnpm install --frozen-lockfile --config.verify-deps-before-run=false || {
			print_warn "lockfile out of date, regenerating"
			pnpm install --no-frozen-lockfile
		}
	else
		pnpm install
	fi
	cd "$SCRIPT_DIR"
	echo "$sig" > "$CACHE_DIR/deps.md5"
}

build_webui() {
	[ "$SKIP_WEBUI" = "1" ] && { print_warn "skipping webui build"; return; }

	install_deps

	local sig
	sig=$(webui_sig)
	if [ "$FORCE" != "1" ] && [ -f "$CACHE_DIR/webroot.md5" ] &&
		[ "$(cat "$CACHE_DIR/webroot.md5")" = "$sig" ] &&
		[ -f "$WEBROOT_DIR/index.html" ]; then
		print_info "webui unchanged - reusing module/webroot"
		return
	fi

	print_info "Building webui -> module/webroot ..."
	cd "$WEBUI_DIR"
	pnpm build
	cd "$SCRIPT_DIR"
	echo "$sig" > "$CACHE_DIR/webroot.md5"
}

get_version_info() {
	print_info "Reading version from module.prop..."
	VERSION_CODE=$(sed -n 's/^versionCode=//p' "$MODULE_DIR/module.prop" | head -n1)
	VERSION=$(sed -n 's/^version=//p' "$MODULE_DIR/module.prop" | head -n1)
	[ -n "$VERSION_CODE" ] || { print_error "no versionCode in module.prop"; exit 1; }
	[ -n "$VERSION" ] || { print_error "no version in module.prop"; exit 1; }

	# versionCode is not a free-form number: MAJOR*10000 + MINOR*100 + PATCH.
	# A mismatch here means someone bumped one field and forgot the other, and
	# the manager would then keep the old module or refuse the update.
	semver="${VERSION#v}"
	major=$(echo "$semver" | cut -d. -f1)
	minor=$(echo "$semver" | cut -d. -f2)
	patch=$(echo "$semver" | cut -d. -f3)
	for part in "$major" "$minor" "$patch"; do
		case "$part" in
			''|*[!0-9]*) print_error "version '$VERSION' is not MAJOR.MINOR.PATCH"; exit 1 ;;
		esac
	done
	[ "$minor" -le 99 ] && [ "$patch" -le 99 ] || {
		print_error "minor and patch must be <= 99 (got $VERSION)"; exit 1
	}
	expected=$((major * 10000 + minor * 100 + patch))
	if [ "$expected" != "$VERSION_CODE" ]; then
		print_error "versionCode $VERSION_CODE does not match $VERSION (expected $expected)"
		print_error "rule: versionCode = MAJOR*10000 + MINOR*100 + PATCH"
		exit 1
	fi

	ZIP_NAME="${MODULE_NAME}_${VERSION}"
	print_info "Version: $VERSION (code: $VERSION_CODE)"
}

package_module() {
	print_info "Packaging module..."
	rm -rf "$BUILD_DIR/module"
	rm -f "$BUILD_DIR"/*.zip
	mkdir -p "$BUILD_DIR/module"
	cp -r "$MODULE_DIR"/. "$BUILD_DIR/module/"

	# the payload list: what this build considers the whole of module/scripts.
	# Anything of that shape found on a device which is not on this list is a
	# leftover from an older install (a hot install merges instead of replacing)
	# and gets removed by `--sync-module` at boot and after a hot install
	: > "$BUILD_DIR/module/scripts.manifest"
	for f in "$MODULE_DIR"/scripts/*; do
		[ -f "$f" ] || continue
		printf '%s\n' "$(basename "$f")" >> "$BUILD_DIR/module/scripts.manifest"
	done

	# every file in the payload with its md5, so a device can answer "is the
	# script that is running the script that was shipped" without trusting a
	# version string (module.prop is rewritten at runtime and proves nothing)
	(
		cd "$BUILD_DIR/module"
		# configs/ are consumed by the installer and custom.css moves into the
		# config dir: neither is supposed to exist after a successful install,
		# so neither belongs in the "should be on disk" manifest
		find . -type f ! -name payload.md5 ! -name module.prop.baseline \
			! -path './configs/*' ! -path './custom.css' \
			-exec md5sum {} + | sed 's|\./||' | sort -k2
	) > "$BUILD_DIR/module/payload.md5"

	# GPL-3.0: the license text ships with the binary, not only in the repo
	for doc in LICENSE NOTICE; do
		[ -f "$SCRIPT_DIR/$doc" ] && cp "$SCRIPT_DIR/$doc" "$BUILD_DIR/module/$doc"
	done

	cd "$BUILD_DIR/module"
	zip -qr "../$ZIP_NAME.zip" .
	cd "$SCRIPT_DIR"

	print_info "Zip created: $BUILD_DIR/$ZIP_NAME.zip"
}

main() {
	check_prerequisites
	build_webui
	get_version_info
	package_module
	print_info "Done: $BUILD_DIR/$ZIP_NAME.zip"
}

main "$@"
