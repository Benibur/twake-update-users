# Déploiement des flags et des apps Twake

Applique en une commande, sur une liste d'instances, un ensemble de *feature
flags* et de déploiements d'applications, via l'API
[Bender](https://bender.cozycloud.cc/).

Tout est décrit dans un unique fichier de configuration lisible :
`Liste-instances-flags-applications.yml`, à créer depuis le modèle fourni
(`Liste-instances-flags-applications.example.yml`). Le script `apply-config.sh` le lit et appelle les deux scripts
unitaires du dépôt :

| Script appelé                                     | Rôle                                           |
| ------------------------------------------------- | ---------------------------------------------- |
| `cozy-flags-bender-updater/update-flag-bender.sh` | positionne un flag sur les instances           |
| `cozy-app-bender-updater/update-app-bender.sh`    | déploie / met à jour une app sur les instances |

Chaque flag et chaque app est appliqué à **toutes** les instances listées, une
instance après l'autre. Le traitement est volontairement séquentiel : un mode
parallèle a été implémenté puis retiré, l'API Bender sérialisant les requêtes
côté serveur (chiffres dans
[`cozy-app-bender-updater/README.md`](cozy-app-bender-updater/README.md#why-this-is-sequential)).

## Prérequis

- `bash`, `curl`
- `python3` avec le module `pyyaml` (`pip install pyyaml`) — utilisé uniquement
  pour lire le fichier de configuration
- un token personnel Bender, récupérable sur <https://bender.cozycloud.cc/>
  → *Profile* → *Personal API token*

## Utilisation

```bash
# 1. installer le token (une seule fois) — ce fichier n'est jamais versionné
cp .bender-token.example .bender-token
$EDITOR .bender-token

# 2. créer sa configuration (une seule fois) — jamais versionnée non plus
cp Liste-instances-flags-applications.example.yml \
   Liste-instances-flags-applications.yml
$EDITOR Liste-instances-flags-applications.yml

# 3. vérifier ce qui va être fait (aucune modification)
./apply-config.sh --dry-run

# 4. appliquer
./apply-config.sh
```

### Où vit le token

Le token **n'est pas dans le fichier de configuration** : il est isolé dans
`.bender-token`, exclu du dépôt par `.gitignore`, pour ne pas partir sur GitHub.
Les lignes vides et les commentaires (`#`) y sont ignorés, la première ligne
restante fait office de token.

Il est résolu dans cet ordre :

1. la variable d'environnement `BENDER_TOKEN` ;
2. le fichier `.bender-token` ;
3. la clé `bender.token` du fichier de configuration — possible mais
   **déconseillé**, ce fichier étant versionné.

### Options

| Option                   | Effet                                                                                   |
| ------------------------ | --------------------------------------------------------------------------------------- |
| `-c`, `--config FICHIER` | fichier de configuration à utiliser (défaut : `Liste-instances-flags-applications.yml`) |
| `-n`, `--dry-run`        | affiche les commandes qui seraient exécutées, sans rien modifier                        |
| `--flags-only`           | n'applique que les flags                                                                |
| `--apps-only`            | ne déploie que les apps                                                                 |
| `-h`, `--help`           | affiche l'aide                                                                          |

## Le fichier de configuration

```yaml
# --- Accès à l'API Bender ---
bender:
  env: prod

# --- Liste des instances ---
# Commenter une ligne avec « # » pour exclure temporairement une instance.
instances:
  - inst1.example.com
  - inst2.example.com

# --- Liste des flags et leur valeur à positionner ---
flags:
  cozy.assistant.enabled: true
  drive.scribe.enabled: true
  apps.sort: ["mail", "calendar", "drive"]

# --- Liste des apps et leur slug à déployer ou mettre à jour ---
apps:
  # raccourci GitHub
  - slug: drive
    repo: Benibur/cozy-drive
    branch: build-scribe-oo-and-file-picker-assistant

  # source complète : registry, ou dépôt hébergé ailleurs que sur GitHub
  - slug: store
    source: registry://store/stable
```

### `bender`

| Clé       | Obligatoire | Description                                                                      |
| --------- | ----------- | -------------------------------------------------------------------------------- |
| `env`     | oui         | environnement Bender, p. ex. `prod`                                              |
| `context` | non         | contexte appliqué à tous les flags (omis par défaut)                             |
| `token`   | non         | token de l'API — **à ne pas utiliser**, voir [Où vit le token](#où-vit-le-token) |

### `instances`

Liste des domaines cibles, un par ligne. Ne doit pas être vide.

### `flags`

Un couple `nom.du.flag: valeur` par ligne. **La valeur garde son type YAML
jusqu'à l'instance** : elle est convertie en JSON et transmise telle quelle à
l'API, qui la stocke sans la ré-emballer dans une chaîne.

| Écriture YAML                | Valeur posée sur l'instance                 |
| ---------------------------- | ------------------------------------------- |
| `true` / `false`             | booléen `true` / `false`                    |
| `42`                         | nombre `42`                                 |
| `"du texte"`                 | chaîne `"du texte"`                         |
| `["mail", "calendar"]`       | tableau `["mail","calendar"]`               |
| `{max: -1}`                  | objet `{"max":-1}`                          |
| `null`                       | **supprime** le flag de l'instance          |

`~` — la forme courte de `null` en YAML — reste acceptée pour les fichiers
existants, mais `null` se lit mieux. En revanche une valeur **laissée vide** est
refusée : en YAML `un.flag:` vaut aussi `null` et supprimerait donc le flag,
alors que c'est le plus souvent un nom écrit dont la valeur reste à remplir.

```
Erreur dans …yml : valeur vide pour le flag 'mon.flag'.
  Pour SUPPRIMER le flag de l'instance, l'écrire explicitement :
      mon.flag: null
  Pour poser une chaîne vide :
      mon.flag: ""
```

Les listes et mappings acceptent aussi la notation YAML multi-lignes :

```yaml
flags:
  apps.sort:
    - mail
    - calendar
  harvest.accounts:
    max: -1
```

⚠️ Avant la version qui préserve les types, tout flag était posé comme une
**chaîne** (`drive.scribe.enabled` valait `"true"` et non `true`), et une
suppression posait la chaîne `"null"` au lieu de retirer le flag. Les instances
déjà configurées gardent ces valeurs : ré-appliquer le fichier de configuration
les corrige.

### `apps`

Chaque app indique **où prendre le code**, de l'une des deux façons suivantes —
`repo` et `source` s'excluent mutuellement, l'un des deux est obligatoire.

**a) raccourci GitHub** — le script construit
`git://github.com/<repo>.git#<branch>` :

```yaml
  - slug: home
    repo: cozy/cozy-home
    branch: build-assistant-paul
```

**b) source complète** — utilisée telle quelle, pour un registry ou un dépôt
hébergé ailleurs que sur GitHub :

```yaml
  - slug: store
    source: registry://store/stable

  - slug: notes
    source: git://git.example.org/some/app.git#main
```

| Clé      | Obligatoire   | Défaut  | Description                                                                                                 |
| -------- | ------------- | ------- | ----------------------------------------------------------------------------------------------------------- |
| `slug`   | oui           | —       | nom de l'app sur l'instance, p. ex. `drive`                                                                 |
| `repo`   | l'un des deux | —       | dépôt GitHub **avec son organisation**, p. ex. `cozy/cozy-home`                                             |
| `source` | l'un des deux | —       | URL complète `<schéma>://<…>`, envoyée sans transformation                                                  |
| `branch` | non           | `build` | branche à déployer — **uniquement avec `repo`** ; avec `source`, la branche s'indique dans l'URL (`…#main`) |
| `force`  | non           | `true`  | force la mise à jour ; sans effet lors d'une première installation                                          |

Une app absente de l'instance est **installée**, une app déjà présente est **mise
à jour** : rien à préciser dans le YAML, le script choisit tout seul, instance
par instance, et se rattrape si l'API le contredit (voir
[`cozy-app-bender-updater/README.md`](cozy-app-bender-updater/README.md)).

