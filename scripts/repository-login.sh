#!/usr/bin/env bash
# The logic of p6m-actions/python-uv-repository-login: write http-basic credentials for one or more
# Python package repositories to ~/.netrc, where uv (and pip) read them.
#
# Inputs arrive as environment variables, never interpolated into the script, so a credential
# containing a quote or `$(...)` is data, not code:
#
#   INPUT_CREDENTIALS   one `registry=user:password` mapping per line
#
# Nothing here prints a username or a password: the only lines written to stdout name the registry
# and its hostname. The credentials reach ~/.netrc through shell builtins (echo, read), never as an
# argument to another program. The specification is docs/design/login.md.
set -eo pipefail

credentials="${INPUT_CREDENTIALS:-}"

# Backup existing .netrc if it exists
if [ -f ~/.netrc ]; then
  cp ~/.netrc ~/.netrc.backup
  echo "Existing .netrc backed up to ~/.netrc.backup"
fi

# Ensure .netrc exists and has correct permissions
touch ~/.netrc || { echo "Error: Failed to create .netrc file"; exit 1; }
chmod 600 ~/.netrc || { echo "Error: Failed to set .netrc permissions"; exit 1; }

# Validate credentials input
if [ -z "$credentials" ]; then
  echo "Error: No credentials provided"
  exit 1
fi

# Configure authentication credentials
echo "$credentials" | while IFS='=' read -r registry auth; do
  # Skip empty lines
  if [ -z "$registry" ] || [ -z "$auth" ]; then
    continue
  fi

  # Parse username and password
  IFS=':' read -r username password <<< "$auth"
  if [ -z "$username" ] || [ -z "$password" ]; then
    echo "Warning: Invalid credentials format for $registry (expected format: registry=user:password)"
    continue
  fi

  # Simple hostname mapping for common registries
  case "$registry" in
    "pypi")
      hostname="upload.pypi.org"
      ;;
    "testpypi")
      hostname="test.pypi.org"
      ;;
    *)
      # Use registry name directly as hostname
      hostname="$registry"
      ;;
  esac

  # Add credentials to .netrc
  echo "machine $hostname login $username password $password" >> ~/.netrc
  if [ $? -eq 0 ]; then
    echo "✓ Credentials configured for $registry ($hostname)"
  else
    echo "Error: Failed to write credentials for $registry"
    exit 1
  fi
done

echo "Authentication setup completed successfully"
