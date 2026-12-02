#!/bin/bash
# Sourced by the local Android build scripts; defines sidescreen_assemble_debug.
# Run it from AndroidClient/ in place of `./gradlew assembleDebug`.
#
# When this Mac holds the fork's release key (scripts/setup_android_release_key.sh),
# the debug APK is signed with it, like the published releases. A tablet then takes
# release APKs and local builds as in-place updates, in either order, without an
# uninstall that would lose its settings and pairing.
#
# - No ~/.android/sidescreen-release.jks and no SIDESCREEN_KEYSTORE_PATH (fresh
#   checkout, other machines): builds with the debug key and says so. Such an APK
#   can't update a tablet that runs a release, and the reverse.
# - The key exists but its password can't be read (locked keychain) or the keystore
#   is unreadable: fails instead of silently falling back to the debug key.
#
# Credentials are exported only inside the subshell that runs Gradle, and tracing
# (`bash -x`) is turned off there so the password never reaches a trace.
#
#   source "$ROOT_DIR/scripts/android_signing_env.sh"
#   sidescreen_assemble_debug -q
sidescreen_assemble_debug() (
    case $- in
        *x*) { set +x; } 2>/dev/null ;;
    esac

    keystore="${SIDESCREEN_KEYSTORE_PATH:-$HOME/.android/sidescreen-release.jks}"
    keystore_dir="${keystore%/*}"
    # Allow debug fallback only under a searchable home. If .android exists,
    # it must resolve to a searchable directory.
    if [ -z "${SIDESCREEN_KEYSTORE_PATH:-}" ] && [ -d "$HOME" ] && [ -x "$HOME" ] &&
        [ ! -e "$keystore" ] && [ ! -L "$keystore" ] &&
        { { [ -d "$keystore_dir" ] && [ -x "$keystore_dir" ]; } ||
          { [ ! -e "$keystore_dir" ] && [ ! -L "$keystore_dir" ]; }; }; then
        printf '%s\n' "  Fork release keystore absent: this build uses the Android debug key" \
            "  and can't update a tablet that runs a release build (scripts/setup_android_release_key.sh)." >&2
    else
        if [ ! -f "$keystore" ] || [ ! -r "$keystore" ]; then
            printf '%s\n' "Fork release keystore is unreadable: $keystore" >&2
            exit 1
        fi

        password="${SIDESCREEN_KEYSTORE_PASSWORD:-}"
        if [ -z "$password" ]; then
            password="$(security find-generic-password -a sidescreen \
                -s 'SideScreen Android release key' -w \
                "$HOME/Library/Keychains/login.keychain-db" 2>/dev/null)" || password=
        fi
        if [ -z "$password" ]; then
            printf '%s\n' "Release signing password unavailable. Unlock the login keychain or set SIDESCREEN_KEYSTORE_PASSWORD." >&2
            exit 1
        fi

        export SIDESCREEN_KEYSTORE_PATH="$keystore"
        export SIDESCREEN_KEYSTORE_PASSWORD="$password"
        printf '%s\n' "  Signing with the fork release key ($keystore)" >&2
    fi

    exec ./gradlew assembleDebug "$@"
)
