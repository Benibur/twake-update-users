#!/bin/bash
#
# Applique la configuration décrite dans Liste-instances-flags-applications.yml :
#   1. positionne les flags        (via cozy-flags-bender-updater/update-flag-bender.sh)
#   2. déploie / met à jour les apps (via cozy-app-bender-updater/update-app-bender.sh)
#
# Chaque flag et chaque app est appliqué à l'ensemble des instances listées.
# En cas d'échec, le script continue et affiche un récapitulatif à la fin.
#
# Usage : ./apply-config.sh [options]
#   -c, --config FICHIER   fichier de configuration (défaut : Liste-instances-flags-applications.yml)
#   -n, --dry-run          affiche les commandes sans les exécuter
#       --flags-only       n'applique que les flags
#       --apps-only        ne déploie que les apps
#   -h, --help             affiche cette aide

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG="${SCRIPT_DIR}/Liste-instances-flags-applications.yml"
UPDATE_FLAG="${SCRIPT_DIR}/cozy-flags-bender-updater/update-flag-bender.sh"
UPDATE_APP="${SCRIPT_DIR}/cozy-app-bender-updater/update-app-bender.sh"

DRY_RUN=false
DO_FLAGS=true
DO_APPS=true

usage() {
  cat <<'EOF'
Applique la configuration décrite dans Liste-instances-flags-applications.yml :
  1. positionne les flags          (via cozy-flags-bender-updater/update-flag-bender.sh)
  2. déploie / met à jour les apps (via cozy-app-bender-updater/update-app-bender.sh)

Chaque flag et chaque app est appliqué à l'ensemble des instances listées.
En cas d'échec, le script continue et affiche un récapitulatif à la fin.

Le token vient, par ordre de priorité, de la variable d'environnement
BENDER_TOKEN, du fichier .bender-token (non versionné), ou de la clé
bender.token du fichier de configuration.

Usage : ./apply-config.sh [options]
  -c, --config FICHIER   fichier de configuration (défaut : Liste-instances-flags-applications.yml)
  -n, --dry-run          affiche les commandes sans les exécuter
      --flags-only       n'applique que les flags
      --apps-only        ne déploie que les apps
  -h, --help             affiche cette aide
EOF
}

while (($#)); do
  case "$1" in
    -c|--config)
      [[ -n "${2:-}" ]] || { echo "Erreur : --config attend un nom de fichier." >&2; exit 1; }
      CONFIG="$2"; shift 2 ;;
    -n|--dry-run) DRY_RUN=true; shift ;;
    --flags-only) DO_APPS=false; shift ;;
    --apps-only)  DO_FLAGS=false; shift ;;
    -h|--help)    usage; exit 0 ;;
    *) echo "Option inconnue : $1" >&2; usage >&2; exit 1 ;;
  esac
done

for f in "$CONFIG" "$UPDATE_FLAG" "$UPDATE_APP"; do
  [[ -f "$f" ]] || { echo "Erreur : fichier introuvable : $f" >&2; exit 1; }
done
command -v python3 >/dev/null || { echo "Erreur : python3 est requis." >&2; exit 1; }


