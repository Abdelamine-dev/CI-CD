# TP CI/CD — Inventaire informatique

**EPSI Paris · Bac+4 Commun Infra · 2026–2027**  
Fondamentaux du système d’information

| Équipe du projet |
| --- |
| ABDILLAH Ben Abdelamine |
| Tsimi Wokam Yvan |
| DJACHE AB LANDRY |
| Steve Landry |

[Code source](https://github.com/Abdelamine-dev/CI-CD) · [Exécutions GitHub Actions](https://github.com/Abdelamine-dev/CI-CD/actions) · [Preuves du TP](#preuves-du-tp)

## Objectif

Nous avons automatisé la livraison d’une API Flask sur une VM Ubuntu. Pour vérifier la chaîne de bout en bout, nous avons ajouté un quatrième équipement, **PC-SUPPORT**, puis livré volontairement une image portant une mauvaise version. Le service répondait encore en HTTP 200. C’est le contrôle de version qui a détecté l’erreur et déclenché le retour arrière.

## Architecture CI/CD

```mermaid
flowchart TD
    A["Pull request vers main ou push sur main"] --> B["Pytest · 4 tests"]
    B --> C["Construction Docker et contrôle HTTP"]
    C --> D{"Événement après validation"}
    D -->|Pull request| E["Fin des contrôles CI"]
    D -->|Push sur main| F["Transfert de l’image testée"]
    F --> G["Publication sur GHCR"]
    G --> H["Runner sur la VM Ubuntu · SSH local"]
    H --> I["Déploiement par digest sur le port 8080"]
    I --> J{"Santé et version conformes ?"}
    J -->|Oui| K["Validation de la livraison"]
    J -->|Non| L["Restauration si possible et job en échec"]
```

| Composant | Rôle |
| --- | --- |
| [Python et Flask](app.py) | Servir les données fictives de l’inventaire |
| [Pytest](tests/) | Vérifier les réponses HTTP et le contenu JSON |
| [Docker et Gunicorn](Dockerfile) | Exécuter l’API avec deux processus sous un compte non privilégié |
| [GitHub Actions](.github/workflows/ci-cd.yml) | Enchaîner les jobs `tests`, `publier` et `deployer` |
| GitHub Container Registry (GHCR) | Conserver les images identifiées par leur empreinte SHA-256 |
| [Bash et SSH](deploy.sh) | Remplacer le conteneur sur la VM et restaurer la version précédente en cas d’échec |

## Démarrage local

Sous Ubuntu, prévoir Git, Python 3.12 et le module `venv`. Depuis un terminal Bash, lancer les commandes suivantes.

```bash
git clone https://github.com/Abdelamine-dev/CI-CD.git
cd CI-CD
python3 -m venv .venv
source .venv/bin/activate
python -m pip install -r requirements.txt
python -m pytest -q
python app.py
```

Ouvrir [la page d’accueil](http://localhost:8000). Utiliser Ctrl+C pour arrêter le serveur de développement.

### Routes de l’API

| Requête | Réponse attendue |
| --- | --- |
| `GET /` | Page HTML avec les liens vers les trois routes JSON |
| `GET /materiels` | PC-ADMIN, SRV-UBUNTU, FW-PFSENSE et PC-SUPPORT, avec identifiant, nom et type |
| `GET /health` | HTTP 200 et `{"status":"ok"}` |
| `GET /version` | Valeur de `APP_VERSION`, ou `1.0.1` si la variable est absente |

Les données sont définies dans la liste `MATERIELS` de `app.py`. L’API ne réalise aucune découverte réseau. Pour modifier l’inventaire, mettre à jour la liste et les assertions de `test_inventaire`.

### Exécution avec Docker

Depuis la racine du dépôt, avec Docker et curl installés, construire une image identifiée par le commit courant.

```bash
docker build --build-arg APP_VERSION="$(git rev-parse HEAD)" -t inventaire:local .
docker run --rm -p 127.0.0.1:8080:8000 inventaire:local
```

Dans un second terminal ouvert dans le même dépôt, comparer la version renvoyée au résultat de `git rev-parse HEAD`.

```bash
curl -fsS http://localhost:8080/health
curl -fsS http://localhost:8080/version
git rev-parse HEAD
curl -fsS http://localhost:8080/materiels
```

Le conteneur écoute sur le port 8000, accessible sur le port 8080 de l’hôte. Sans argument de construction, le Dockerfile définit `APP_VERSION` à `1.0.0`. La CI fournit systématiquement le SHA du commit.

## Tests et publication

Sur chaque pull request vers `main` et chaque push sur cette branche, GitHub Actions prépare Python 3.12 sur Ubuntu 24.04. Les quatre tests vérifient la santé, le contenu de l’inventaire, la réponse 404 d’une route inconnue et la prise en compte de `APP_VERSION`.

Nous avons provoqué une première régression en faisant répondre `/health` avec le code 500. L’erreur `assert 500 == 200` de `test_health` a permis de localiser le problème. Après correction, les quatre tests sont passés et le workflow a pu construire puis démarrer le conteneur pour vérifier sa réponse HTTP.

Sur un push validé dans `main`, le job `tests` exporte l’image dans un fichier TAR conservé un jour. Le job `publier` recharge cette même image et la publie sous `ghcr.io/abdelamine-dev/ci-cd:<SHA du commit>` avec le jeton GitHub du workflow.

**Deux identifiants servent à vérifier la livraison.** Le digest SHA-256 désigne précisément l’image à télécharger. Le SHA du commit, exposé par `/version`, permet de vérifier le code effectivement servi.

## Déploiement en préproduction

Le runner auto-hébergé et le service se trouvent sur la même VM Ubuntu. Le job attend les étiquettes `self-hosted`, `Linux`, `X64` et `preprod`. Il ouvre une session SSH vers `server@127.0.0.1` pour exécuter `deploy.sh`.

La VM doit disposer de Docker, Bash, curl, Python 3, SSH et `flock`. Le compte de déploiement doit pouvoir utiliser Docker et lire l’image GHCR. Configurer les secrets GitHub Actions `DEPLOY_SSH_KEY` et `DEPLOY_KNOWN_HOSTS` avec la clé privée de déploiement et l’entrée vérifiée de l’hôte SSH. Ne jamais déposer ces valeurs dans Git.

1. Le script verrouille le déploiement et télécharge la nouvelle image par digest avant d’interrompre le service.
2. Il vérifie la version active, puis renomme et arrête le conteneur existant.
3. Il démarre `inventaire-preprod` et contrôle `/health` et `/version` sur le port 8080.
4. Si les contrôles réussissent, il supprime l’ancien conteneur. Sinon, il tente de restaurer le précédent et vérifie à nouveau le service.

### Test du retour arrière

Nous avons remplacé temporairement le SHA fourni à la construction par `simulation-rollback`. Le contrôle HTTP de la CI a réussi, puis le déploiement a détecté une version différente du commit attendu. Le script a restauré la V2 avec PC-SUPPORT. **Le job est resté en échec** pour signaler que la nouvelle livraison avait été refusée. La cinquième pull request a rétabli le SHA du commit.

## Preuves du TP

| Modification | Résultat observé |
| --- | --- |
| [PR nº 1](https://github.com/Abdelamine-dev/CI-CD/pull/1) | Détection et correction de la régression HTTP |
| [PR nº 2](https://github.com/Abdelamine-dev/CI-CD/pull/2) | Déploiement automatique sur la VM |
| [PR nº 3](https://github.com/Abdelamine-dev/CI-CD/pull/3) | Présence de PC-SUPPORT en préproduction |
| [PR nº 4](https://github.com/Abdelamine-dev/CI-CD/pull/4) | Retour arrière après la simulation d’une mauvaise version |
| [PR nº 5](https://github.com/Abdelamine-dev/CI-CD/pull/5) | Reprise des livraisons avec le SHA attendu |

<details>
<summary>Tests et livraison de la V2 — figures 2 et 21 du rapport</summary>

![Les quatre tests passent sur GitHub Actions](docs/preuves/f2.png)

![La VM renvoie quatre matériels dont PC-SUPPORT](docs/preuves/f21.png)

</details>

### Restauration et contrôle final

![Le journal confirme la restauration et le code de sortie 1 du job](docs/preuves/f25.png)

Après correction, la VM répond en HTTP 200, annonce le commit [ff007de](https://github.com/Abdelamine-dev/CI-CD/commit/ff007de) et conserve les quatre matériels.

![Réponses finales des routes de santé, de version et d’inventaire](docs/preuves/f29.png)

## Bilan et limites

Les deux incidents testés interviennent à des moments différents. La réponse HTTP 500 bloque la construction dès les tests. Une version incorrecte peut passer ces contrôles, puis être refusée sur la VM. Cette distinction permet de diagnostiquer une livraison même lorsque le service reste joignable.

Le remplacement du conteneur entraîne une courte interruption. Au premier déploiement, aucune version précédente ne peut être restaurée. Pour limiter ces risques, une évolution possible serait de démarrer le nouveau conteneur sur un second port et de basculer le trafic après validation.
