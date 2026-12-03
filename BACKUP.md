# Sauvegarde et restauration — Geoman

Ce guide explique comment mettre vos données en sécurité **avant toute modification importante** (en particulier avant d'exécuter une migration SQL dans Supabase), et comment revenir en arrière en cas de besoin.

---

## 1. Sauvegarde rapide depuis Geoman (2 minutes)

1. Connectez-vous à Geoman (`https://www.geoman.linkpc.net`) avec un compte administrateur.
2. Cliquez sur **Exporter en CSV** en haut à droite.
3. Vérifiez que votre navigateur a bien téléchargé **3 fichiers** (si le navigateur affiche une barre « Autoriser les téléchargements multiples », cliquez sur **Autoriser**) :
   - `geoman-clients-AAAA-MM-JJ.csv`
   - `geoman-dossiers-AAAA-MM-JJ.csv`
   - `geoman-historique-AAAA-MM-JJ.csv`
4. Ouvrez `geoman-clients-AAAA-MM-JJ.csv` dans Excel ou LibreOffice Calc et vérifiez :
   - que les accents s'affichent correctement ;
   - que le nombre de lignes correspond au nombre total de clients (~5 000) ;
   - que les deux autres fichiers ne sont pas vides.
5. Rangez ces 3 fichiers dans un dossier daté (ex. `Sauvegardes Geoman / 2026-12-03`) sur votre ordinateur ou sur un disque externe / Google Drive.

---

## 2. Vérifier les sauvegardes Supabase (avant toute migration)

1. Ouvrez **Supabase Dashboard** → projet **Geoman**.
2. Allez dans **Database** → **Backups** (ou **Project Settings** → **Database**).
3. Vérifiez la date de la dernière sauvegarde automatique (disponible sur les plans payants Supabase).
4. Si votre projet est sur le plan gratuit (sans sauvegarde automatique Supabase) :
   - faites l'export CSV complet ci-dessus ;
   - dans **Database** → **Tables**, vous pouvez aussi exporter en CSV toute autre table qui contiendrait des données importantes (`paiements`, `devis`, `factures`, etc.).

---

## 3. Comment revenir en arrière

### Annuler un changement de l'application (site web)
1. Sur GitHub (`yaya0631/geoman`), ouvrez la Pull Request fusionnée.
2. Cliquez sur **Revert** → **Create pull request** → **Merge pull request**.
3. Le site se redéploie automatiquement en 1 à 2 minutes dans l'état précédent.

### Annuler une modification de la base de données (migration SQL)
- Chaque migration SQL proposée est accompagnée de son **script d'annulation** dédié : copiez-le dans **Supabase Dashboard → SQL Editor** et cliquez sur **Run** pour rétablir les règles précédentes.
- En cas de perte accidentelle de données sur un plan avec sauvegardes Supabase, utilisez **Database → Backups → Restore**.
