#!/usr/bin/env bash
# Build MacAuth, stage dist/MacAuth.app, and launch it.
#
# Usage: script/build_and_run.sh [--verify] [--logs] [--test] [--unit-tests] [--build-only] [--release]
#
#   (no flag)     stop any running MacAuth, build, stage, launch
#   --verify      also confirm the process is running and the bundle/version match
#   --logs        after launching, stream MacAuth's (privacy-redacted) unified log
#   --test        run the core package tests and the full Xcode test suite, then exit
#   --unit-tests  run core package tests and MacAuthTests only (no UI tests), then exit
#   --build-only  build and stage without launching
#   --release     build the Release configuration
#
# Signing: Config/Shared.xcconfig signs automatically with your team
# (Apple Development). Set MACAUTH_TEAM_ID (and optionally MACAUTH_SIGN_IDENTITY)
# to sign with another team. Nothing here notarizes, publishes, or uploads.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROJECT="$ROOT/MacAuth.xcodeproj"
SCHEME="MacAuth"
DERIVED="$ROOT/.build/DerivedData"
DIST="$ROOT/dist"
APP="$DIST/MacAuth.app"
EXECUTABLE="$APP/Contents/MacOS/MacAuth"
CONFIGURATION="Debug"
VERIFY=0 LOGS=0 TEST=0 UNIT_ONLY=0 LAUNCH=1

for arg in "$@"; do
  case "$arg" in
    --verify) VERIFY=1 ;;
    --logs) LOGS=1 ;;
    --test) TEST=1 ;;
    --unit-tests) TEST=1; UNIT_ONLY=1 ;;
    --build-only) LAUNCH=0 ;;
    --release) CONFIGURATION="Release" ;;
    -h|--help) sed -n '2,19p' "$0"; exit 0 ;;
    *) echo "Unknown option: $arg" >&2; exit 64 ;;
  esac
done

die() { echo "error: $*" >&2; exit 1; }
step() { printf '\n==> %s\n' "$*"; }

[[ "$(uname -s)" == "Darwin" ]] || die "MacAuth is a macOS app. Build it on macOS 26 or later with Xcode 26."
command -v xcodebuild >/dev/null || die "xcodebuild not found. Install Xcode 26 and run: sudo xcode-select -s /Applications/Xcode.app"
SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version 2>/dev/null || echo 0)"
[[ "${SDK_VERSION%%.*}" -ge 26 ]] || die "The macOS 26 SDK is required (found $SDK_VERSION)."

SIGNING_ARGS=()
if [[ -n "${MACAUTH_TEAM_ID:-}" ]]; then
  # The team ID is the certificate subject's OU (not the "(…)" in the identity name).
  security find-certificate -a -p -c "Development" 2>/dev/null \
    | awk '/BEGIN CERT/{c=""} {c=c $0 "\n"} /END CERT/{cmd="openssl x509 -noout -subject"; printf "%s", c | cmd; close(cmd)}' \
    | grep -Eq "OU ?= ?$MACAUTH_TEAM_ID([,/]|$)" \
    || die "No code-signing certificate for team $MACAUTH_TEAM_ID on this Mac. Sign in under Xcode › Settings › Accounts and create an Apple Development certificate, or unset MACAUTH_TEAM_ID to sign locally."
  SIGNING_ARGS+=("DEVELOPMENT_TEAM=$MACAUTH_TEAM_ID" "CODE_SIGN_IDENTITY=${MACAUTH_SIGN_IDENTITY:-Apple Development}")
fi

# Swift packages. MaclovingKit is a private GitHub repo, so this Mac's git account may not be able
# to fetch it. When this checkout, or another checkout of MacAuth on this Mac (a worktree or the
# main one), already has every pinned revision, build from those without contacting GitHub.
RESOLVED="$PROJECT/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
PACKAGES="$DERIVED/SourcePackages"

pinned_packages() {  # prints "<checkout name> <revision>" per pin
  local i=0 location
  while location="$(plutil -extract "pins.$i.location" raw -o - "$RESOLVED" 2>/dev/null)"; do
    location="${location%.git}"
    echo "${location##*/} $(plutil -extract "pins.$i.state.revision" raw -o - "$RESOLVED")"
    i=$((i + 1))
  done
}

has_pinned_packages() {  # $1: a SourcePackages folder
  local name revision
  [[ -d "$1/checkouts" ]] || return 1
  while read -r name revision; do
    [[ "$(git -C "$1/checkouts/$name" rev-parse HEAD 2>/dev/null)" == "$revision" ]] || return 1
  done < <(pinned_packages)
}

PACKAGE_ARGS=()
if ! has_pinned_packages "$PACKAGES"; then
  while read -r checkout; do
    other="$checkout/.build/DerivedData/SourcePackages"
    if [[ "$checkout" != "$ROOT" ]] && has_pinned_packages "$other"; then
      echo "Using the Swift packages already resolved in $checkout"
      rm -rf "$PACKAGES"
      mkdir -p "$DERIVED"
      ditto "$other" "$PACKAGES"
      break
    fi
  done < <(git -C "$ROOT" worktree list --porcelain 2>/dev/null | sed -n 's/^worktree //p')
