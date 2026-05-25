# ✈️ AeroTunis — Modernisation du Système d'Information Oracle

![Oracle](https://img.shields.io/badge/Oracle-Database-F80000?style=for-the-badge&logo=oracle&logoColor=white)
![PL/SQL](https://img.shields.io/badge/PL%2FSQL-Triggers%20%26%20Procedures-blue?style=for-the-badge)
![Status](https://img.shields.io/badge/Status-Terminé-success?style=for-the-badge)

> Mini-projet universitaire — Module : Administration des SGBD  
> Encadrant : Dr. L. BAATI

---

## 📋 Description

Ce projet modernise la base de données d'un aéroport fictif **AeroTunis** en y intégrant :
- 🔐 Des règles de **sécurité renforcée** (profils, mots de passe, audit)
- ⚙️ Une **logique métier automatisée** via des triggers et procédures PL/SQL
- 🛡️ Une **gestion robuste des incidents** avec messages d'erreur personnalisés

---

## 🗂️ Structure du projet

```
AeroTunis-Oracle-SGBD/
│
├── aeroport_setup.sql          # Script de base : tables, séquences, données
├── mini_projet_aerotunis.sql   # Solution complète du mini-projet
└── README.md                   # Documentation
```

---

## 🏗️ Schéma de la base de données

| Table | Description |
|---|---|
| `PILOTE` | Informations des pilotes (nom, salaire, adresse…) |
| `VOL` | Vols programmés (départ, arrivée, horaires, avion, pilote) |
| `AVION` | Flotte d'avions (nom, capacité) |
| `DEFPILOTE` | Affectations secondaires des pilotes |
| `HIST_SALAIRES` | *(créée par le projet)* Historique des modifications de salaires |
| `AEROPORT_VALIDE` | *(créée par le projet)* Référentiel des destinations valides |
| `RESERVATION` | *(créée par le projet)* Réservations passagers par vol |

---

## ✅ Fonctionnalités implémentées

### 🔐 Étape 2 — Sécurité et Contrôle d'Accès

| Règle | Implémentation |
|---|---|
| Changement de mot de passe tous les 30 jours | `CREATE PROFILE profil_admin` → `PASSWORD_LIFE_TIME 30` |
| Verrouillage après 3 tentatives échouées | `FAILED_LOGIN_ATTEMPTS 3` dans les profils |
| Audit de lecture sur `V_VOLS_DETAIL` | `AUDIT SELECT ON aeroport.v_vols_detail BY ACCESS` |

---

### ⚙️ Étape 3 — Logique Métier PL/SQL

| # | Règle | Objet Oracle |
|---|---|---|
| 3.1 | Empêche l'affectation d'un pilote en cas de chevauchement horaire | Trigger `TRG_DISPONIBILITE_PILOTE` |
| 3.2 | Calcule les primes mensuelles selon les heures de vol (grille 3% → 12%) | Procédure `CALC_PRIMES_MENSUELLES` |
| 3.3 | Journalise silencieusement chaque modification de salaire | Trigger `TRG_LOG_SALAIRE` + Table `HIST_SALAIRES` |
| 3.4 | Génère un rapport de performance par appareil avec taux de remplissage | Procédure `RAPPORT_PERFORMANCE_AVIONS` |
| 3.5 | Valide la durée minimale (≥ 30 min) et la destination d'un vol | Trigger `TRG_VALIDATION_VOL` |
| 3.6 | Bloque toute modification de la table PILOTE le week-end | Trigger `TRG_FERMETURE_WEEKEND_PILOTE` |

---

### 🛡️ Étape 4 — Gestion des Incidents et Robustesse

| # | Règle | Objet Oracle |
|---|---|---|
| 4.1 | Annule l'affectation d'un avion si la capacité est dépassée | Trigger `TRG_CAPACITE_AVION` |
| 4.2 | Force l'utilisation de `SEQ_PILOTE` pour tout nouvel ajout | Trigger `TRG_SEQ_PILOTE` |
| 4.3 | Refuse la suppression d'un vol si des affectations DEFPILOTE existent | Procédure `SUPPRIMER_VOL_SECURISE` |

---

## 🚀 Installation et Exécution

### Prérequis
- Oracle Database 11g / 12c / 19c / 21c
- SQL*Plus ou [SQL Developer](https://www.oracle.com/database/sqldeveloper/technologies/download/)

### Étapes

**1. Créer la base de données initiale** (connecté en `SYS AS SYSDBA`) :
```sql
@aeroport_setup.sql
```

**2. Exécuter la solution du projet** (connecté en `AEROPORT`) :
```sql
CONNECT aeroport/"Aer0p0rt#"
@mini_projet_aerotunis.sql
```

**3. Vérifier les résultats dans l'onglet "Sortie script"** :
```
[3.1-OK]  VOL AF999 inséré OK (pilote disponible)
[3.1-ERR] OK — Erreur attendue capturée : CONFLIT HORAIRE
[3.3-OK]  Modification de salaire journalisée
[4.1-ERR] OK — DÉPASSEMENT CAPACITÉ bien bloqué
...
```

> 💡 Les lignes `[ERR]` sont des **succès** : elles prouvent que les triggers bloquent correctement les opérations interdites.

---

## 💡 Concepts Oracle utilisés

```
✔ CREATE PROFILE / ALTER USER          → Sécurité des comptes
✔ AUDIT SELECT                         → Traçabilité des accès
✔ TRIGGER BEFORE / AFTER               → Automatisation des règles métier
✔ RAISE_APPLICATION_ERROR              → Messages d'erreur personnalisés
✔ Procédures stockées PL/SQL           → Logique métier réutilisable
✔ Curseurs explicites / FOR LOOP       → Traitement de données
✔ SEQUENCE / IDENTITY                  → Intégrité des clés primaires
✔ EXCEPTION handling                   → Robustesse et gestion des erreurs
✔ SYS_CONTEXT / USER                   → Traçabilité des auteurs
```

---

## 🧪 Journal de tests

Chaque règle est testée avec deux scénarios :

| Test | Scénario | Résultat attendu |
|---|---|---|
| 3.1 | Pilote libre sur le créneau | ✅ Insertion acceptée |
| 3.1 | Pilote déjà occupé (chevauchement) | ❌ Erreur `-20010` |
| 3.3 | Modification du salaire | ✅ Ligne insérée dans `HIST_SALAIRES` |
| 3.5 | Vol de 20 min | ❌ Erreur `-20020` (durée < 30 min) |
| 3.5 | Destination inconnue | ❌ Erreur `-20021` (destination invalide) |
| 4.1 | ATR72 (70 pax) sur vol avec 380 réservations | ❌ Erreur `-20040` |
| 4.2 | INSERT avec PILNO manuel (9999) | ✅ Remplacé par `SEQ_PILOTE` |
| 4.3 | Suppression d'un vol avec affectations | ❌ Erreur `-20051` |

---

## 👤 Auteur

**Zakaria ben Mohamed**  
Étudiant en Informatique de gestion— ISGT  
📧 [benmohamedzakaria50@.com]  

---

## 📄 Licence

Projet académique — usage éducatif uniquement.
