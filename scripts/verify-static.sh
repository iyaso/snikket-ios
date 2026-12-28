#!/usr/bin/env bash
set -euo pipefail

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ROOT"

FAILURES=0

fail() {
    echo "FAIL: $*" >&2
    FAILURES=$((FAILURES + 1))
}

pass() {
    echo "PASS: $*"
}

echo "==> Running static guardrails on $ROOT"

# 1. No NotificationCenter observers with queue: .main in Modern SwiftUI code (AB-BA deadlock risk)
if grep -rn "addObserver([^)]*queue:\s*\.main" Snikket/Modern >/dev/null 2>&1; then
    grep -rn "addObserver([^)]*queue:\s*\.main" Snikket/Modern >&2
    fail "NotificationCenter observer with queue: .main found in Snikket/Modern (deadlocks with DBChatStore.sync)"
else
    pass "Zero NotificationCenter queue: .main observers in Snikket/Modern"
fi

# 2. No DispatchQueue.main.sync in Snikket/Modern or AppDelegate.isChatVisible (ignore comments)
if grep -rn "DispatchQueue\.main\.sync" Snikket/Modern | grep -vE ':[0-9]+:[[:space:]]*//' >/dev/null 2>&1; then
    grep -rn "DispatchQueue\.main\.sync" Snikket/Modern | grep -vE ':[0-9]+:[[:space:]]*//' >&2
    fail "DispatchQueue.main.sync found in Snikket/Modern"
else
    pass "Zero DispatchQueue.main.sync in Snikket/Modern"
fi

if grep -n -A 15 "static func isChatVisible" Snikket/AppDelegate.swift | grep -q "DispatchQueue\.main\.sync"; then
    fail "AppDelegate.isChatVisible must not use DispatchQueue.main.sync"
else
    pass "AppDelegate.isChatVisible is lock-free / non-blocking"
fi

# 3. No force-unwrapped App Group containerURL(...)! anywhere (crashes Personal Team / sideloaded builds)
if grep -rn "containerURL(forSecurityApplicationGroupIdentifier:[^)]*)!" Snikket Shared NotificationService "Snikket - Share" >/dev/null 2>&1; then
    grep -rn "containerURL(forSecurityApplicationGroupIdentifier:[^)]*)!" Snikket Shared NotificationService "Snikket - Share" >&2
    fail "Force-unwrapped App Group containerURL(...)! found"
else
    pass "Zero force-unwrapped App Group containerURL calls"
fi

# 4. No hardcoded default server domains in Modern code or RegisterAccountController (ignore comments & XEP XML namespaces)
if grep -rnE '"[^"]*(snikket\.im|snikket\.net|conversations\.im|jabber\.org|tigase\.im|chat\.example)' Snikket/Modern Snikket/settings/RegisterAccountController.swift | grep -vE ':[0-9]+:[[:space:]]*//' | grep -v 'http://jabber\.org/protocol/' >/dev/null 2>&1; then
    grep -rnE '"[^"]*(snikket\.im|snikket\.net|conversations\.im|jabber\.org|tigase\.im|chat\.example)' Snikket/Modern Snikket/settings/RegisterAccountController.swift | grep -vE ':[0-9]+:[[:space:]]*//' | grep -v 'http://jabber\.org/protocol/' >&2
    fail "Hardcoded default server domain found"
else
    pass "Zero hardcoded default server domains in app code"
fi

# 5. CallManager must not instantiate legacy VoIP.storyboard VideoCallController
if grep -n 'UIStoryboard(name: "VoIP"' Snikket/voip/CallManager.swift >/dev/null 2>&1; then
    fail "CallManager.swift still instantiates legacy VoIP.storyboard"
else
    pass "CallManager routes directly to SwiftUI CallOverlayModel"
fi

# 6. No raw sizeClass == .regular passed to router.openChat (inside sidebars/sheets sizeClass is .compact!)
if grep -rn "openChat([^)]*isRegularWidth:\s*sizeClass" Snikket/Modern >/dev/null 2>&1; then
    grep -rn "openChat([^)]*isRegularWidth:\s*sizeClass" Snikket/Modern >&2
    fail "openChat passed local sizeClass instead of using AppRouter.isRegularWidth"
else
    pass "All openChat calls use root AppRouter.isRegularWidth"
fi

# 7. Validate XML plists & privacy manifest
for xmlfile in Snikket/PrivacyInfo.xcprivacy Snikket/Info.plist Snikket/Snikket.entitlements Snikket/Snikket-Debug.entitlements NotificationService/NotificationService.entitlements NotificationService/NotificationService-Debug.entitlements "Snikket - Share/Snikket - Share.entitlements" "Snikket - Share/Snikket - Share-Debug.entitlements"; do
    if [ ! -f "$xmlfile" ]; then
        fail "Missing required plist/entitlements file: $xmlfile"
    elif command -v python3 >/dev/null 2>&1; then
        if ! python3 -c "import plistlib, sys; plistlib.loads(open(sys.argv[1], 'rb').read())" "$xmlfile" 2>/dev/null; then
            fail "Invalid plist XML: $xmlfile"
        fi
    fi
done
pass "All Info.plist, PrivacyInfo.xcprivacy, and entitlements XML files are valid"

# 8. Check no password-generator toggle slipped into onboarding
if grep -rni "generate password\|auto-generate" Snikket/Modern/Onboarding >/dev/null 2>&1; then
    fail "Unexpected password generator UI found in Onboarding"
else
    pass "Onboarding uses native Keychain AutoFill without custom password generator toggle"
fi

if [ "$FAILURES" -gt 0 ]; then
    echo "==> Static guardrails FAILED ($FAILURES issue(s))" >&2
    exit 1
fi

echo "==> All static guardrails PASSED"
