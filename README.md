# MetaTrader 5 pour Pterodactyl

Image Docker et egg Pterodactyl pour héberger un terminal MetaTrader 5 24h/24. MT5 tourne sous Wine avec un display virtuel, sans VM et sans KVM. Les Expert Advisors (EA) déposés par le client sont compilés automatiquement à chaque démarrage.

| Fichier | Rôle |
|---|---|
| `Dockerfile` | Image `debian:bookworm-slim` + Wine staging (WineHQ) + Xvfb + KasmVNC |
| `entrypoint.sh` | Display, installation de MT5, compilation des EA, lancement, arrêt propre |
| `egg-metatrader5.json` | Egg `PTDL_v2` à importer dans le panel |
| `.github/workflows/build.yml` | Lint, build, analyse Trivy et publication sur GHCR |

## Ressources

L'image est prévue pour un serveur limité à 2,5 vCPU, 5 Go de RAM, 10 Go de disque.

- Seul `/home/container` est décompté du quota disque. L'image (Wine compris) ne l'est pas.
- Cibles : moins de 1,5 Go de RAM en fonctionnement normal, moins de 5 Go de disque après installation.
- Sans GUI, seul Xvfb tourne (1280x800, 24 bits), sans gestionnaire de fenêtres.

## Build de l'image

### En local

```bash
docker build -t mt5-pterodactyl:local .
```

Test rapide hors Pterodactyl (le premier démarrage installe MT5, comptez 5 à 15 minutes) :

```bash
docker volume create mt5-test
docker run --rm -it --name mt5-test \
  -v mt5-test:/home/container \
  -e MT5_LOGIN=12345678 -e MT5_SERVER="MetaQuotes-Demo" \
  mt5-pterodactyl:local

# dans un autre terminal
docker stats mt5-test
docker kill --signal=SIGINT mt5-test
```

Le volume doit appartenir à l'UID 1000 (c'est le cas d'un volume nommé créé à partir de l'image).

### Avec GitHub Actions

Le workflow se lance sur chaque push vers `main` et sur chaque tag `v*` :

1. ShellCheck, Hadolint et validation JSON de l'egg.
2. Build de l'image, sans publication.
3. Analyse Trivy : le job échoue sur toute vulnérabilité `CRITICAL` corrigeable.
4. Publication sur `ghcr.io/<owner>/mt5-pterodactyl` (tags `latest`, version sémantique, SHA court).

Aucun secret n'est à configurer : le workflow utilise `GITHUB_TOKEN` avec les permissions `contents: read` et `packages: write`. Après la première publication, passez le paquet GHCR en visibilité publique, ou configurez un accès au registre sur les nodes.

### Mettre à jour Wine ou KasmVNC

Les versions sont épinglées dans le `Dockerfile` (`WINE_BRANCH`, `WINE_VERSION`, `KASMVNC_VERSION`) avec leurs empreintes (`WINEHQ_KEY_SHA256`, `KASMVNC_SHA256`). Changez la version et l'empreinte ensemble. Si WineHQ republie sa clé, le build échoue volontairement : vérifiez la nouvelle clé avant de mettre à jour l'empreinte.

## Import de l'egg

1. Panel admin > Nests > Import Egg, puis sélectionnez `egg-metatrader5.json`.
2. Vérifiez l'image Docker de l'egg. Elle pointe par défaut sur `ghcr.io/oxiwanv2/mt5-pterodactyl:latest` : adaptez-la si l'image est publiée sous une autre organisation.
3. Créez le serveur avec une allocation (un port). Ce port sert uniquement au GUI.
4. Limites conseillées : 5120 Mo de RAM, 250 % de CPU, 10240 Mo de disque.

Le script d'installation de l'egg crée seulement `MT5/MQL5/Experts` et un `README.txt` pour le client. MT5 est installé par l'image au premier démarrage, car le conteneur d'installation de Pterodactyl n'a pas Wine.

## Variables

| Variable | Description | Règle |
|---|---|---|
| `MT5_LOGIN` | Numéro de compte | `required\|numeric` |
| `MT5_PASSWORD` | Mot de passe du compte. Vide : MT5 utilise le compte déjà enregistré | `nullable\|string\|max:64` |
| `MT5_SERVER` | Serveur du broker | `required\|string\|max:64\|regex` |
| `MT5_EXPERT` | EA à lancer, relatif à `MQL5/Experts`, sans extension | `nullable\|string\|max:128\|regex` |
| `MT5_SYMBOL` | Symbole du graphique | `nullable\|string\|max:32\|regex` |
| `MT5_PERIOD` | `M1`, `M5`, `M15`, `M30`, `H1`, `H4`, `D1`, `W1` ou `MN1` | `nullable\|in:...` |
| `ENABLE_GUI` | `1` pour activer le GUI, `0` par défaut | `required\|boolean` |
| `VNC_PASSWORD` | Mot de passe du GUI, 12 caractères minimum | `nullable\|string\|min:12\|max:64` |

