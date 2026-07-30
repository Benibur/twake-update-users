#!/bin/bash

# Bender personal API token, available from https://bender.cozycloud.cc/
# -> Profile -> "Personal API token".
# Either hardcode it below, or pass it via the BENDER_TOKEN environment
# variable (which takes precedence): export BENDER_TOKEN="xxxx"
HARDCODED_TOKEN=""
TOKEN="${BENDER_TOKEN:-$HARDCODED_TOKEN}"

# Updates a single feature flag on one or more instances ("domain" in the
# Bender doc) via:
#   PUT https://bender.cozycloud.cc/instances/{env}/{domain}/features
#
# Request body sent (one flag per call; source is fixed to "instance",
# context is optional). Per the API doc, "value" is a STRING holding the
# flag value as JSON (e.g. "true"); set it to null to delete the flag:
#   {"name":"<flag>","source":"instance","value":"<value>"}
#   {"name":"<flag>","source":"instance","value":"<value>","context":"<ctx>"}
#
# See: https://bender.cozycloud.cc/api/doc/#/Instances/put_instances__env___domain__features

INSTANCE_LIST=$1
ENV=$2
FLAG=$3
VALUE=$4
CONTEXT=$5          # optional
SOURCE="instance"

if [[ -z "$TOKEN" ]]; then
  echo "Error: no token provided."
  echo "Get your token from https://bender.cozycloud.cc/ -> Profile -> Personal API token"
  echo "Then run: export BENDER_TOKEN=\"<your-token>\" (or set HARDCODED_TOKEN in this script)"
  exit 1
fi

if [[ -z "$INSTANCE_LIST" || -z "$ENV" || -z "$FLAG" || -z "$VALUE" ]]; then
  echo "Usage: $0 <instance>[,<instance>...] <env> <flag> <value> [context]"
  echo "Example: $0 inst1.example.com,inst2.example.com prod drive.scribe.enabled true"
  echo
  echo "  <value> is the flag value as JSON text, sent in the \"value\" string"
  echo "  field (e.g. true, false, 42, \"some string\"). Pass null to delete."
  exit 1
fi

# The API "value" field is a STRING containing the flag value as JSON. We put
# the raw VALUE argument into that string, escaping backslashes and quotes.
ESCAPED=${VALUE//\\/\\\\}
ESCAPED=${ESCAPED//\"/\\\"}
JSON_VALUE="\"${ESCAPED}\""

# Build the request body, adding "context" only when provided.
if [[ -n "$CONTEXT" ]]; then
  BODY="{\"name\":\"${FLAG}\",\"source\":\"${SOURCE}\",\"value\":${JSON_VALUE},\"context\":\"${CONTEXT}\"}"
else
  BODY="{\"name\":\"${FLAG}\",\"source\":\"${SOURCE}\",\"value\":${JSON_VALUE}}"
fi

IFS=',' read -ra INSTANCES <<< "$INSTANCE_LIST"
FAILED=()

for INSTANCE in "${INSTANCES[@]}"; do
  echo "--- Setting ${FLAG}=${JSON_VALUE} on ${INSTANCE} ---"
  if ! curl -sS --fail-with-body -X PUT "https://bender.cozycloud.cc/instances/${ENV}/${INSTANCE}/features" \
    -H "Authorization: Bearer ${TOKEN}" \
    -H "Accept: application/json" \
    -H "Content-Type: application/json" \
    -d "${BODY}"; then
    FAILED+=("$INSTANCE")
  fi
  echo
done

if ((${#FAILED[@]})); then
  echo "Failed instances: ${FAILED[*]}"
  exit 1
fi
