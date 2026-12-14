# Sourced (not run) by every script that codesigns with the Fast Tab dev identity.
#
# Why: the dev identity lives in a dedicated keychain whose password is a random string in
# ~/.config/fasttab-signing.kcpw (ssh sessions can't unlock the login keychain). An unlock done
# over ssh does not carry into the desktop session, so a desktop build that signs without
# unlocking makes macOS ask for a password nobody knows, once per codesign call (2026-12-14).
#
# No-op on a Mac without the keychain (the Pro) or without the password file.
unlock_signing_keychain() {
  local kc="${HOME}/Library/Keychains/fasttab-signing.keychain-db"
  local pw="${HOME}/.config/fasttab-signing.kcpw"
  [[ -f "${kc}" && -f "${pw}" ]] || return 0
  if security unlock-keychain -p "$(cat "${pw}")" "${kc}" 2>/dev/null; then
    echo "==> fasttab-signing keychain unlocked"
  else
    echo "warning: could not unlock fasttab-signing keychain; codesign may prompt" >&2
  fi
}

# The pinned cert hash. Never the bare team id: two certs share SELAV8N2B9 on the Air.
pinned_signing_identity() {
  cat "${HOME}/.config/fasttab-signing.identity" 2>/dev/null || true
}