L'entrypoint revalide toutes les variables, plus strictement que le panel (par exemple `MT5_LOGIN` doit être composé uniquement de chiffres, et aucun caractère de contrôle n'est accepté).

`MT5_PASSWORD` et `VNC_PASSWORD` sont déclarées non visibles dans l'egg. Dans Pterodactyl, une variable non visible n'apparaît pas dans l'onglet Startup du client : elle se renseigne côté administration. Passez-les en visibles si les clients doivent les gérer eux-mêmes.

## Guide client

### Premier démarrage

Le premier démarrage télécharge et installe MetaTrader 5 : comptez 5 à 15 minutes. Le serveur passe en ligne quand la console affiche `[MT5Actyl] MT5 started`.

### Déposer un Expert Advisor

1. Envoyez le fichier `.mq5` dans `MT5/MQL5/Experts/` par SFTP ou par le gestionnaire de fichiers.
2. Redémarrez le serveur.
3. Lisez le résultat dans la console :
   ```
   [MT5Actyl] Compilation de Experts/MonRobot.mq5...
   [MT5Actyl] Compilation Experts/MonRobot.mq5 : OK (0 avertissement(s)).
   ```
   En cas d'échec, les lignes d'erreur de MetaEditor sont affichées (15 au maximum). Le journal complet se trouve à côté du fichier source (`MonRobot.log`).
4. Renseignez `MT5_EXPERT` (exemple : `MonRobot` ou `Dossier/MonRobot`), `MT5_SYMBOL` et `MT5_PERIOD`, puis redémarrez.

À savoir :

- Un fichier n'est recompilé que si le `.mq5` est plus récent que le `.ex5`. Après la modification d'un fichier inclus (`.mqh`), ré-enregistrez le `.mq5` ou supprimez le `.ex5`.
- Les noms de fichiers et de dossiers doivent rester en ASCII : lettres, chiffres, espaces et `. _ - ( ) + #`. Un fichier avec un accent est ignoré, avec un avertissement.
- Une erreur de compilation ne bloque jamais le démarrage du terminal.
- Les journaux du terminal (`[Terminal]`) et des EA (`[EA]`) sont recopiés dans la console.
- Le trading algorithmique est activé à chaque démarrage. L'import de DLL est désactivé.
- Si l'EA communique avec une application externe par `WebRequest`, l'URL doit être autorisée une fois dans MT5 (Outils > Options > Expert Advisors), via le GUI.

### Régler les paramètres de l'EA

Les paramètres (inputs) de l'EA lancé par `MT5_EXPERT` se règlent dans le fichier `MT5/ea-config.yml`, modifiable depuis le gestionnaire de fichiers. Un modèle est créé au premier démarrage.

```yaml
LotSize: 0.10
MagicNumber: 12345
UseTrailingStop: true
ApiUrl: "https://exemple.com/api"
```

- Une ligne par paramètre, au format `nom: valeur`. Le nom doit être exactement celui de l'input dans le code de l'EA.
- Seul ce format simple est accepté : pas d'indentation, pas de liste. Les lignes commençant par `#` sont ignorées.
- Mettez la valeur entre guillemets si elle contient ` #` ou des espaces en fin de ligne.
- Pour un input de type énumération, indiquez sa valeur numérique.
- Redémarrez le serveur après chaque modification. La console confirme les paramètres appliqués (les noms, jamais les valeurs).
- Si le fichier est invalide, l'EA n'est pas lancé et la console indique la ligne en cause : le terminal démarre, mais sans robot, pour ne jamais trader avec de mauvais réglages.
- Sans paramètre dans le fichier, l'EA démarre avec ses valeurs par défaut.

Au démarrage, le fichier est converti en preset MT5 (`MQL5/Presets/mt5actyl.set`) et passé au terminal par `ExpertParameters`.

### Activer le GUI ponctuellement

