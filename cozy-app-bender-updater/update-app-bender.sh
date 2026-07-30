#!/bin/bash

# Bender personal API token, available from https://bender.cozycloud.cc/
# -> Profile -> "Personal API token".
# Either hardcode it below, or pass it via the BENDER_TOKEN environment
# variable (which takes precedence): export BENDER_TOKEN="xxxx"
HARDCODED_TOKEN=""
TOKEN="${BENDER_TOKEN:-$HARDCODED_TOKEN}"
INSTANCE_LIST=$1
ENV=$2
SLUG=$3
# 4th argument is either a full source URL (anything with a "<scheme>://",
# e.g. "registry://drive/stable" or "git://git.example.org/app.git#build")
# or the GitHub shorthand "org/repo_name", from which the source is built.
SOURCE_OR_REPO=$4

usage() {
  echo "Usage: $0 <instance>[,<instance>...] <env> <slug> <source> [force]"
  echo "   or: $0 <instance>[,<instance>...] <env> <slug> <org/repo_name> [branch] [force]"
  echo
  echo "  <source>         a full source URL, used as-is. Examples:"
  echo "                     registry://drive/stable"
  echo "                     git://github.com/cozy/cozy-home.git#build"
  echo "                     git://git.example.org/some/app.git#main"
  echo "  <org/repo_name>  GitHub shorthand, expanded to"
  echo "                   git://github.com/<org/repo_name>.git#<branch>"
  echo "  [branch]         only with the shorthand form (default: build)"
  echo "  [force]          true or false (default: true)"
  echo
  echo "Environment:"
  echo "  BENDER_TOKEN     API token (takes precedence over HARDCODED_TOKEN)"
  echo
  echo "Examples:"
  echo "  $0 inst1.mycozy.cloud,inst2.mycozy.cloud prod drive registry://drive/stable"
  echo "  $0 inst1.mycozy.cloud,inst2.mycozy.cloud prod home cozy/cozy-home build false"
}

if [[ -z "$TOKEN" ]]; then
  echo "Error: no token provided."
  echo "Get your token from https://bender.cozycloud.cc/ -> Profile -> Personal API token"
  echo "Then run: export BENDER_TOKEN=\"<your-token>\" (or set HARDCODED_TOKEN in this script)"
  exit 1
fi

if [[ -z "$INSTANCE_LIST" || -z "$ENV" || -z "$SLUG" || -z "$SOURCE_OR_REPO" ]]; then
  usage
  exit 1
fi