# --- Lecture du YAML ---------------------------------------------------------
# Le parseur ci-dessous valide la configuration et renvoie un fragment de shell
# (variables + tableaux) que l'on évalue ensuite.
PARSED=$(python3 - "$CONFIG" <<'PY'
import json, shlex, sys

try:
    import yaml
except ImportError:
    sys.exit("Erreur : le module python 'yaml' est requis (pip install pyyaml).")


class _EmptyValue:
    """Valeur absente : « mon.flag: » sans rien après.

    PyYAML ramène « mon.flag: », « mon.flag: null » et « mon.flag: ~ » au même
    None. On distingue le premier cas pour refuser une suppression accidentelle
    (un nom de flag écrit, la valeur oubliée). Faux booléen, pour qu'une section
    vide (« flags: » suivi de commentaires seuls) reste équivalente à None.
    """

    def __bool__(self):
        return False

    def __repr__(self):
        return "(valeur vide)"


EMPTY = _EmptyValue()


class ConfigLoader(yaml.SafeLoader):
    """SafeLoader qui marque les valeurs vides au lieu de les fondre dans None."""


ConfigLoader.add_constructor(
    "tag:yaml.org,2002:null",
    lambda loader, node: EMPTY if node.value == "" else None,
)


def has_empty(value):
    """Vrai si la valeur — ou l'un de ses éléments — a été laissée vide."""
    if value is EMPTY:
        return True
    if isinstance(value, dict):
        return any(has_empty(k) or has_empty(v) for k, v in value.items())
    if isinstance(value, list):
        return any(has_empty(v) for v in value)
    return False


path = sys.argv[1]
try:
    with open(path, encoding="utf-8") as fh:
        cfg = yaml.load(fh, Loader=ConfigLoader)
except yaml.YAMLError as exc:
    sys.exit(f"Erreur : YAML invalide dans {path} :\n{exc}")

if not isinstance(cfg, dict):
    sys.exit(f"Erreur : {path} doit contenir un mapping YAML (bender / instances / flags / apps).")

def fail(msg):
    sys.exit(f"Erreur dans {path} : {msg}")

# Séparateur de champs des enregistrements renvoyés au shell. On utilise
# l'unit separator (0x1f) et non une tabulation : ce n'est pas un caractère
# blanc, donc "read" préserve les champs vides au lieu de les fusionner.
SEP = "\x1f"

# -- bender -------------------------------------------------------------------
bender = cfg.get("bender") or {}
if not isinstance(bender, dict):
    fail("la section 'bender' doit être un mapping (token, env).")
token = str(bender.get("token") or "").strip()
env = str(bender.get("env") or "").strip()
context = str(bender.get("context") or "").strip()   # optionnel, pour les flags
if not env:
    fail("'bender.env' est absent ou vide (ex : prod).")
# Le token peut aussi venir de l'environnement, vérifié côté shell.

# -- instances ----------------------------------------------------------------
instances = cfg.get("instances") or []
if not isinstance(instances, list) or not instances:
    fail("'instances' doit être une liste non vide de domaines.")
clean_instances = []
for inst in instances:
    if not isinstance(inst, str) or not inst.strip():
        fail(f"instance invalide : {inst!r}")
    inst = inst.strip()
    if "," in inst:
        fail(f"instance invalide (virgule interdite) : {inst!r}")
    clean_instances.append(inst)

# -- flags --------------------------------------------------------------------
flags = cfg.get("flags") or {}
if not isinstance(flags, dict):
    fail("'flags' doit être un mapping 'nom.du.flag: valeur'.")
flag_lines = []
for name, value in flags.items():
    name = str(name).strip()
    if not name:
        fail("nom de flag vide.")
    # Une valeur laissée vide vaut null en YAML, donc supprimerait le flag sans
    # que ce soit demandé. On exige que la suppression soit écrite noir sur blanc.
    if value is EMPTY:
        fail(f"valeur vide pour le flag '{name}'.\n"
             f"  Pour SUPPRIMER le flag de l'instance, l'écrire explicitement :\n"
             f"      {name}: null\n"
             f"  Pour poser une chaîne vide :\n"
             f'      {name}: ""')
    if has_empty(value):
        fail(f"valeur incomplète pour le flag '{name}' : {value!r}.\n"
             f"  Un élément a été laissé vide ; le compléter, ou écrire null "
             f"pour un null JSON.")
    # La valeur YAML est convertie en JSON et transmise telle quelle : une liste
    # YAML devient un tableau JSON, un mapping un objet, et le flag garde donc
    # son type sur l'instance. null supprime le flag (cf. update-flag-bender.sh).
    try:
        encoded = json.dumps(value)
    except TypeError:
        fail(f"valeur non convertible en JSON pour le flag '{name}' : {value!r}. "
             f"Les dates YAML non quotées en font partie : entourer la valeur de "
             f"guillemets pour en faire une chaîne.")
    flag_lines.append(f"{name}{SEP}{encoded}")

# -- apps ---------------------------------------------------------------------
apps = cfg.get("apps") or []
if not isinstance(apps, list):
    fail("'apps' doit être une liste.")
app_lines = []
for app in apps:
    if not isinstance(app, dict):
        fail(f"entrée d'app invalide : {app!r} (attendu : slug + repo/branch ou source).")
    slug = str(app.get("slug") or "").strip()
    source = str(app.get("source") or "").strip()
    repo = str(app.get("repo") or "").strip()
    branch = str(app.get("branch") or "").strip()
    force = app.get("force", True)
    if not slug:
        fail(f"'slug' manquant pour l'app {app!r}.")
    if not isinstance(force, bool):
        fail(f"'force' doit valoir true ou false pour l'app '{slug}', reçu : {force!r}.")

    # Deux formes possibles : 'source' complète, ou raccourci 'repo' (+ 'branch').
    if source and repo:
        fail(f"l'app '{slug}' définit à la fois 'source' et 'repo' : "
             f"choisir l'un ou l'autre.")
    if not source and not repo:
        fail(f"l'app '{slug}' doit définir soit 'source' (URL complète), "
             f"soit 'repo' (raccourci organisation/dépôt GitHub).")

    if source:
        if branch:
            fail(f"'branch' est inutilisable avec 'source' pour l'app '{slug}' : "
                 f"indiquer la branche dans la source elle-même "
                 f"(ex : git://…/app.git#{branch}).")
        if "://" not in source:
            fail(f"'source' doit être une URL complète pour l'app '{slug}' "
                 f"(ex : registry://drive/stable), reçu : {source!r}. "
                 f"Pour un dépôt GitHub, utiliser plutôt 'repo'.")
        app_lines.append(
            f"{slug}{SEP}source{SEP}{source}{SEP}{SEP}{'true' if force else 'false'}")
    else:
        if "/" not in repo:
            fail(f"'repo' doit inclure l'organisation pour l'app '{slug}' "
                 f"(ex : cozy/cozy-home), reçu : {repo!r}. "
                 f"Pour une autre forge ou un registry, utiliser 'source'.")
        app_lines.append(
            f"{slug}{SEP}repo{SEP}{repo}{SEP}{branch or 'build'}"
            f"{SEP}{'true' if force else 'false'}")

def emit_array(name, items):
    print(f"{name}=({' '.join(shlex.quote(i) for i in items)})")

print(f"CFG_TOKEN={shlex.quote(token)}")
print(f"CFG_ENV={shlex.quote(env)}")
print(f"CFG_CONTEXT={shlex.quote(context)}")
print(f"CFG_INSTANCES={shlex.quote(','.join(clean_instances))}")
print(f"CFG_INSTANCE_COUNT={len(clean_instances)}")
emit_array("CFG_FLAGS", flag_lines)
emit_array("CFG_APPS", app_lines)
PY
) || { echo "$PARSED" >&2; exit 1; }