⚠️ `force: true` est refusé par un token personnel standard
(`You are not authorized to force application update.`). Comme c'est la valeur
par défaut, mettre `force: false` explicitement tant que le token n'a pas ce
droit.

## Gestion des erreurs

- La configuration est validée avant tout appel réseau : instance vide, `repo`
  sans organisation, `force` non booléen, YAML invalide… produisent un message
  explicite et un arrêt immédiat.
- Pendant l'exécution, **un échec n'interrompt pas la suite**. Les sous-scripts
  détaillent l'erreur pour chaque instance concernée, puis `apply-config.sh`
  affiche un récapitulatif final et sort avec un code non nul :

```
===== Échecs (1) =====
  - flag cozy.assistant.websearch.enabled
(le détail par instance est affiché plus haut par les sous-scripts)
```

## Utiliser les scripts unitaires directement

Les deux scripts appelés restent utilisables seuls, pour un cas ponctuel :

```bash
./cozy-flags-bender-updater/update-flag-bender.sh <instance>[,<instance>...] <env> <flag> <valeur> [contexte]

# app, forme « source complète » :
./cozy-app-bender-updater/update-app-bender.sh <instance>[,<instance>...] <env> <slug> <source> [force]
# app, forme « raccourci GitHub » :
./cozy-app-bender-updater/update-app-bender.sh <instance>[,<instance>...] <env> <slug> <org/repo> [branche] [force]
```

Le script distingue les deux formes selon que le 4ᵉ argument contient `://` ou
non ; `[force]` avance donc d'une position dans la forme « source complète ».

Pour les flags, `<valeur>` s'écrit **en JSON** (le shell n'a pas les types du
YAML) — penser aux quotes simples pour protéger le JSON du shell :

```bash
… prod drive.scribe.enabled true            # booléen
… prod cozy.oauthclients.max -1             # nombre
… prod visio.embedded-app-url '"https://meet.example.com"'   # chaîne
… prod apps.sort '["mail","calendar"]'      # tableau
… prod harvest.accounts '{"max":-1}'        # objet
… prod un.flag.a.supprimer null             # suppression
```

Une valeur qui n'est pas du JSON valide est refusée avec un message explicite,
avant tout appel réseau.

## Arborescence

```
.
├── README.md
├── .bender-token.example                    # modèle → .bender-token (ignoré)
├── Liste-instances-flags-applications.example.yml   # modèle → …​.yml (ignoré)
├── apply-config.sh                          # orchestrateur
├── cozy-flags-bender-updater/
│   └── update-flag-bender.sh
└── cozy-app-bender-updater/
    ├── update-app-bender.sh
    └── README.md
```

Les scripts unitaires, employés seuls, lisent le token dans `BENDER_TOKEN`
(ou dans leur variable `HARDCODED_TOKEN`) — ils ne lisent pas `.bender-token`,
que seul `apply-config.sh` consulte.
