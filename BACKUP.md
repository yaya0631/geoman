# Sauvegarde, récupération et annulation — Geoman

Ce guide explique comment mettre vos données en sécurité **chaque semaine** et **avant toute modification importante** (notamment avant chaque migration SQL dans Supabase), ce que contient exactement l'export CSV, et comment revenir en arrière en cas de besoin.

> **Important (plan Supabase Gratuit / Free) :**
> Le plan gratuit de Supabase **n'inclut pas** de sauvegardes automatiques quotidiennes ni de restauration à une date précise (PITR). Vos exports manuels réguliers constituent donc votre filet de sécurité principal.

---

## 1. Sauvegarde rapide depuis Geoman (2 minutes — Admin uniquement)

1. Connectez-vous à Geoman (`https://www.geoman.linkpc.net`, ou sur l'hébergement de secours `https://yaya0631.github.io/geoman/`) avec un compte **Admin**.
   *(Les comptes `Lecture seule` n'ont pas accès à l'export CSV.)*
2. Si des éléments importants se trouvent dans la **Corbeille** et doivent être inclus dans la sauvegarde active, restaurez-les d'abord depuis le bouton **Corbeille**.
3. Cliquez sur **Exporter en CSV** en haut à droite.
4. Vérifiez que votre navigateur a bien téléchargé **3 fichiers** (si le navigateur affiche « Autoriser les téléchargements multiples », cliquez sur **Autoriser**) :
   - **`geoman-clients-AAAA-MM-JJ.csv`** — tous les clients actifs (hors corbeille) :
     `N° classement`, `Boîte`, `Code`, `Nom`, `Téléphone`, `Adresse`, `Coordonnées`, `Note`, `Emplacement`, `Dernier mouvement`, `Pris par`, `Motif`, `Date archivage`, `Nb dossiers`, `Créé le`.
   - **`geoman-dossiers-AAAA-MM-JJ.csv`** — tous les dossiers actifs (hors corbeille) :
     `N° dossier`, `Client`, `Lieu`, `État`, `Archivé`, `Date dépôt`, `Paiement`, `Observations`, `Créé le`.
   - **`geoman-historique-AAAA-MM-JJ.csv`** — historique des sorties et retours d'archive des clients actifs :
     `Date`, `Client`, `Mouvement`, `Pris par`, `Motif`, `Enregistré par`.
5. Ouvrez rapidement `geoman-clients-AAAA-MM-JJ.csv` dans Excel ou LibreOffice Calc pour vérifier :
   - que les accents s'affichent correctement ;
   - que le nombre de lignes correspond au compteur de clients affiché dans Geoman ;
   - que les deux autres fichiers ne sont pas vides.
6. Rangez les 3 fichiers dans un dossier daté (ex. `Sauvegardes Geoman / 2026-12-06`) sur votre ordinateur **et** sur un second support (clé USB, disque externe ou Google Drive).

### Ce qui N'EST PAS inclus dans cet export CSV rapide

L'export en 3 fichiers CSV couvre toutes les données de travail actives, mais **n'inclut pas** :

- Les clients et dossiers actuellement dans la **Corbeille** (`in_trash = true`).
- Les métadonnées de **verrouillage / déverrouillage** des dossiers (`verrou_leve`, `unlocked_at`, `unlocked_by`, `unlock_reason`) ni les identifiants techniques internes (`clients.id`, `dossiers.client_id`).
- Le **Journal des modifications** (`public.geoman_audit_log`).
- La table des **rôles utilisateurs** (`public.user_roles`).
- Les anciennes tables du bureau encore conservées dans Supabase (`paiements`, `devis`, `factures`, `fichiers`, `reglements`, etc.).

---

## 2. Sauvegarde complète des tables brutes dans Supabase (recommandé avant une grosse opération)

Pour archiver également la **Corbeille**, le **Journal des modifications**, les **identifiants techniques (`id`, `client_id`)** et les **rôles** :

1. Ouvrez **Supabase Dashboard** → projet **Geoman**.
2. Allez dans **Table Editor** (menu de gauche).
3. Pour chacune des tables suivantes, ouvrez la table puis cliquez sur **Export** → **Export to CSV** :
   - `clients` (inclut les colonnes `id`, `coordonnees`, `in_trash`, `trashed_at`, `trashed_by`)
   - `dossiers` (inclut `client_id`, `date_depot`, `statut_paiement`, `in_trash`, `verrou_leve`, `unlock_reason`)
   - `client_mouvements` (inclut `pris_par`, `motif`, `par`)
   - `geoman_audit_log` (journal complet des créations, modifications, déverrouillages et suppressions)
   - `user_roles` (liste des comptes `admin` / `reader`)
4. *(Facultatif)* Exportez aussi toute ancienne table contenant des archives que vous souhaitez conserver (`paiements`, `devis`, `factures`, `fichiers`, etc.).

> **Remarque :** Si le projet passe un jour sur un plan Supabase payant, vérifiez en plus la date de la dernière sauvegarde automatique dans **Database → Backups**.

---

## 3. Ordre obligatoire avant toute mise à jour avec migration SQL

1. **Sauvegarde d'abord :** faites l'export en 3 fichiers CSV depuis Geoman et vérifiez que les 3 fichiers sont complets.
2. **Migration SQL ensuite :** exécutez le fichier `supabase-migration-vN-....sql` dans **Supabase Dashboard → SQL Editor** et vérifiez le message de confirmation (`vN done`).
3. **Fusion du code en dernier :** fusionnez la Pull Request sur GitHub **uniquement après** confirmation de la migration.

---

## 4. Récupérer une donnée ou revenir en arrière

### Récupérer un client ou un dossier supprimé par erreur (sans toucher à Supabase)
- Cliquez sur **Corbeille** (en haut à droite, compte Admin).
- Sélectionnez l'onglet **Clients** ou **Dossiers individuels**, puis cliquez sur **Restaurer**.
- Les éléments restent récupérables **au moins 30 jours** et ne sont jamais effacés automatiquement en arrière-plan. Le numéro de classement et le code client restent réservés pendant toute cette période.

### Corriger un dossier verrouillé (Archivé + Payé)
- Ouvrez la fiche client, cliquez sur **Déverrouiller** sur le dossier concerné, saisissez le motif et confirmez.
- Effectuez la correction, puis cliquez sur **Reverrouiller** (le déverrouillage, la modification et le reverrouillage sont tous enregistrés dans le **Journal**).

### Annuler une mise à jour du site web (Cloudflare Pages + GitHub Pages)
1. Sur GitHub (`yaya0631/geoman`), ouvrez la Pull Request fusionnée.
2. Cliquez sur **Revert** → **Create pull request** → **Merge pull request**.
3. Les deux sites se redéploient automatiquement en 1 à 2 minutes dans l'état précédent :
   - Principal (Cloudflare Pages) : `https://www.geoman.linkpc.net`
   - Secours (GitHub Pages) : `https://yaya0631.github.io/geoman/`

### Annuler une migration SQL (scripts non destructifs)
Chaque migration est accompagnée d'un script d'annulation dédié dans ce dépôt (à copier-coller dans **Supabase Dashboard → SQL Editor → Run**). Aucun de ces scripts ne supprime de données ni de colonnes :

| Version | Migration | Script d'annulation (non destructif) | Effet de l'annulation |
|---|---|---|---|
| v7 / v8 | `supabase-migration-v7-roles-setup.sql` & `v8-lock-rls.sql` | `supabase-rollback-v7-v8-roles.sql` | Rétablit les politiques RLS authentifiées sans supprimer `user_roles` |
| v9 | `supabase-migration-v9-coordonnees.sql` | `supabase-rollback-v9-coordonnees.sql` | Rétablit `get_clients_readonly()` v7 en conservant `clients.coordonnees` |
| v10 | `supabase-migration-v10-server-search-and-client-id.sql` | `supabase-rollback-v10-server-search-and-client-id.sql` | Retire les RPC v10 en conservant `dossiers.client_id` |
| v11 | `supabase-migration-v11-payments-and-atomic-moves.sql` | `supabase-rollback-v11-payments-and-atomic-moves.sql` | Rétablit les RPC v10 en conservant `date_depot`, `statut_paiement` et `pris_par` |
| v12 | `supabase-migration-v12-trash-lock-audit.sql` | `supabase-rollback-v12-trash-lock-audit.sql` | Restaure les éléments mis en corbeille sous v12, retire les triggers/RPC v12 et rétablit v11 en conservant les colonnes et `geoman_audit_log` |
| v13 | `supabase-migration-v13-unlinked-dossiers.sql` | `supabase-rollback-v13-unlinked-dossiers.sql` | Retire les 2 fonctions de rattachement et rétablit `get_clients_stats()` v12 en conservant tous les rattachements effectués |

### En cas de panne du domaine principal
Si `https://www.geoman.linkpc.net` est momentanément inaccessible, utilisez directement l'adresse de secours `https://yaya0631.github.io/geoman/` : elle pointe vers la même base Supabase avec les mêmes comptes et les mêmes données.
