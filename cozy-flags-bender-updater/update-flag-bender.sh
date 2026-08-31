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
# context is optional) :
#   {"name":"<flag>","source":"instance","value":<value>}
#   {"name":"<flag>","source":"instance","value":<value>,"context":"<ctx>"}
#
# « value » porte la valeur du flag en JSON, insérée TELLE QUELLE : `true`
# pose un booléen, `42` un nombre, `["a","b"]` un tableau, `{"k":1}` un objet,
# `"abc"` une chaîne, et `null` supprime le flag. Le type est donc préservé
# jusqu'à l'instance (la doc Swagger annonce une chaîne, mais l'API accepte et
# stocke bien le JSON brut — vérifié sur une instance de test).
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
  echo "  <value> est la valeur du flag en JSON, envoyée telle quelle :"
  echo "    true / false            booléen"
  echo "    42                      nombre"
  echo "    '\"du texte\"'            chaîne (guillemets JSON obligatoires)"
  echo "    '[\"mail\",\"calendar\"]'   tableau"
  echo "    '{\"max\":-1}'            objet"
  echo "    null                    supprime le flag"
  exit 1
fi

command -v python3 >/dev/null || { echo "Error: python3 is required." >&2; exit 1; }

# On insère VALUE tel quel dans le corps de la requête pour préserver son type.
# python3 valide le JSON et assemble le corps ; « context » n'est ajouté que
# lorsqu'il est fourni.
BODY=$(python3 - "$FLAG" "$VALUE" "$CONTEXT" "$SOURCE" <<'PY'
import json, sys

flag, value, context, source = sys.argv[1:5]

try:
    parsed = json.loads(value)
except ValueError as exc:
    sys.exit(
        f"Error: la valeur du flag '{flag}' n'est pas du JSON valide : {value!r}\n"
        f"  ({exc})\n"
        "  Booléens, nombres, tableaux et objets s'écrivent tels quels ; une\n"
        "  chaîne doit porter ses guillemets JSON, p. ex. '\"du texte\"'."
    )

body = {"name": flag, "source": source, "value": parsed}
if context:
    body["context"] = context
print(json.dumps(body))
PY
) || exit 1

IFS=',' read -ra INSTANCES <<< "$INSTANCE_LIST"
FAILED=()

for INSTANCE in "${INSTANCES[@]}"; do
  echo "--- Setting ${FLAG}=${VALUE} on ${INSTANCE} ---"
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
