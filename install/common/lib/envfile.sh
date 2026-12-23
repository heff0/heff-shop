#!/usr/bin/env bash
# Parse KEY=VALUE env files without executing values.
# Unquoted DUMP_ONCALENDAR=*-*-* 03:15:00 must not run 03:15:00 as a command.

# Strip one layer of matching single or double quotes.
unquote_env_value() {
  local value=$1
  if [[ ${#value} -ge 2 ]]; then
    if [[ "$value" == \"*\" ]]; then
      value="${value#\"}"
      value="${value%\"}"
    elif [[ "$value" == \'*\' ]]; then
      value="${value#\'}"
      value="${value%\'}"
    fi
  fi
  printf '%s' "$value"
}

# Print the last assignment of KEY, unquoted. Missing file or key prints nothing.
env_file_get() {
  local file=$1 key=$2 line value="" found=0
  [[ -f "$file" ]] || return 0
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%$'\r'}"
    [[ "$line" =~ ^[[:space:]]*# ]] && continue
    [[ "$line" =~ ^[[:space:]]*$ ]] && continue
    if [[ "$line" =~ ^[[:space:]]*(export[[:space:]]+)?${key}=(.*)$ ]]; then
      value="${BASH_REMATCH[2]}"
      found=1
    fi
  done <"$file"
  if [[ "$found" -eq 1 ]]; then
    unquote_env_value "$value"
  fi
}

# Load KEY=VALUE pairs into the current shell. Does not eval or source.
load_env_file() {
  local file=$1 line key value
  [[ -f "$file" ]] || return 0
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%$'\r'}"
    [[ "$line" =~ ^[[:space:]]*# ]] && continue
    [[ "$line" =~ ^[[:space:]]*$ ]] && continue
    if [[ "$line" =~ ^[[:space:]]*(export[[:space:]]+)?([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]]; then
      key="${BASH_REMATCH[2]}"
      value="$(unquote_env_value "${BASH_REMATCH[3]}")"
      printf -v "$key" '%s' "$value"
      # shellcheck disable=SC2163
      export "$key"
    fi
  done <"$file"
}

# Dump destination and schedule. backups.env wins over .env.production.
load_dump_env() {
  local env_file=${1:-} backup_env=${2:-}
  if [[ -n "$env_file" && -f "$env_file" ]]; then
    load_env_file "$env_file"
  fi
  if [[ -n "$backup_env" && -f "$backup_env" ]]; then
    load_env_file "$backup_env"
  fi
}