fi
if has_pinned_packages "$PACKAGES"; then
  PACKAGE_ARGS=(-skipPackageUpdates -disableAutomaticPackageResolution)
fi

run_xcodebuild() {
  local log="$ROOT/.build/xcodebuild-$1.log"
  mkdir -p "$ROOT/.build"
  shift
  if ! xcodebuild -project "$PROJECT" -scheme "$SCHEME" -configuration "$CONFIGURATION" \
      -derivedDataPath "$DERIVED" -destination 'platform=macOS' -allowProvisioningUpdates \
      ${SIGNING_ARGS[@]+"${SIGNING_ARGS[@]}"} ${PACKAGE_ARGS[@]+"${PACKAGE_ARGS[@]}"} "$@" >"$log" 2>&1; then
    grep -E "error:|warning:|failed|FAILED" "$log" | tail -40 >&2 || true
    if grep -qi "resolve package" "$log"; then
      echo "MaclovingKit (https://github.com/maclovingapp-org/MaclovingKit) is private. Give git access to it" >&2
      echo "(for example: gh auth switch to an account that can read it, then gh auth setup-git), or build" >&2
      echo "once in another checkout of MacAuth that can, and this script will reuse its packages." >&2
    fi
    die "xcodebuild $* failed (full log: $log)"
  fi
  grep -E "warning:" "$log" | grep -v "appintentsmetadataprocessor" | sort -u | tail -20 || true
  grep -E "Executed|Test Suite .* (passed|failed)|\*\* .* \*\*" "$log" | tail -8 || true
}

stop_running() {
  if pgrep -f "$EXECUTABLE" >/dev/null 2>&1; then
    step "Stopping the running MacAuth"
    osascript -e 'tell application id "com.macloving.macauth" to quit' >/dev/null 2>&1 || true
    for _ in {1..20}; do pgrep -f "$EXECUTABLE" >/dev/null 2>&1 || break; sleep 0.25; done
    pkill -f "$EXECUTABLE" >/dev/null 2>&1 || true
  fi
}

if [[ $TEST -eq 1 ]]; then
  step "Core package tests (swift test)"
  swift test --package-path "$ROOT/Packages/MacAuthCore" 2>&1 | tail -5
  if [[ $UNIT_ONLY -eq 1 ]]; then
    step "Xcode unit tests (MacAuthTests)"
    run_xcodebuild test test -only-testing:MacAuthTests
  else
    step "Xcode unit and UI tests"
    run_xcodebuild test test
  fi
  exit 0
fi

step "Building $SCHEME ($CONFIGURATION)"
run_xcodebuild build build

BUILT_APP="$DERIVED/Build/Products/$CONFIGURATION/MacAuth.app"
[[ -d "$BUILT_APP" ]] || die "Build succeeded but $BUILT_APP is missing."

# Only replace the running copy once there's a new build to replace it with.
stop_running

step "Staging $APP"
mkdir -p "$DIST"
rm -rf "$APP"
# ditto preserves the bundle structure, symlinks, and code signature.
ditto "$BUILT_APP" "$APP"
codesign --verify --deep --strict "$APP" || die "Code signature verification failed for $APP"
SIGNATURE="$(codesign -dv "$APP" 2>&1 | grep -E '^(Authority|Signature|TeamIdentifier)=' | head -3 | tr '\n' ' ')"
echo "Signature: ${SIGNATURE:-unknown} (local build; not Developer ID signed or notarized)"

if [[ $LAUNCH -eq 0 ]]; then
  echo "Built $APP"
  exit 0
fi

step "Launching"
/usr/bin/open -n "$APP"

if [[ $VERIFY -eq 1 ]]; then
  step "Verifying"
  for _ in {1..40}; do pgrep -f "$EXECUTABLE" >/dev/null 2>&1 && break; sleep 0.25; done
  PID="$(pgrep -f "$EXECUTABLE" | head -1 || true)"
  [[ -n "$PID" ]] || die "MacAuth did not start."
  PLIST="$APP/Contents/Info.plist"
  BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$PLIST")"
  VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST")"
  BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$PLIST")"
  EXPECTED_VERSION="$(sed -n 's/^MARKETING_VERSION *= *//p' "$ROOT/Config/Version.xcconfig")"
  EXPECTED_BUILD="$(sed -n 's/^CURRENT_PROJECT_VERSION *= *//p' "$ROOT/Config/Version.xcconfig")"
  [[ "$BUNDLE_ID" == "com.macloving.macauth" ]] || die "Unexpected bundle identifier $BUNDLE_ID"
  [[ "$VERSION" == "$EXPECTED_VERSION" && "$BUILD" == "$EXPECTED_BUILD" ]] \
    || die "Bundle version $VERSION ($BUILD) does not match Config/Version.xcconfig ($EXPECTED_VERSION ($EXPECTED_BUILD))"
  echo "MacAuth is running (pid $PID): $BUNDLE_ID $VERSION ($BUILD) at $APP"
fi

if [[ $LOGS -eq 1 ]]; then
  step "Streaming MacAuth logs (Ctrl-C to stop; dynamic values are privacy-redacted)"
  exec /usr/bin/log stream --style compact --level info --predicate 'subsystem == "com.macloving.macauth"'
fi