if [[ "$SOURCE_OR_REPO" == *"://"* ]]; then
  # Full source form: no branch argument, so force moves up one position.
  if [[ ! "$SOURCE_OR_REPO" =~ ^[a-zA-Z][a-zA-Z0-9+.-]*://.+ ]]; then
    echo "Error: malformed source \"$SOURCE_OR_REPO\" (expected \"<scheme>://<rest>\")"
    exit 1
  fi
  SOURCE="$SOURCE_OR_REPO"
  FORCE=${5:-"true"}
  if [[ -n "${6:-}" ]]; then
    echo "Error: too many arguments. With a full source there is no [branch]:"
    echo "       $0 <instance>[,<instance>...] <env> <slug> <source> [force]"
    exit 1
  fi
else
  # GitHub shorthand form.
  if [[ "$SOURCE_OR_REPO" != */* ]]; then
    echo "Error: repo_name must include the organization, e.g. \"cozy/cozy-home\" or \"linagora/twake-drive\" (got \"$SOURCE_OR_REPO\")"
    echo "       For a source on another host or a registry, pass a full URL, e.g. \"registry://drive/stable\"."
    exit 1
  fi
  BRANCH=${5:-"build"}
  FORCE=${6:-"true"}
  SOURCE="git://github.com/${SOURCE_OR_REPO}.git#${BRANCH}"
fi

if [[ "$FORCE" != "true" && "$FORCE" != "false" ]]; then
  echo "Error: force must be \"true\" or \"false\" (got \"$FORCE\")"
  exit 1
fi

IFS=',' read -ra INSTANCES <<< "$INSTANCE_LIST"

# Instances are handled one after another, on purpose: parallelising was
# implemented, measured, and removed because it gains nothing. Bender serialises
# requests server-side, so two calls in flight cost as much as two in a row,
# even on distinct instances -- and concurrent writes to one instance are much
# slower. See "Why this is sequential" in README.md for the figures.

echo "Source: ${SOURCE}"

API="https://bender.cozycloud.cc/instances/${ENV}"
AUTH=(-H "Authorization: Bearer ${TOKEN}"
      -H "Accept: application/json"
      -H "Content-Type: application/json")

# The API has two distinct endpoints, and using the wrong one fails:
#   POST .../apps          installs an app that is not there yet. On an app
#                          already present: "Application with same slug
#                          already exists".
#   PUT  .../apps/<slug>   updates an already installed app. On a missing app:
#                          "Application is not installed" (reported as
#                          "Bad response from instance: 404" in async mode).
# Which one to use is never specified by the caller: the installed apps are
# listed first to choose. That listing can lag behind reality though, so a call
# contradicted by the API is retried once against the other endpoint.
#
# "synchronous=true" makes the API wait for the operation to finish, so the
# reported result is the real outcome. Without it the call only queues the job:
# it answers {"ok":true,"state":"installing"} straight away, the app appears on
# the instance minutes later, and a later failure goes unnoticed.

# Runs one API call. Echoes the response body; returns non-zero on failure,
# including the HTTP 200 + {"ok":false} case that --fail-with-body cannot catch
# (e.g. {"data":"Application manifest is not reachable","ok":false}).
call_api() {  # call_api install|update
  local response
  if [[ "$1" == "update" ]]; then
    response=$(curl -sS --fail-with-body -X PUT \
      "${API}/${INSTANCE}/apps/${SLUG}?synchronous=true" \
      -d "{\"force\":${FORCE},\"source\":\"${SOURCE}\"}" "${AUTH[@]}" 2>&1)
  else
    # This endpoint takes no "force".
    response=$(curl -sS --fail-with-body -X POST \
      "${API}/${INSTANCE}/apps?synchronous=true" \
      -d "{\"slug\":\"${SLUG}\",\"source\":\"${SOURCE}\"}" "${AUTH[@]}" 2>&1)
  fi
  local status=$?
  printf '%s' "$response"
  ((status)) && return "$status"
  [[ "$response" == *'"ok":false'* ]] && return 1
  return 0
}

# Deploys the app on $INSTANCE. Returns non-zero if that instance failed.
deploy_instance() {
  local action response

  # stderr is captured too, so curl's own message stays with the error report.
  local installed
  if ! installed=$(curl -sS --fail-with-body -X GET "${API}/${INSTANCE}/apps" \
                     "${AUTH[@]}" 2>&1); then
    echo "--- ${SLUG} on ${INSTANCE}: cannot list installed apps ---"
    echo "$installed"
    return 1
  fi

  # Compact JSON, hence the plain grep on "slug":"<slug>".
  if grep -q "\"slug\":\"${SLUG}\"" <<< "$installed"; then
    action=update
  else
    action=install
  fi

  while :; do
    [[ "$action" == update ]] && echo "--- Updating ${SLUG} on ${INSTANCE} ---" \
                              || echo "--- Installing ${SLUG} on ${INSTANCE} ---"
    if response=$(call_api "$action"); then
      # Keep the output readable: the successful body is the whole manifest.
      local state version
      state=$(grep -o '"state":"[^"]*"' <<< "$response" | head -1 | cut -d'"' -f4)
      # The app version is the last "version" field; earlier ones belong to
      # nested objects such as "terms".
      version=$(grep -o '"version":"[^"]*"' <<< "$response" | tail -1 | cut -d'"' -f4)
      echo "    ok (state=${state:-?} version=${version:-?})"
      return 0
    fi

    # The listing was out of date: switch endpoint and try once more.
    if [[ "$action" == update && ( "$response" == *"not installed"* \
          || "$response" == *"Bad response from instance: 404"* ) ]]; then
      echo "    not installed after all, switching to install"
      action=install
      continue
    fi
    if [[ "$action" == install && "$response" == *"already exists"* ]]; then
      echo "    already installed after all, switching to update"
      action=update
      continue
    fi

    echo "$response"
    return 1
  done
}

FAILED=()

for INSTANCE in "${INSTANCES[@]}"; do
  deploy_instance || FAILED+=("$INSTANCE")
  echo
done

if ((${#FAILED[@]})); then
  echo "Failed instances: ${FAILED[*]}"
  exit 1
fi