# 🦝 Santaléatoire

Le Secret Santa où **même l'orga ne sait pas qui a tiré qui**.

- Plusieurs Secret Santa en parallèle (potes, taf, famille…)
- Lien d'invitation à partager, ou invitations envoyées par mail depuis l'app
- Les participants s'inscrivent avec juste **mail + pseudo** (pas de mot de passe)
- Budget min/max, date, petit mot de l'orga, liste d'idées de chaque participant
- L'orga lance le tirage quand il veut (3 participants minimum)
- Chaque participant reçoit **sa** cible par mail, et la retrouve dans son espace
- Message groupé de l'orga à tous les participants
- « Retrouver mes liens » : renvoie par mail tous les liens liés à une adresse

## Pourquoi l'orga ne peut pas tricher

- Le tirage est fait **dans la base de données** (un grand cercle mélangé aléatoirement : personne ne se tire soi-même).
- Aucune fonction ne renvoie le tirage à l'orga : son espace affiche les participants, jamais les associations.
- L'espace d'un participant ne s'ouvre qu'avec le **lien secret envoyé dans sa boîte mail**. Connaître le mail et le pseudo de quelqu'un ne suffit pas : l'orga ne peut donc pas se faire passer pour un participant.
- Les tables sont dans un schéma `private` non exposé par l'API : la clé publique du site ne peut que appeler les fonctions du jeu.

> Seul le propriétaire du projet Supabase (et du compte d'envoi de mails) pourrait techniquement fouiller la base ou les logs d'envoi, comme pour n'importe quel hébergeur.

## Architecture

| Partie | Où | Rôle |
|---|---|---|
| Site | GitHub Pages (HTML/CSS/JS, aucun build) | Interface |
| Base + logique | Supabase (Postgres) | Données, tirage, règles, anti-spam |
| Mails | Brevo (ou Resend) appelé depuis Postgres via `pg_net` | Liens perso, invitations, résultats |

## Mise en ligne (≈ 15 min)

### 1. Supabase
1. Crée un projet gratuit sur [supabase.com](https://supabase.com).
2. **SQL Editor → New query** : colle tout `supabase/schema.sql` → **Run**.
3. Récupère dans **Project Settings → API** l'URL du projet et la clé `anon` / `publishable`.

### 2. Envoi de mails (Brevo, gratuit 300 mails/jour)
1. Crée un compte sur [brevo.com](https://www.brevo.com).
2. **Senders & IP → Senders** : ajoute et valide l'adresse expéditrice (ex. `santa@ton-domaine.fr` ou ton Gmail).
3. **SMTP & API → API Keys** : génère une clé API.
4. Dans Supabase, **SQL Editor**, exécute :

```sql
update private.settings set value = 'xkeysib-...ta-cle...' where key = 'email_api_key';
update private.settings set value = 'santa@ton-domaine.fr'  where key = 'sender_email';
-- uniquement si ton site n'est pas à cette adresse :
update private.settings set value = 'https://benhard1.github.io/Santaleatoire/' where key = 'app_url';
```

*Resend à la place ?* `update private.settings set value = 'resend' where key = 'email_provider';` (nécessite un domaine vérifié chez Resend).

### 3. Le site
1. Remplis `config.js` avec l'URL et la clé publique Supabase, commit.
2. Sur GitHub : **Settings → Pages → Build and deployment → Deploy from a branch → `main` / `/ (root)`**.
3. Le site est sur `https://benhard1.github.io/Santaleatoire/`.

## Dépannage
- **« Envoi de mails non configuré »** : `email_api_key` ou `sender_email` vide (étape 2).
- **Les mails ne partent pas** : regarde la réponse de Brevo :
  `select status_code, content from net._http_response order by created desc limit 10;`
- **Mails en spam** : chez Brevo, authentifie ton domaine (SPF/DKIM) plutôt qu'une adresse Gmail.

## Développement local
Aucun build : sers le dossier avec n'importe quel serveur statique (`npx serve .`) avec un `config.js` pointant vers ton projet Supabase.

Ajouter des memes : `memes.js`. Aucune limite morale au nombre de capybaras.
