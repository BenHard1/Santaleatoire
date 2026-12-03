# 🦝 Santaléatoire

Le Secret Santa où **même l'orga ne sait pas qui a tiré qui**.

- Plusieurs Secret Santa en parallèle (potes, taf, famille…)
- Lien d'invitation à coller dans le groupe
- Inscription et connexion avec juste **mail + pseudo** (pas de mot de passe, pas de mail envoyé)
- Budget min/max, date, petit mot de l'orga, liste d'idées de chaque participant
- Exclusions : l'orga peut empêcher que X tombe sur Y (couples, colocs…), dans un sens ou dans les deux
- L'orga lance le tirage quand il veut (3 participants minimum)
- Chacun découvre sa cible dans son espace (masquée jusqu'au clic)

## Ce que l'orga voit

- Le tirage est fait **dans la base de données** (un grand cercle mélangé aléatoirement : personne ne se tire soi-même).
- L'espace orga montre qui participe, jamais qui offre à qui.
- Les tables sont dans un schéma `private` non exposé par l'API : la clé publique du site ne peut qu'appeler les fonctions du jeu.
- Limite assumée : la connexion se fait avec mail + pseudo, que l'orga connaît. Un orga malhonnête pourrait donc se connecter à la place de quelqu'un.

## Mise en ligne

### 1. Supabase
1. Crée un projet gratuit sur [supabase.com](https://supabase.com).
2. **SQL Editor → New query** : colle tout `supabase/schema.sql` → **Run**.
3. Récupère dans **Project Settings → API** l'URL du projet et la clé `anon` / `publishable`.

### 2. Le site
1. Remplis `config.js` avec l'URL et la clé publique Supabase, commit.
2. Sur GitHub : **Settings → Pages → Build and deployment → Deploy from a branch → `main` / `/ (root)`**.
3. Le site est sur `https://benhard1.github.io/Santaleatoire/`.

## Développement local
Aucun build : sers le dossier avec n'importe quel serveur statique (`npx serve .`) avec un `config.js` pointant vers ton projet Supabase.

Ajouter des memes : `memes.js`. Aucune limite morale au nombre de capybaras.