1. Définissez `VNC_PASSWORD` (12 caractères minimum) et `ENABLE_GUI=1`, puis redémarrez.
2. Ouvrez `https://ADRESSE:PORT` (le port de l'allocation du serveur).
3. Utilisateur : `mt5`. Mot de passe : la valeur de `VNC_PASSWORD`.
4. Le certificat est auto-signé : l'avertissement du navigateur est attendu.
5. Remettez `ENABLE_GUI=0` et redémarrez dès que vous avez terminé.

Si `VNC_PASSWORD` est vide ou trop court, le GUI n'est pas démarré : la console affiche une erreur explicite et MT5 continue de tourner sans accès distant.

Pour utiliser votre propre certificat, déposez `cert.pem` et `key.pem` dans `.vnc/` et supprimez le fichier `.vnc/.mt5actyl-selfsigned` s'il existe.

### Limiter l'espace disque

- Outils > Options > Graphiques : réduisez « Max bars in chart » (10 000 suffisent pour la plupart des EA).
- Market Watch : gardez uniquement les symboles utiles (clic droit > Masquer tout, puis ajoutez ceux dont vous avez besoin).
- Évitez de lancer des backtests sur le serveur : l'historique en ticks occupe plusieurs Go.
- Supprimez de temps en temps les anciens fichiers de `MT5/logs/` et `MT5/MQL5/Logs/`.

## Sécurité

- **Non-root** : le conteneur tourne avec l'utilisateur `container`. L'entrypoint refuse de démarrer en root.
- **Aucun identifiant dans l'image** : ni compte, ni mot de passe, ni clé. MT5 lui-même n'est pas dans l'image.
- **GUI désactivé par défaut** : sans `ENABLE_GUI=1`, aucun port n'est ouvert (Xvfb, `-nolisten tcp`).
- **HTTPS obligatoire** : KasmVNC est configuré avec `require_ssl: true` et une authentification systématique. Après cinq échecs de connexion, l'adresse est bloquée temporairement, avec un délai croissant.
- **Rotation du mot de passe VNC** : l'utilisateur KasmVNC est recréé à chaque démarrage à partir de `VNC_PASSWORD`. Changez la variable puis redémarrez. Le fichier de mots de passe est supprimé à l'arrêt et à chaque démarrage sans GUI.
- **Mots de passe hors des logs** : ils ne sont jamais affichés, ne passent jamais en argument d'un processus et sont retirés de l'environnement avant le lancement de Wine.
- **`startup.ini`** : permissions `600`. La ligne `Password=` est effacée 60 secondes après le démarrage et à chaque arrêt.
- **Validation des entrées** : toutes les variables sont validées (format, longueur, caractères de contrôle) pour empêcher toute injection dans les fichiers générés.
- **Téléchargements vérifiés** : la clé WineHQ et le paquet KasmVNC sont contrôlés par SHA256 au build. L'installeur MT5 est téléchargé en HTTPS depuis MetaQuotes et sa signature Authenticode est vérifiée (`osslsigncode`, signataire `MetaQuotes Ltd`) avant toute exécution.
- **Chaîne de build** : actions GitHub épinglées par SHA, permissions minimales, analyse Trivy bloquante.

## Dépannage

**« A debugger has been found running in your system ».** L'installeur MT5 affiche ce message avec les versions stables de Wine. L'image utilise donc Wine staging (11.7 minimum) et un préfixe configuré en Windows 11. Si le message revient après une mise à jour de MT5, passez à une version plus récente de Wine staging dans le `Dockerfile`.

**Le premier démarrage est long.** C'est normal : création du préfixe Wine, téléchargement et installation de MT5. Si le serveur est arrêté pendant cette étape, l'installation reprend proprement au démarrage suivant.

**`Installeur refuse : installation abandonnee`.** La signature de `mt5setup.exe` n'a pas pu être validée. Si MetaQuotes a renouvelé son certificat avec un autre nom, adaptez `MT5_SIGNER_REGEX` dans `entrypoint.sh` après vérification.

**Mon EA ne se charge pas ou plante.** Les EA qui importent des DLL Windows (`#import "xxx.dll"`) ne sont pas pris en charge : l'import de DLL est désactivé, et beaucoup de DLL natives ne fonctionnent pas sous Wine. Préférez `WebRequest` ou les sockets MQL5.

**`Display non disponible, arret.`** Xvfb n'a pas répondu en 30 secondes. Vérifiez que `/tmp` est accessible en écriture et consultez `.mt5actyl/xvfb.log`.

**Le GUI ne répond pas.** Vérifiez que l'URL commence par `https://`, que le port est celui de l'allocation et que `VNC_PASSWORD` fait au moins 12 caractères. Les journaux sont dans `.mt5actyl/kasmvnc.log` et `.vnc/*.log`.

**Le serveur redémarre tout seul.** Si MT5 plante, l'entrypoint sort avec un code non nul et Pterodactyl relance le serveur. Lors d'une mise à jour automatique de MT5, le terminal se relance seul et la surveillance continue.

**Repartir de zéro.** Arrêtez le serveur, supprimez `.wine`, `MT5/terminal64.exe` et, si besoin, tout le dossier `MT5` (sauvegardez d'abord `MT5/MQL5`), puis redémarrez.

## État des validations

Validé sur un node Pterodactyl (Wings avec l'UID 998) : build de l'image, installation de MT5 build 6411 sous Wine staging 11.10, démarrage du terminal en mode portable avec `startup.ini`, recopie des journaux dans la console, GUI KasmVNC en HTTPS. Mesuré après installation : environ 750 Mo de RAM et 2,1 Go de disque.

Restent à valider :

- la connexion à un broker avec un compte réel ou de démonstration ;
- la compilation d'un EA déposé par le client et son exécution ;
- la prise en compte réelle de `ea-config.yml` par MT5 (testée seulement jusqu'à la génération du preset) ;
- l'arrêt propre depuis le panel et le redémarrage sans GUI (`ENABLE_GUI=0`).
