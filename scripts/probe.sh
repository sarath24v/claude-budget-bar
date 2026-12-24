#!/bin/bash
# Checks that your Claude Code login can read the usage endpoint. Prints only the spend fields, never the token.
raw=$(security find-generic-password -s "Claude Code-credentials" -w) || { echo "No Claude Code login found in the Keychain."; exit 1; }
token=$(echo "$raw" | /usr/bin/jq -r '.claudeAiOauth.accessToken // empty')
[ -n "$token" ] || { echo "Keychain item has no access token."; exit 1; }
curl -sS -w '\nHTTP %{http_code}\n' https://api.anthropic.com/api/oauth/usage \
  -H "Authorization: Bearer $token" \
  -H "anthropic-beta: oauth-2025-04-20" | /usr/bin/jq -r 'if type=="object" then (.spend // "no spend field") else . end' 2>/dev/null
