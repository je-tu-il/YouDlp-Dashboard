# YouDlp Dashboard

Télécharge des vidéos et de la musique YouTube sous Windows, et regarde-les depuis une page locale. Tu copies un lien, un encart apparaît, tu choisis vidéo ou audio. Basé sur [yt-dlp](https://github.com/yt-dlp/yt-dlp) et FFmpeg.

## Installation

Prends un fichier dans la [dernière version](https://github.com/je-tu-il/YouDlp-Dashboard/releases/latest) et lance-le. Il n'y a rien d'autre à installer.

| Fichier | Pour qui |
| :--- | :--- |
| `YouDlp-Dashboard-Standalone.exe` | Recommandé. yt-dlp et FFmpeg sont inclus. |
| `YouDlp-Dashboard-Lite.exe` | Environ 1,6 Mo. Il télécharge ses outils au premier lancement. |

L'application n'est pas signée : si Windows affiche un avertissement, clique sur « Informations complémentaires », puis « Exécuter quand même ».

## Ce qu'elle fait

- **Un lien copié** : l'encart propose vidéo, audio ou le choix de la qualité.
- **Plusieurs liens copiés** : tout dans le même format, ou un réglage par vidéo (MP4 ou MP3, qualité).
- **Une playlist** : tout télécharger, ou choisir les vidéos. Un lien de vidéo contenu dans une playlist laisse le choix entre les deux.
- **Doublons** : un même lien n'est envoyé qu'une fois à yt-dlp, quelle que soit sa forme (`youtu.be`, `shorts`, avec horodatage...). Une vidéo déjà téléchargée est signalée.
- **Lecture** : vidéos et MP3 se lisent dans le tableau de bord et reprennent là où tu t'es arrêté.
- **Réglages** : lancement au démarrage de Windows, 5 thèmes, 6 couleurs, dossiers, qualité, SponsorBlock.
- **Coupure ou plantage** : la file d'attente reprend au lancement suivant.

## Raccourcis

| Touche | Action |
| :--- | :--- |
| `←` / `→` | Dans l'encart : vidéo / audio |
| `↓` | Dans l'encart : personnaliser |
| `↑` | Dans l'encart : passer de la vidéo à toute la playlist |
| `Échap` | Fermer l'encart |
| `Ctrl` + `Alt` + `H` | Ouvrir le tableau de bord |

## Mises à jour

Chaque jour, l'application met à jour yt-dlp, FFmpeg, le moteur JavaScript dont yt-dlp a besoin, puis elle-même. Les téléchargements sont vérifiés par empreinte SHA-256 quand la source en fournit une, et testés avant de remplacer l'ancienne version. Cela se désactive dans les réglages.

## Si YouTube demande une connexion

YouTube bloque parfois les téléchargements (« confirme que tu n'es pas un robot »). La file se met en pause et un bouton **Me connecter** ouvre une fenêtre dédiée. Connecte-toi, ferme la fenêtre, et la file reprend. La session reste sur ton PC, dans `db\cookies.txt` : ne partage pas ce fichier.

## Où sont les données

Dans `%LOCALAPPDATA%\YouDlp-Dashboard`, ou à côté de l'exe si un dossier `db` s'y trouve. Le tableau de bord n'est accessible que depuis ton PC.

## Développement

AutoHotkey **v1.1** pour l'application, JavaScript sans dépendance pour la page.

| Chemin | Rôle |
| :--- | :--- |
| `lib/app.ahk` | Démarrage, API locale, menu de la barre des tâches |
| `lib/engine.ahk` | File d'attente, yt-dlp, mises à jour |
| `lib/links.ahk` | Reconnaissance des liens et doublons |
| `lib/popup.ahk` | Encart |
| `lib/store.ahk` | Réglages, historique, positions de lecture |
| `www/` | Tableau de bord |
| `scripts/update.ps1` | Mises à jour |

- `Compiler les Releases.bat` compile les deux éditions et vérifie que chacune démarre. `Mettre a jour et Recompiler.bat` reprend en plus les derniers outils.
- `run_tests.bat` lance la vraie application dans un dossier temporaire (Python et Git requis).
- Pour publier : augmente la version dans `lib/version.ahk` et pousse sur `main`. Une version déjà publiée n'est jamais réécrite.

## Licence

Voir [LICENSE](LICENSE).
