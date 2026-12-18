# Effacement des données personnelles : anonymisation dans les applications

Quand une personne demande l'effacement de ses données, ses données personnelles disparaissent
des applications, mais **son historique reste** : transactions, factures, cotisations, dons, ordres,
demandes de support, publications, notations… restent liés à un compte « Compte supprimé », sans
nom, e-mail, téléphone ni connexion possible. Les comptes ne sont plus supprimés : ils sont
**anonymisés**, ce qui évite les liaisons ON DELETE qui effaçaient ou détachaient l'historique.

Deux façons de le demander, qui font exactement la même chose :
- **sur le portail** : Mon profil > Supprimer mon compte (le compte du portail est supprimé, et
  chaque application anonymise sa copie) ;
- **dans une application** : « Supprimer mon compte » (communauté, service client, Édifice) ou
  « Supprimer mes données personnelles » (espace membre de l'association, espace investisseur).

Rien de ceci n'a été exécuté sur les bases réelles : tout est prêt, à déployer dans l'ordre ci-dessous.
Tout a été testé sur une copie locale de chaque base (PGlite) et les 8 applications compilent.

## Ce que la loi oblige à garder (choix retenu : « minimum légal »)

Ce qui n'est pas une obligation légale est effacé tout de suite, au clic. L'identité que la loi
oblige à garder reste, marquée « Suppression demandée », puis est **anonymisée automatiquement** à
la fin du délai par la tâche quotidienne :

| Application | Gardé au clic (minimum légal) | Anonymisé automatiquement |
|---|---|---|
| Association | Nom, prénom, société, n° d'entreprise, adresse de la fiche d'adhérent ; cotisations, paiements ; dons et factures avec l'identité recopiée à leur émission (reçus fiscaux) | Le 31 décembre de l'année de la dernière pièce (ou de la demande) + N ans |
| Actionnariat (personne physique) | Identité, adresse, n° national, IBAN, dossier KYC et ses pièces ; registre des actionnaires, ordres, pièces commerciales, paiements | Jamais tant que la personne détient des actions ; ensuite le 31 décembre de l'année du dernier mouvement ou de la dernière pièce + N ans |
| RH | Le dossier du personnel (fiche, contrats, paie, absences, notes de frais, documents) | Par la règle déjà présente dans l'application (« Dossiers des anciens collaborateurs ») |

N = réglage `rgpd_conservation_annees` (table `settings` de l'association et de l'actionnariat),
**10 ans par défaut. À faire confirmer par votre comptable ou votre avocat** (comptabilité belge,
reçus fiscaux, lutte contre le blanchiment) ; pour changer :
`update settings set value = '7' where key = 'rgpd_conservation_annees';`

Sans aucune pièce à conserver (simple prospect, adhérent sans cotisation…), la fiche est anonymisée
entièrement tout de suite.

## Ce que fait chaque application

Dans toutes les applications :
- le compte est **gardé et vidé** : e-mail `supprime-<n°>@compte-supprime.invalid`, nom « Compte
  supprimé », téléphone, profil, mot de passe, double authentification effacés, accès fermé ;
- e-mails envoyés au compte, compteurs anti-abus, sessions et jetons sont supprimés ;
- les journaux d'audit et l'historique des données **gardent leurs lignes**, mais l'identité y est
  remplacée par « Compte supprimé #n° », l'adresse IP est effacée, et l'historique ne garde que des
  champs sans donnée personnelle. Ces journaux restent en ajout seul (modifiables seulement pendant
  l'anonymisation ; la suppression de lignes reste toujours refusée) ;
- une ligne `rgpd.anonymisation` est ajoutée au journal d'audit, sans donnée personnelle
  (`origine` : `portail`, `compte`, `espace`, `demande` ou `conservation`).

| Application (code `PORTAL_APP_CODE`) | Gardé (sous « Compte supprimé ») | Effacé |
|---|---|---|
| Communauté (`communaute`) | Publications, commentaires, messages, réactions, inscriptions aux événements | Profil, favoris, notifications reçues ; nom retiré des notifications des autres ; retirée de la carte |
| Service client (`service_clients`) | Demandes, messages, historique des demandes | Coordonnées des demandes (nom, e-mail, téléphone, organisation, page, environnement) ; pièces jointes déposées par la personne sur ses demandes (base et stockage) |
| Édifice (`gestion_construction`) | Offres, contrats, notations, décisions, projets (tous les rôles, y compris entreprise) | Nom recopié dans l'historique des offres et consultations ; entreprise restée sans compte actif signalée (`company.no_user_left`) |
| RH (`rh`) | Évaluations d'entretiens, validations ; dossier du personnel intact (minimum légal) | Compte de connexion ; nom dans l'historique des candidatures |
| Bibliothèque (`bibliotheque`) | Éléments et fichiers déposés, journal des consultations | Accès, groupes, abonnements, favoris |
| Transcriptions (`transcriptions`) | Documents déposés, historique des lectures | — |
| Association (`association`) | Minimum légal (tableau du haut) | E-mail, téléphones, date de naissance, n° national, IBAN, notes, champs personnalisés, étiquettes, consentements, inscriptions aux événements, e-mails envoyés ; plus tard tout le reste et les documents de la fiche |
| Actionnariat (`actionnariat`) | Minimum légal (tableau du haut). Société (personne morale) : fiche intacte | E-mail, téléphones, site, notes, champs personnalisés, étiquettes, newsletter, coordonnées des contacts, e-mails envoyés ; demandes de souscription ouvertes annulées ; pour une société, seule la fiche contact de la personne. Plus tard : identité, KYC (réponses et pièces), IP et IBAN des ordres |

L'association et la société sont **prévenues par e-mail** (adresse `org_email` des réglages), avec la
date de fin de conservation.

Les demandes déjà faites avec l'ancien bouton « Demander la suppression de mes données » (association,
actionnariat) sont reprises par la première tâche quotidienne après le déploiement : compte anonymisé,
fiche réduite au minimum légal ou anonymisée.

## Liaisons ON DELETE contrôlées

Les liaisons qui effaçaient (CASCADE) ou détachaient (SET NULL) des pièces à garder passent en
**RESTRICT** : la base refuse désormais de supprimer la fiche ; on l'anonymise.

| Application | Liaison | Avant | Après |
|---|---|---|---|
| Édifice | `bid_scores.evaluator_id` → `users` (notations d'offres) | CASCADE | RESTRICT |
| Association | `subscriptions.member_id` → `members` | CASCADE | RESTRICT |
| Association | `donations`, `invoices`, `payments`, `payment_requests` `.member_id` → `members` | SET NULL | RESTRICT |
| Actionnariat | `kyc_submissions.third_party_id` → `third_parties` | CASCADE | RESTRICT |
| Actionnariat | `payments`, `payment_requests` `.third_party_id` → `third_parties` | SET NULL | RESTRICT |

Déjà protégées, sans changement : actionnariat (mouvements du registre, ordres, pièces commerciales,
interventions), RH (le déclencheur `employees_before_delete` refuse de supprimer un collaborateur
entré en fonction, sous contrat signé ou avec de la paie). Les autres liaisons vers `users`
(CASCADE sur favoris, sessions, réactions… ; SET NULL sur les auteurs) ne jouent plus pour une
demande d'effacement, puisque le compte n'est plus supprimé ; elles ne servent qu'aux suppressions
faites par un administrateur (voir Points d'attention). Dans l'association, « Supprimer la demande »
(adhésion en brouillon) refuse maintenant aussi une fiche qui a un don ou une facture.

## Fonctionnement de la propagation depuis le portail

1. `supprimer_mon_compte` (et toute suppression dans `auth.users`) note dans
   `public.comptes_supprimes` l'empreinte SHA-256 de l'adresse e-mail et la date (180 jours), rien d'autre.
2. Chaque application lit cette liste avec sa propre clé secrète (`PORTAL_DELETION_KEY`), par
   `comptes_supprimes_pour_app`, et anonymise ses comptes de même empreinte **créés avant** la
   suppression, par sa fonction SQL `effacer_compte_portail` (= `anonymiser_compte(…, 'portail')`).
3. Quand : tout de suite (le portail appelle `POST /sso/suppression-portail` sur chaque application
   branchée, sans données) et chaque nuit (`/taches/quotidiennes`, qui rattrape tout oubli).

## Déploiement, dans l'ordre

### 1. Base du portail (Supabase du portail > SQL Editor)

Prérequis : `supabase/migrations/20261213_coordonnees_suppression.sql` déjà exécuté.
Exécuter **`supabase/migrations/20261214_propagation_suppression.sql`** (ré-exécutable), puis vérifier :

```sql
select tgname from pg_trigger where tgname = 'trg_noter_compte_supprime';
```

### 2. Une clé par application (SQL Editor du portail, puis Vercel)

Avec **exactement** la valeur de `PORTAL_APP_CODE` de l'application dans Vercel ; sans variable, la
valeur par défaut du code déployé : `communaute`, `service-client`, `edifice`, `rh`, `bibliotheque`,
`transcriptions`, `association`, `actionnariat` (les copies locales du service client et d'Édifice,
pas encore envoyées, la changent en `service_clients` et `gestion_construction`) :

```sql
select public.creer_cle_suppression('communaute');
```

Copier la clé (64 caractères, affichée une seule fois) dans Vercel > projet de l'application >
Settings > Environment Variables > `PORTAL_DELETION_KEY` (Production).

### 3. Code des applications (fusionner les PR, puis Vercel redéploie)

Une PR par dépôt, branche `feat/anonymisation-rgpd`, préparée sur la branche `main` du 18/12 (elle ne
contient que cette modification ; les autres chantiers des copies locales n’y sont pas) :

| Application | PR |
|---|---|
| Communauté | [Xavier4269/communaute#7](https://github.com/Xavier4269/communaute/pull/7) |
| Service client | [Xavier4269/service-client#21](https://github.com/Xavier4269/service-client/pull/21) |
| Édifice | [Xavier4269/gestion-construction#7](https://github.com/Xavier4269/gestion-construction/pull/7) |
| RH | [Xavier4269/rh#6](https://github.com/Xavier4269/rh/pull/6) |
| Bibliothèque (dépôt « replays ») | [Xavier4269/replays#4](https://github.com/Xavier4269/replays/pull/4) |
| Transcriptions | à créer (dépôt loan42/lecturedocssansouvrir, branche `feat/anonymisation-rgpd`) |
| Association | à créer (dépôt loan42/asbl, branche `feat/anonymisation-rgpd`) |
| Actionnariat | [Xavier4269/Actionnariat#13](https://github.com/Xavier4269/Actionnariat/pull/13) |

Chaque PR contient l’ancienne et la nouvelle migration (la nouvelle remplace la fonction de
l’ancienne) ; elles s’appliquent toutes seules au déploiement (`npm run migrate`), dans l’ordre des numéros.

### 4. Portail (fusionner la PR du dépôt plateforme)

Elle contient `index.html` (appel des applications après la suppression), cette note et
`supabase/migrations/20261214_propagation_suppression.sql` (à exécuter à l'étape 1 ; le prérequis
`20261213_coordonnees_suppression.sql` n'est pas sur GitHub). Aucun texte d'interface nouveau : pas
de traduction à ajouter.

### 5. Vérifier

1. Sur le portail, créer un compte d'essai, ouvrir chaque application par le portail, puis le supprimer.
2. Dans chaque application, le compte apparaît sous « Compte supprimé », fermé, et le journal d'audit
   contient `rgpd.anonymisation`.
3. Dans le SQL Editor du portail, chaque application a lu la liste :
   `select app, cree_le, derniere_lecture from public.apps_cles_suppression order by app;`
4. La réponse de `/taches/quotidiennes` indique `portail` (`{"erased": n}`, `{"disabled": true}` sans
   clé, `{"error": "..."}`) et, pour l'association et l'actionnariat, `rgpd` (`{"anonymisees": n}`).

## Points d'attention

- **Lien par l'adresse e-mail** : un compte de l'application créé avant la suppression avec la même
  adresse (même un ancien compte local) est anonymisé.
- **Dernier administrateur** : si l'administrateur d'une application supprime son compte du portail,
  son compte dans l'application est fermé. En recréer un avec `npm run create-admin`.
- **Applications non prévenues tout de suite** : RH et Bibliothèque n'ont pas d'adresse dans
  `CONFIG.apps` du portail ; leur tâche quotidienne fait l'anonymisation (dès que la clé est posée).
- **Boutique (`boutique`, mlm-sans-crown-demo)** : branchée au portail (`sso: true`), elle recevra
  l'appel mais ne le gère pas encore (erreur 404 ignorée) ; ses données ne sont pas anonymisées.
  Chantier à part.
- **Suppressions par un administrateur** (communauté et bibliothèque « Supprimer le compte »,
  association « Supprimer la demande » d'une adhésion en brouillon, RH « Annuler l'embauche ») :
  inchangées, elles suppriment toujours ; les nouvelles liaisons RESTRICT empêchent seulement d'effacer
  des pièces à garder.
- **Application hors ligne plus de 180 jours** : les traces du portail s'effacent après 180 jours.