eval "$PARSED"

# Le token n'est pas versionné : il vit dans .bender-token, à côté du script.
# Première ligne non vide qui ne commence pas par « # ».
TOKEN_FILE="${SCRIPT_DIR}/.bender-token"
FILE_TOKEN=""
if [[ -f "$TOKEN_FILE" ]]; then
  FILE_TOKEN=$(grep -v -e '^[[:space:]]*#' -e '^[[:space:]]*$' "$TOKEN_FILE" \
               | head -1 | tr -d '[:space:]')
fi

# Priorité : variable d'environnement, puis fichier, puis clé du YAML.
TOKEN="${BENDER_TOKEN:-${FILE_TOKEN:-$CFG_TOKEN}}"
if [[ -z "$TOKEN" ]]; then
  echo "Erreur : aucun token Bender." >&2
  echo "  Créez ${TOKEN_FILE} :" >&2
  echo "      cp ${SCRIPT_DIR}/.bender-token.example ${TOKEN_FILE}" >&2
  echo "  puis collez-y le token (https://bender.cozycloud.cc/ -> Profile ->" >&2
  echo "  \"Personal API token\"). Sinon, exportez BENDER_TOKEN." >&2
  exit 1
fi
# Ré-exporté pour que les deux sous-scripts l'utilisent.
export BENDER_TOKEN="$TOKEN"


# --- Exécution ---------------------------------------------------------------
FAILED=()

run() {  # run <libellé> <commande...>
  local label=$1; shift
  if $DRY_RUN; then
    printf '  [dry-run] %s\n' "$*"
    return 0
  fi
  if ! "$@"; then
    FAILED+=("$label")
  fi
}

echo "Configuration : ${CONFIG}"
echo "Environnement : ${CFG_ENV}    Instances : ${CFG_INSTANCE_COUNT}"
$DRY_RUN && echo "Mode          : DRY-RUN (aucune modification)"
echo

if $DO_FLAGS && ((${#CFG_FLAGS[@]})); then
  echo "===== Flags (${#CFG_FLAGS[@]}) ====="
  for entry in "${CFG_FLAGS[@]}"; do
    IFS=$'\x1f' read -r name value <<< "$entry"
    echo ">>> ${name} = ${value}"
    if [[ -n "$CFG_CONTEXT" ]]; then
      run "flag ${name}" bash "$UPDATE_FLAG" "$CFG_INSTANCES" "$CFG_ENV" "$name" "$value" "$CFG_CONTEXT"
    else
      run "flag ${name}" bash "$UPDATE_FLAG" "$CFG_INSTANCES" "$CFG_ENV" "$name" "$value"
    fi
  done
  echo
fi

if $DO_APPS && ((${#CFG_APPS[@]})); then
  echo "===== Apps (${#CFG_APPS[@]}) ====="
  for entry in "${CFG_APPS[@]}"; do
    IFS=$'\x1f' read -r slug kind ref branch force <<< "$entry"
    if [[ "$kind" == "source" ]]; then
      echo ">>> ${slug} <- ${ref} (force=${force})"
      run "app ${slug}" bash "$UPDATE_APP" "$CFG_INSTANCES" "$CFG_ENV" "$slug" "$ref" "$force"
    else
      echo ">>> ${slug} <- ${ref}#${branch} (force=${force})"
      run "app ${slug}" bash "$UPDATE_APP" "$CFG_INSTANCES" "$CFG_ENV" "$slug" "$ref" "$branch" "$force"
    fi
  done
  echo
fi

if ((${#FAILED[@]})); then
  echo "===== Échecs (${#FAILED[@]}) ====="
  printf '  - %s\n' "${FAILED[@]}"
  echo "(le détail par instance est affiché plus haut par les sous-scripts)"
  exit 1
fi

$DRY_RUN || echo "Terminé sans erreur."
