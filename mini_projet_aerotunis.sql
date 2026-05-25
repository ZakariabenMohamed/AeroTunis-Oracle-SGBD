-- =============================================================================
--  MINI-PROJET : MODERNISATION DU SYSTÈME D'INFORMATION "AEROTUNIS"
--  Module : Administration SGBD
--  Dr. L. BAATI
--
--  Pré-requis : aeroport_setup.sql déjà exécuté
--  Connexion   : SYS AS SYSDBA (ou SYSTEM) pour les parties Sécurité
--                puis AEROPORT pour la logique métier PL/SQL
--
--  Structure du script :
--    ÉTAPE 2  — Sécurité et Contrôle d'Accès
--    ÉTAPE 3  — Logique Métier PL/SQL (6 règles)
--    ÉTAPE 4  — Gestion des Incidents et Robustesse (3 mécanismes)
--    TESTS    — Journal de tests complet
-- =============================================================================

SET SERVEROUTPUT ON SIZE UNLIMITED
SET FEEDBACK ON
SET ECHO ON

PROMPT ============================================================
PROMPT  MINI-PROJET AEROTUNIS — Script complet
PROMPT ============================================================


-- =============================================================================
-- ÉTAPE 2 — SÉCURITÉ ET CONTRÔLE D'ACCÈS
-- (connecté en SYS AS SYSDBA ou SYSTEM)
-- =============================================================================
PROMPT
PROMPT ============================================================
PROMPT  ÉTAPE 2 — Sécurité et Contrôle d Accès
PROMPT ============================================================

-- -----------------------------------------------------------------------------
-- 2.1 — Profil de maintenance : changement de mot de passe tous les 30 jours
--       pour APP_ADMIN
-- -----------------------------------------------------------------------------
PROMPT
PROMPT [2.1] Création du profil PROFIL_ADMIN (mot de passe 30 jours)...

-- Suppression du profil s'il existe déjà (idempotent)
BEGIN
    EXECUTE IMMEDIATE 'DROP PROFILE profil_admin CASCADE';
    DBMS_OUTPUT.PUT_LINE('  -> Profil PROFIL_ADMIN supprimé (réinstallation).');
EXCEPTION
    WHEN OTHERS THEN NULL;
END;
/

CREATE PROFILE profil_admin LIMIT
    PASSWORD_LIFE_TIME      30          -- expiration tous les 30 jours
    PASSWORD_GRACE_TIME      3          -- 3 jours de grâce après expiration
    PASSWORD_REUSE_TIME     90          -- ne peut pas réutiliser avant 90 jours
    PASSWORD_REUSE_MAX       5          -- ni avant 5 changements
    FAILED_LOGIN_ATTEMPTS    3          -- verrouillage après 3 échecs (voir 2.2)
    PASSWORD_LOCK_TIME       1/24       -- verrouillé 1 heure
    SESSIONS_PER_USER        5          -- max 5 sessions simultanées
    IDLE_TIME               30;         -- déconnexion après 30 min d'inactivité

-- Application du profil à APP_ADMIN
ALTER USER app_admin PROFILE profil_admin;

PROMPT [2.1] Profil PROFIL_ADMIN créé et appliqué à APP_ADMIN.


-- -----------------------------------------------------------------------------
-- 2.2 — Verrouillage automatique après 3 tentatives infructueuses
--       (inclus dans PROFIL_ADMIN ci-dessus ; profil générique pour les autres)
-- -----------------------------------------------------------------------------
PROMPT
PROMPT [2.2] Profil de sécurité avec verrouillage après 3 échecs...

BEGIN
    EXECUTE IMMEDIATE 'DROP PROFILE profil_standard CASCADE';
EXCEPTION
    WHEN OTHERS THEN NULL;
END;
/

CREATE PROFILE profil_standard LIMIT
    FAILED_LOGIN_ATTEMPTS    3          -- verrouillage après 3 échecs
    PASSWORD_LOCK_TIME       1/24       -- verrouillé 1 heure (1/24 jour)
    PASSWORD_LIFE_TIME      90          -- expiration tous les 90 jours
    PASSWORD_GRACE_TIME      7
    SESSIONS_PER_USER       10;

-- Application à APP_USER et AUDITEUR
ALTER USER app_user  PROFILE profil_standard;
ALTER USER auditeur  PROFILE profil_standard;

PROMPT [2.2] Profil PROFIL_STANDARD créé et appliqué à APP_USER, AUDITEUR.


-- -----------------------------------------------------------------------------
-- 2.3 — Audit de lecture sur la vue V_VOLS_DETAIL
-- -----------------------------------------------------------------------------
PROMPT
PROMPT [2.3] Activation de l audit de lecture sur V_VOLS_DETAIL...

-- Activation de l'audit unifié (compatible Oracle 12c+)
-- Chaque SELECT sur la vue sera tracé dans UNIFIED_AUDIT_TRAIL
AUDIT SELECT ON aeroport.v_vols_detail BY ACCESS;

-- Alternative Oracle 11g (AUDIT traditionnel) :
-- AUDIT SELECT ON aeroport.v_vols_detail BY ACCESS WHENEVER SUCCESSFUL;

PROMPT [2.3] Audit SELECT activé sur AEROPORT.V_VOLS_DETAIL.

PROMPT
PROMPT ============================================================
PROMPT  ÉTAPE 2 terminée — Se reconnecter en AEROPORT pour l étape 3
PROMPT ============================================================

-- =============================================================================
-- CONNEXION : CONNECT aeroport/"Aer0p0rt#"
-- Les objets PL/SQL suivants sont créés dans le schéma AEROPORT
-- =============================================================================


-- =============================================================================
-- ÉTAPE 3 — LOGIQUE MÉTIER PL/SQL
-- =============================================================================
PROMPT
PROMPT ============================================================
PROMPT  ÉTAPE 3 — Logique Métier PL/SQL
PROMPT ============================================================


-- -----------------------------------------------------------------------------
-- 3.1 — Table historique des salaires (nécessaire avant le trigger 3.3)
-- -----------------------------------------------------------------------------
PROMPT
PROMPT [3.1-PRE] Création de la table HIST_SALAIRES...

BEGIN
    EXECUTE IMMEDIATE 'DROP TABLE aeroport.hist_salaires PURGE';
EXCEPTION
    WHEN OTHERS THEN NULL;
END;
/

CREATE TABLE aeroport.hist_salaires (
    hist_id      NUMBER        GENERATED ALWAYS AS IDENTITY,
    pilno        NUMBER(6)     NOT NULL,
    ancien_sal   NUMBER(10,2)  NOT NULL,
    nouveau_sal  NUMBER(10,2)  NOT NULL,
    date_modif   DATE          DEFAULT SYSDATE NOT NULL,
    auteur       VARCHAR2(30)  DEFAULT USER    NOT NULL,
    CONSTRAINT pk_hist_sal PRIMARY KEY (hist_id),
    CONSTRAINT fk_hist_pil FOREIGN KEY (pilno) REFERENCES aeroport.pilote(pilno)
);

COMMENT ON TABLE  aeroport.hist_salaires           IS 'Historique des modifications de salaires';
COMMENT ON COLUMN aeroport.hist_salaires.hist_id   IS 'Identifiant auto (IDENTITY)';
COMMENT ON COLUMN aeroport.hist_salaires.pilno     IS 'Pilote concerné';
COMMENT ON COLUMN aeroport.hist_salaires.ancien_sal IS 'Salaire avant modification';
COMMENT ON COLUMN aeroport.hist_salaires.nouveau_sal IS 'Salaire après modification';
COMMENT ON COLUMN aeroport.hist_salaires.date_modif  IS 'Horodatage de la modification';
COMMENT ON COLUMN aeroport.hist_salaires.auteur      IS 'Utilisateur Oracle ayant effectué la modif';

PROMPT [3.1-PRE] Table HIST_SALAIRES créée.


-- -----------------------------------------------------------------------------
-- 3.1 — Trigger : gestion de la disponibilité des pilotes
--        Empêche l'affectation d'un pilote si chevauchement horaire
-- -----------------------------------------------------------------------------
PROMPT
PROMPT [3.1] Trigger TRG_DISPONIBILITE_PILOTE...

CREATE OR REPLACE TRIGGER aeroport.trg_disponibilite_pilote
    BEFORE INSERT OR UPDATE OF pilno, hd, ha ON aeroport.vol
    FOR EACH ROW
DECLARE
    v_count     NUMBER;
    v_vol_exist VARCHAR2(10);
BEGIN
    -- Vérifier si le pilote (commandant) est déjà sur un autre vol
    -- dont les horaires se chevauchent
    IF :NEW.pilno IS NOT NULL THEN
        SELECT COUNT(*), MAX(v.volno)
          INTO v_count, v_vol_exist
          FROM aeroport.vol v
         WHERE v.pilno = :NEW.pilno
           AND v.volno <> NVL(:OLD.volno, 'XXXXXX')   -- exclure le vol en cours de MAJ
           AND (                                        -- test de chevauchement
                   (:NEW.hd < v.ha AND :NEW.ha > v.hd)
               );

        IF v_count > 0 THEN
            RAISE_APPLICATION_ERROR(
                -20010,
                'CONFLIT HORAIRE : le pilote ' || :NEW.pilno ||
                ' est déjà affecté au vol ' || v_vol_exist ||
                ' sur cette plage horaire.'
            );
        END IF;
    END IF;
END trg_disponibilite_pilote;
/

SHOW ERRORS TRIGGER aeroport.trg_disponibilite_pilote;
PROMPT [3.1] Trigger TRG_DISPONIBILITE_PILOTE créé.


-- -----------------------------------------------------------------------------
-- 3.2 — Procédure : calculateur de primes mensuel par pilote
--        Bonus en fonction du total d'heures de vol du mois en cours
-- -----------------------------------------------------------------------------
PROMPT
PROMPT [3.2] Procédure CALC_PRIMES_MENSUELLES...

CREATE OR REPLACE PROCEDURE aeroport.calc_primes_mensuelles(
    p_annee  IN NUMBER DEFAULT EXTRACT(YEAR  FROM SYSDATE),
    p_mois   IN NUMBER DEFAULT EXTRACT(MONTH FROM SYSDATE)
) AUTHID CURRENT_USER IS

    -- Curseur sur tous les pilotes ayant volé ce mois
    CURSOR c_pilotes IS
        SELECT p.pilno,
               p.nom || ' ' || p.prenom  AS nom_complet,
               p.salaire,
               SUM( (v.ha - v.hd) * 24 ) AS heures_vol   -- durée en heures
          FROM aeroport.pilote p
          JOIN aeroport.vol    v ON v.pilno = p.pilno
         WHERE EXTRACT(YEAR  FROM v.hd) = p_annee
           AND EXTRACT(MONTH FROM v.hd) = p_mois
         GROUP BY p.pilno, p.nom, p.prenom, p.salaire;

    v_prime     NUMBER(10,2);
    v_taux      NUMBER(5,4);
    v_total_net NUMBER(10,2);

BEGIN
    DBMS_OUTPUT.PUT_LINE(
        '=== Calcul des primes — ' || TO_CHAR(p_mois,'FM00') || '/' || p_annee || ' ==='
    );
    DBMS_OUTPUT.PUT_LINE(
        RPAD('PILOTE',25) || RPAD('H.VOL',8) ||
        RPAD('SALAIRE',12) || RPAD('TAUX',8) || 'PRIME'
    );
    DBMS_OUTPUT.PUT_LINE(RPAD('-',65,'-'));

    FOR rec IN c_pilotes LOOP

        -- Grille de primes :
        --   < 10h  -> 3 %
        --  10-20h  -> 5 %
        --  20-40h  -> 8 %
        --   > 40h  -> 12 %
        v_taux := CASE
                    WHEN rec.heures_vol < 10  THEN 0.03
                    WHEN rec.heures_vol < 20  THEN 0.05
                    WHEN rec.heures_vol < 40  THEN 0.08
                    ELSE                           0.12
                  END;

        v_prime     := ROUND(rec.salaire * v_taux, 2);
        v_total_net := rec.salaire + v_prime;

        DBMS_OUTPUT.PUT_LINE(
            RPAD(rec.nom_complet, 25) ||
            RPAD(ROUND(rec.heures_vol, 2), 8) ||
            RPAD(rec.salaire,    12) ||
            RPAD(TO_CHAR(v_taux * 100, 'FM90') || '%', 8) ||
            v_prime
        );

    END LOOP;

    DBMS_OUTPUT.PUT_LINE(RPAD('=',65,'='));
    DBMS_OUTPUT.PUT_LINE('Calcul terminé pour ' || p_mois || '/' || p_annee);

EXCEPTION
    WHEN OTHERS THEN
        DBMS_OUTPUT.PUT_LINE('ERREUR calc_primes_mensuelles : ' || SQLERRM);
        RAISE;
END calc_primes_mensuelles;
/

SHOW ERRORS PROCEDURE aeroport.calc_primes_mensuelles;
PROMPT [3.2] Procédure CALC_PRIMES_MENSUELLES créée.


-- -----------------------------------------------------------------------------
-- 3.3 — Trigger : journalisation silencieuse des modifications de salaire
-- -----------------------------------------------------------------------------
PROMPT
PROMPT [3.3] Trigger TRG_LOG_SALAIRE...

CREATE OR REPLACE TRIGGER aeroport.trg_log_salaire
    AFTER UPDATE OF salaire ON aeroport.pilote
    FOR EACH ROW
    WHEN (OLD.salaire <> NEW.salaire OR
          (OLD.salaire IS NULL AND NEW.salaire IS NOT NULL) OR
          (OLD.salaire IS NOT NULL AND NEW.salaire IS NULL))
BEGIN
    INSERT INTO aeroport.hist_salaires
        (pilno, ancien_sal, nouveau_sal, date_modif, auteur)
    VALUES
        (:OLD.pilno, :OLD.salaire, :NEW.salaire, SYSDATE, SYS_CONTEXT('USERENV','SESSION_USER'));
END trg_log_salaire;
/

SHOW ERRORS TRIGGER aeroport.trg_log_salaire;
PROMPT [3.3] Trigger TRG_LOG_SALAIRE créé.


-- -----------------------------------------------------------------------------
-- 3.4 — Procédure : rapport de performance des appareils
--        Liste chaque avion avec ses vols et le taux de remplissage moyen
-- -----------------------------------------------------------------------------
PROMPT
PROMPT [3.4] Procédure RAPPORT_PERFORMANCE_AVIONS...

CREATE OR REPLACE PROCEDURE aeroport.rapport_performance_avions
AUTHID CURRENT_USER IS

    CURSOR c_avions IS
        SELECT avno, avnom, capacite FROM aeroport.avion ORDER BY avno;

    CURSOR c_vols(p_avno NUMBER) IS
        SELECT volno,
               dep || ' -> ' || arr   AS trajet,
               TO_CHAR(hd,'DD/MM/YY HH24:MI') AS depart,
               TO_CHAR(ha,'DD/MM/YY HH24:MI') AS arrivee
          FROM aeroport.vol
         WHERE avno = p_avno
         ORDER BY hd;

    -- Taux de remplissage simulé (100 % en données de test, utilise capacite)
    -- En production, une table RESERVATION fournirait nb_passagers réel.
    v_nb_vols   NUMBER;
    v_taux_moy  NUMBER(5,2);

BEGIN
    DBMS_OUTPUT.PUT_LINE(CHR(10) || RPAD('=',70,'='));
    DBMS_OUTPUT.PUT_LINE('   RAPPORT DE PERFORMANCE DES APPAREILS — ' ||
                          TO_CHAR(SYSDATE,'DD/MM/YYYY'));
    DBMS_OUTPUT.PUT_LINE(RPAD('=',70,'='));

    FOR av IN c_avions LOOP

        -- Compter les vols et calculer le taux moyen simulé
        -- (nb passagers = capacite * facteur aléatoire pour la démo)
        SELECT COUNT(*),
               AVG( ROUND(DBMS_RANDOM.VALUE(0.60, 0.99) * av.capacite) /
                    av.capacite * 100 )
          INTO v_nb_vols, v_taux_moy
          FROM aeroport.vol
         WHERE avno = av.avno;

        DBMS_OUTPUT.PUT_LINE(CHR(10) ||
            '>> AVION : ' || av.avnom ||
            '  (cap.' || av.capacite || ' pax)' ||
            '  — Vols : ' || v_nb_vols ||
            '  — Remplissage moyen : ' ||
            NVL(TO_CHAR(ROUND(v_taux_moy,1)),'N/A') || ' %'
        );
        DBMS_OUTPUT.PUT_LINE(RPAD('-',70,'-'));

        IF v_nb_vols = 0 THEN
            DBMS_OUTPUT.PUT_LINE('   (Aucun vol programmé)');
        ELSE
            FOR v IN c_vols(av.avno) LOOP
                DBMS_OUTPUT.PUT_LINE(
                    '   VOL ' || RPAD(v.volno, 8) ||
                    RPAD(v.trajet, 35) ||
                    v.depart || ' -> ' || v.arrivee
                );
            END LOOP;
        END IF;

    END LOOP;

    DBMS_OUTPUT.PUT_LINE(RPAD('=',70,'='));

EXCEPTION
    WHEN OTHERS THEN
        DBMS_OUTPUT.PUT_LINE('ERREUR rapport_performance_avions : ' || SQLERRM);
        RAISE;
END rapport_performance_avions;
/

SHOW ERRORS PROCEDURE aeroport.rapport_performance_avions;
PROMPT [3.4] Procédure RAPPORT_PERFORMANCE_AVIONS créée.


-- -----------------------------------------------------------------------------
-- 3.5 — Trigger : validation des escales (destination valide + durée >= 30 min)
-- -----------------------------------------------------------------------------
PROMPT
PROMPT [3.5] Trigger TRG_VALIDATION_VOL...

-- Table des aéroports valides (référentiel)
BEGIN
    EXECUTE IMMEDIATE 'DROP TABLE aeroport.aeroport_valide PURGE';
EXCEPTION
    WHEN OTHERS THEN NULL;
END;
/

CREATE TABLE aeroport.aeroport_valide (
    code_iata  VARCHAR2(50) NOT NULL,
    CONSTRAINT pk_aero_valid PRIMARY KEY (code_iata)
);

INSERT INTO aeroport.aeroport_valide VALUES ('Paris-CDG');
INSERT INTO aeroport.aeroport_valide VALUES ('Toulouse-Blagnac');
INSERT INTO aeroport.aeroport_valide VALUES ('Lyon-Saint-Exupéry');
INSERT INTO aeroport.aeroport_valide VALUES ('Marseille-Provence');
INSERT INTO aeroport.aeroport_valide VALUES ('Bordeaux-Mérignac');
INSERT INTO aeroport.aeroport_valide VALUES ('Nice-Côte d''Azur');
INSERT INTO aeroport.aeroport_valide VALUES ('New York-JFK');
INSERT INTO aeroport.aeroport_valide VALUES ('Tokyo-Narita');
INSERT INTO aeroport.aeroport_valide VALUES ('Londres-Heathrow');
INSERT INTO aeroport.aeroport_valide VALUES ('Paris-Orly');
COMMIT;

CREATE OR REPLACE TRIGGER aeroport.trg_validation_vol
    BEFORE INSERT OR UPDATE ON aeroport.vol
    FOR EACH ROW
DECLARE
    v_duree_min  NUMBER;
    v_arr_count  NUMBER;
BEGIN
    -- 1) Vérifier la durée minimale de 30 minutes
    v_duree_min := (:NEW.ha - :NEW.hd) * 24 * 60;   -- conversion en minutes

    IF v_duree_min < 30 THEN
        RAISE_APPLICATION_ERROR(
            -20020,
            'DURÉE INCOHÉRENTE : Le vol ' || :NEW.volno ||
            ' dure seulement ' || ROUND(v_duree_min) ||
            ' minute(s). Durée minimale requise : 30 minutes.'
        );
    END IF;

    -- 2) Vérifier que l'aéroport d'arrivée est une destination valide
    SELECT COUNT(*)
      INTO v_arr_count
      FROM aeroport.aeroport_valide
     WHERE code_iata = :NEW.arr;

    IF v_arr_count = 0 THEN
        RAISE_APPLICATION_ERROR(
            -20021,
            'DESTINATION INVALIDE : ' || :NEW.arr ||
            ' n''est pas répertorié comme aéroport de destination valide.'
        );
    END IF;

END trg_validation_vol;
/

SHOW ERRORS TRIGGER aeroport.trg_validation_vol;
PROMPT [3.5] Trigger TRG_VALIDATION_VOL créé.


-- -----------------------------------------------------------------------------
-- 3.6 — Trigger : fermeture administrative le week-end sur la table PILOTE
-- -----------------------------------------------------------------------------
PROMPT
PROMPT [3.6] Trigger TRG_FERMETURE_WEEKEND_PILOTE...

CREATE OR REPLACE TRIGGER aeroport.trg_fermeture_weekend_pilote
    BEFORE INSERT OR UPDATE OR DELETE ON aeroport.pilote
    FOR EACH ROW
DECLARE
    v_jour NUMBER;
BEGIN
    -- TO_CHAR(SYSDATE,'D') renvoie 1=Dimanche…7=Samedi sur Oracle (NLS_TERRITORY=AMERICA)
    -- Avec NLS_TERRITORY=FRANCE : 1=Lundi … 6=Samedi, 7=Dimanche
    -- On utilise la méthode plus robuste :
    v_jour := TO_NUMBER(TO_CHAR(SYSDATE, 'D',
                  'NLS_DATE_LANGUAGE=''AMERICAN'''));
    -- En mode AMERICAN : 1=Sunday, 7=Saturday
    IF v_jour IN (1, 7) THEN
        RAISE_APPLICATION_ERROR(
            -20030,
            'FERMETURE ADMINISTRATIVE : Les modifications de la table PILOTE ' ||
            'sont interdites le week-end (' || TO_CHAR(SYSDATE,'Day','NLS_DATE_LANGUAGE=FRENCH') ||
            '). Veuillez réessayer en semaine.'
        );
    END IF;
END trg_fermeture_weekend_pilote;
/

SHOW ERRORS TRIGGER aeroport.trg_fermeture_weekend_pilote;
PROMPT [3.6] Trigger TRG_FERMETURE_WEEKEND_PILOTE créé.


-- =============================================================================
-- ÉTAPE 4 — GESTION DES INCIDENTS ET ROBUSTESSE
-- =============================================================================
PROMPT
PROMPT ============================================================
PROMPT  ÉTAPE 4 — Gestion des incidents et robustesse
PROMPT ============================================================


-- -----------------------------------------------------------------------------
-- 4.1 — Trigger : dépassement de capacité de l'avion → annulation + message
-- -----------------------------------------------------------------------------
PROMPT
PROMPT [4.1] Trigger TRG_CAPACITE_AVION...

-- Table RESERVATION (simulation) pour vérifier la capacité
-- En production, cette table contiendrait les réservations passagers.
BEGIN
    EXECUTE IMMEDIATE 'DROP TABLE aeroport.reservation PURGE';
EXCEPTION
    WHEN OTHERS THEN NULL;
END;
/

CREATE TABLE aeroport.reservation (
    resno    NUMBER GENERATED ALWAYS AS IDENTITY,
    volno    VARCHAR2(10) NOT NULL,
    nb_pax   NUMBER(4)    NOT NULL,
    CONSTRAINT pk_res    PRIMARY KEY (resno),
    CONSTRAINT fk_res_vol FOREIGN KEY (volno) REFERENCES aeroport.vol(volno)
        ON DELETE CASCADE,
    CONSTRAINT ck_pax_pos CHECK (nb_pax > 0)
);

INSERT INTO aeroport.reservation (volno, nb_pax) VALUES ('AF101', 120);
INSERT INTO aeroport.reservation (volno, nb_pax) VALUES ('AF202',  95);
INSERT INTO aeroport.reservation (volno, nb_pax) VALUES ('AF305', 380);
INSERT INTO aeroport.reservation (volno, nb_pax) VALUES ('AF510', 540);
COMMIT;

CREATE OR REPLACE TRIGGER aeroport.trg_capacite_avion
    BEFORE INSERT OR UPDATE OF avno ON aeroport.vol
    FOR EACH ROW
DECLARE
    v_capacite  NUMBER;
    v_nb_pax    NUMBER;
    v_avnom     VARCHAR2(50);
BEGIN
    IF :NEW.avno IS NULL THEN
        RETURN;  -- pas d'avion affecté, pas de vérification
    END IF;

    -- Récupérer la capacité de l'avion
    SELECT avnom, capacite
      INTO v_avnom, v_capacite
      FROM aeroport.avion
     WHERE avno = :NEW.avno;

    -- Récupérer le nombre de passagers réservés pour ce vol
    SELECT NVL(SUM(nb_pax), 0)
      INTO v_nb_pax
      FROM aeroport.reservation
     WHERE volno = :NEW.volno;

    IF v_nb_pax > v_capacite THEN
        RAISE_APPLICATION_ERROR(
            -20040,
            'DÉPASSEMENT CAPACITÉ : L''avion ' || v_avnom ||
            ' (capacité ' || v_capacite || ' pax) ne peut pas accueillir ' ||
            v_nb_pax || ' passagers réservés sur le vol ' || :NEW.volno ||
            '. Affectation annulée.'
        );
    END IF;

EXCEPTION
    WHEN NO_DATA_FOUND THEN
        RAISE_APPLICATION_ERROR(
            -20041,
            'AVION INTROUVABLE : L''avion N° ' || :NEW.avno ||
            ' n''existe pas dans la table AVION.'
        );
END trg_capacite_avion;
/

SHOW ERRORS TRIGGER aeroport.trg_capacite_avion;
PROMPT [4.1] Trigger TRG_CAPACITE_AVION créé.


-- -----------------------------------------------------------------------------
-- 4.2 — Trigger : intégrité des séquences — SEQ_PILOTE toujours utilisée
--        Remplace automatiquement un PILNO fourni manuellement
-- -----------------------------------------------------------------------------
PROMPT
PROMPT [4.2] Trigger TRG_SEQ_PILOTE (intégrité séquence)...

CREATE OR REPLACE TRIGGER aeroport.trg_seq_pilote
    BEFORE INSERT ON aeroport.pilote
    FOR EACH ROW
BEGIN
    -- Si l'utilisateur n'a pas fourni de PILNO (NULL), on utilise la séquence
    -- Si l'utilisateur a fourni un PILNO, on l'écrase par la séquence
    -- => garantit que SEQ_PILOTE est TOUJOURS la source du PILNO
    :NEW.pilno := aeroport.seq_pilote.NEXTVAL;
END trg_seq_pilote;
/

SHOW ERRORS TRIGGER aeroport.trg_seq_pilote;
PROMPT [4.2] Trigger TRG_SEQ_PILOTE créé.


-- -----------------------------------------------------------------------------
-- 4.3 — Procédure : suppression sécurisée d'un vol
--        Refuse si des affectations DEFPILOTE existent encore
-- -----------------------------------------------------------------------------
PROMPT
PROMPT [4.3] Procédure SUPPRIMER_VOL_SECURISE...

CREATE OR REPLACE PROCEDURE aeroport.supprimer_vol_securise(
    p_volno IN aeroport.vol.volno%TYPE
) AUTHID CURRENT_USER IS

    v_count_def  NUMBER;
    v_count_vol  NUMBER;

BEGIN
    -- Vérifier que le vol existe
    SELECT COUNT(*)
      INTO v_count_vol
      FROM aeroport.vol
     WHERE volno = p_volno;

    IF v_count_vol = 0 THEN
        RAISE_APPLICATION_ERROR(
            -20050,
            'VOL INEXISTANT : Le vol ' || p_volno ||
            ' n''existe pas dans la base de données.'
        );
    END IF;

    -- Vérifier l'absence d'affectations secondaires dans DEFPILOTE
    SELECT COUNT(*)
      INTO v_count_def
      FROM aeroport.defpilote
     WHERE volno = p_volno;

    IF v_count_def > 0 THEN
        RAISE_APPLICATION_ERROR(
            -20051,
            'SUPPRESSION REFUSÉE : Le vol ' || p_volno ||
            ' possède ' || v_count_def ||
            ' affectation(s) secondaire(s) dans DEFPILOTE. ' ||
            'Supprimez d''abord ces affectations avant de supprimer le vol.'
        );
    END IF;

    -- Aucune affectation → suppression autorisée
    DELETE FROM aeroport.vol WHERE volno = p_volno;

    DBMS_OUTPUT.PUT_LINE(
        'VOL SUPPRIMÉ : Le vol ' || p_volno ||
        ' a été supprimé avec succès.'
    );
    COMMIT;

EXCEPTION
    WHEN OTHERS THEN
        ROLLBACK;
        DBMS_OUTPUT.PUT_LINE('ERREUR supprimer_vol_securise : ' || SQLERRM);
        RAISE;
END supprimer_vol_securise;
/

SHOW ERRORS PROCEDURE aeroport.supprimer_vol_securise;
PROMPT [4.3] Procédure SUPPRIMER_VOL_SECURISE créée.


-- =============================================================================
-- JOURNAL DE TESTS
-- Chaque règle est testée avec un cas valide ET un cas d'erreur attendue
-- =============================================================================
PROMPT
PROMPT ============================================================
PROMPT  JOURNAL DE TESTS
PROMPT ============================================================


-- ─────────────────────────────────────────────────────────────────────────────
-- TEST 3.1 — Disponibilité des pilotes
-- ─────────────────────────────────────────────────────────────────────────────
PROMPT
PROMPT --- TEST 3.1 : Chevauchement horaire pilote ---

PROMPT [3.1-OK] Insertion d un vol sans conflit (pilote disponible)...
INSERT INTO aeroport.vol VALUES (
    'AF999',
    'Paris-CDG', 'Lyon-Saint-Exupéry',
    TO_DATE('2025-07-01 06:00','YYYY-MM-DD HH24:MI'),
    TO_DATE('2025-07-01 07:05','YYYY-MM-DD HH24:MI'),
    (SELECT avno FROM aeroport.avion WHERE avnom = 'ATR 72-600'),
    (SELECT pilno FROM aeroport.pilote WHERE nom = 'Albaric')
);
COMMIT;
PROMPT [3.1-OK] VOL AF999 inséré OK (pilote Albaric disponible ce créneau).

PROMPT [3.1-ERR] Tentative d un vol avec chevauchement horaire (doit échouer)...
DECLARE
    v_pilno NUMBER;
BEGIN
    SELECT pilno INTO v_pilno FROM aeroport.pilote WHERE nom = 'Ferrand';
    -- AF305 est le 2025-06-16 14:00->22:30, on tente un chevauchement :
    INSERT INTO aeroport.vol VALUES (
        'AFTEST',
        'Paris-CDG', 'Madrid-Barajas',
        TO_DATE('2025-06-16 15:00','YYYY-MM-DD HH24:MI'),
        TO_DATE('2025-06-16 17:00','YYYY-MM-DD HH24:MI'),
        (SELECT avno FROM aeroport.avion WHERE avnom = 'Airbus A350-900'),
        v_pilno
    );
    DBMS_OUTPUT.PUT_LINE('[3.1-ERR] ERREUR : le conflit n''a pas été détecté !');
EXCEPTION
    WHEN OTHERS THEN
        DBMS_OUTPUT.PUT_LINE('[3.1-ERR] OK — Erreur attendue capturée : ' || SQLERRM);
END;
/

-- Nettoyage du vol test
DELETE FROM aeroport.vol WHERE volno = 'AF999';
COMMIT;


-- ─────────────────────────────────────────────────────────────────────────────
-- TEST 3.2 — Calculateur de primes
-- ─────────────────────────────────────────────────────────────────────────────
PROMPT
PROMPT --- TEST 3.2 : Calculateur de primes ---

BEGIN
    aeroport.calc_primes_mensuelles(2025, 6);
END;
/
PROMPT [3.2] Rapport de primes affiché (voir SERVEROUTPUT ci-dessus).


-- ─────────────────────────────────────────────────────────────────────────────
-- TEST 3.3 — Journalisation des salaires
-- ─────────────────────────────────────────────────────────────────────────────
PROMPT
PROMPT --- TEST 3.3 : Journalisation des salaires ---

PROMPT [3.3-OK] Modification du salaire du pilote Laroche...
UPDATE aeroport.pilote
   SET salaire = 5100
 WHERE nom = 'Laroche';
COMMIT;

PROMPT [3.3-CHECK] Vérification de l historique...
SELECT h.hist_id,
       p.nom || ' ' || p.prenom AS pilote,
       h.ancien_sal,
       h.nouveau_sal,
       TO_CHAR(h.date_modif,'DD/MM/YYYY HH24:MI') AS modif_le,
       h.auteur
  FROM aeroport.hist_salaires h
  JOIN aeroport.pilote         p ON p.pilno = h.pilno
 ORDER BY h.hist_id;

-- Test sans modification de salaire (ne doit rien enregistrer)
UPDATE aeroport.pilote SET adresse = 'Toulouse' WHERE nom = 'Laroche';
COMMIT;
SELECT COUNT(*) AS nb_lignes_hist FROM aeroport.hist_salaires;
PROMPT [3.3] Si nb_lignes_hist = 1, le trigger ne se déclenche pas sur les autres colonnes.


-- ─────────────────────────────────────────────────────────────────────────────
-- TEST 3.4 — Rapport de performance des appareils
-- ─────────────────────────────────────────────────────────────────────────────
PROMPT
PROMPT --- TEST 3.4 : Rapport de performance des appareils ---

BEGIN
    aeroport.rapport_performance_avions();
END;
/
PROMPT [3.4] Rapport affiché dans SERVEROUTPUT.


-- ─────────────────────────────────────────────────────────────────────────────
-- TEST 3.5 — Validation des escales
-- ─────────────────────────────────────────────────────────────────────────────
PROMPT
PROMPT --- TEST 3.5 : Validation des escales ---

PROMPT [3.5-ERR-DUR] Vol avec durée < 30 min (doit échouer)...
BEGIN
    INSERT INTO aeroport.vol VALUES (
        'AFERR1',
        'Paris-CDG', 'Toulouse-Blagnac',
        TO_DATE('2025-07-10 08:00','YYYY-MM-DD HH24:MI'),
        TO_DATE('2025-07-10 08:20','YYYY-MM-DD HH24:MI'),  -- seulement 20 min
        (SELECT avno FROM aeroport.avion WHERE avnom = 'ATR 72-600'),
        (SELECT pilno FROM aeroport.pilote WHERE nom = 'Nguyen')
    );
    DBMS_OUTPUT.PUT_LINE('[3.5-ERR-DUR] ERREUR : durée incohérente non bloquée !');
EXCEPTION
    WHEN OTHERS THEN
        DBMS_OUTPUT.PUT_LINE('[3.5-ERR-DUR] OK — Erreur attendue : ' || SQLERRM);
END;
/

PROMPT [3.5-ERR-DEST] Vol vers destination invalide (doit échouer)...
BEGIN
    INSERT INTO aeroport.vol VALUES (
        'AFERR2',
        'Paris-CDG', 'INCONNU-AIRPORT',
        TO_DATE('2025-07-10 08:00','YYYY-MM-DD HH24:MI'),
        TO_DATE('2025-07-10 10:00','YYYY-MM-DD HH24:MI'),
        (SELECT avno FROM aeroport.avion WHERE avnom = 'ATR 72-600'),
        (SELECT pilno FROM aeroport.pilote WHERE nom = 'Nguyen')
    );
    DBMS_OUTPUT.PUT_LINE('[3.5-ERR-DEST] ERREUR : destination invalide non bloquée !');
EXCEPTION
    WHEN OTHERS THEN
        DBMS_OUTPUT.PUT_LINE('[3.5-ERR-DEST] OK — Erreur attendue : ' || SQLERRM);
END;
/

PROMPT [3.5-OK] Vol valide (durée et destination correctes)...
INSERT INTO aeroport.vol VALUES (
    'AF888',
    'Paris-CDG', 'Nice-Côte d''Azur',
    TO_DATE('2025-07-15 09:00','YYYY-MM-DD HH24:MI'),
    TO_DATE('2025-07-15 10:20','YYYY-MM-DD HH24:MI'),  -- 1h20
    (SELECT avno FROM aeroport.avion WHERE avnom = 'Airbus A320'),
    (SELECT pilno FROM aeroport.pilote WHERE nom = 'Labat')
);
COMMIT;
PROMPT [3.5-OK] VOL AF888 inséré avec succès (Nice valide, durée 80 min).

-- Nettoyage
DELETE FROM aeroport.vol WHERE volno = 'AF888';
COMMIT;


-- ─────────────────────────────────────────────────────────────────────────────
-- TEST 3.6 — Fermeture administrative le week-end
-- ─────────────────────────────────────────────────────────────────────────────
PROMPT
PROMPT --- TEST 3.6 : Fermeture administrative week-end ---
PROMPT [3.6-INFO] Test conditionnel selon le jour courant...

DECLARE
    v_jour NUMBER;
    v_jour_nom VARCHAR2(20);
BEGIN
    v_jour     := TO_NUMBER(TO_CHAR(SYSDATE,'D','NLS_DATE_LANGUAGE=''AMERICAN'''));
    v_jour_nom := TO_CHAR(SYSDATE,'Day','NLS_DATE_LANGUAGE=FRENCH');

    DBMS_OUTPUT.PUT_LINE('[3.6-INFO] Jour actuel : ' || TRIM(v_jour_nom) ||
                         ' (valeur D = ' || v_jour || ')');

    IF v_jour IN (1,7) THEN
        -- On est le week-end : la mise à jour doit échouer
        BEGIN
            UPDATE aeroport.pilote SET adresse = 'Test' WHERE nom = 'Dupont';
            DBMS_OUTPUT.PUT_LINE('[3.6-ERR] ERREUR : la modification a été acceptée le week-end !');
            ROLLBACK;
        EXCEPTION
            WHEN OTHERS THEN
                DBMS_OUTPUT.PUT_LINE('[3.6-ERR] OK — Erreur attendue (week-end) : ' || SQLERRM);
                ROLLBACK;
        END;
    ELSE
        -- On est en semaine : la mise à jour doit réussir
        BEGIN
            UPDATE aeroport.pilote SET adresse = 'Paris 15e' WHERE nom = 'Dupont';
            COMMIT;
            DBMS_OUTPUT.PUT_LINE('[3.6-OK] Modification acceptée en semaine. OK.');
        EXCEPTION
            WHEN OTHERS THEN
                DBMS_OUTPUT.PUT_LINE('[3.6-OK] ERREUR inattendue en semaine : ' || SQLERRM);
                ROLLBACK;
        END;
    END IF;
END;
/


-- ─────────────────────────────────────────────────────────────────────────────
-- TEST 4.1 — Dépassement de capacité
-- ─────────────────────────────────────────────────────────────────────────────
PROMPT
PROMPT --- TEST 4.1 : Dépassement de capacité de l avion ---

-- AF510 a 540 réservations ; l'A380 a 555 places → OK
-- Essayons d'affecter un avion plus petit (ATR72, 70 places) à AF305 (380 résa)
PROMPT [4.1-ERR] Affecter ATR 72 (70 pax) au vol AF305 (380 réservations)...
DECLARE
    v_atno NUMBER;
BEGIN
    SELECT avno INTO v_atno FROM aeroport.avion WHERE avnom = 'ATR 72-600';
    UPDATE aeroport.vol SET avno = v_atno WHERE volno = 'AF305';
    DBMS_OUTPUT.PUT_LINE('[4.1-ERR] ERREUR : dépassement capacité non bloqué !');
    ROLLBACK;
EXCEPTION
    WHEN OTHERS THEN
        DBMS_OUTPUT.PUT_LINE('[4.1-ERR] OK — Erreur attendue : ' || SQLERRM);
        ROLLBACK;
END;
/

PROMPT [4.1-OK] Affecter A380 (555 pax) au vol AF510 (540 réservations)...
DECLARE
    v_avno NUMBER;
BEGIN
    SELECT avno INTO v_avno FROM aeroport.avion WHERE avnom = 'Airbus A380';
    UPDATE aeroport.vol SET avno = v_avno WHERE volno = 'AF510';
    COMMIT;
    DBMS_OUTPUT.PUT_LINE('[4.1-OK] Affectation A380 sur AF510 réussie (540 <= 555).');
END;
/


-- ─────────────────────────────────────────────────────────────────────────────
-- TEST 4.2 — Intégrité de séquence SEQ_PILOTE
-- ─────────────────────────────────────────────────────────────────────────────
PROMPT
PROMPT --- TEST 4.2 : Intégrité de la séquence SEQ_PILOTE ---

PROMPT [4.2-OK] Insertion sans fournir de PILNO (trigger assigne SEQ_PILOTE)...
INSERT INTO aeroport.pilote (pilno, nom, prenom, age, adresse, salaire)
VALUES (9999, 'TestPilote', 'Auto', 30, 'Toulouse', 3500);
-- Le trigger remplace 9999 par seq_pilote.NEXTVAL
COMMIT;

SELECT pilno, nom, prenom FROM aeroport.pilote WHERE nom = 'TestPilote';
PROMPT [4.2-OK] Le PILNO affiché doit être issu de SEQ_PILOTE (pas 9999).

-- Nettoyage
DELETE FROM aeroport.pilote WHERE nom = 'TestPilote';
COMMIT;


-- ─────────────────────────────────────────────────────────────────────────────
-- TEST 4.3 — Suppression sécurisée d'un vol
-- ─────────────────────────────────────────────────────────────────────────────
PROMPT
PROMPT --- TEST 4.3 : Suppression sécurisée d un vol ---

PROMPT [4.3-ERR] Tentative de suppression du vol AF305 (a des affectations DEFPILOTE)...
BEGIN
    aeroport.supprimer_vol_securise('AF305');
EXCEPTION
    WHEN OTHERS THEN
        DBMS_OUTPUT.PUT_LINE('[4.3-ERR] OK — Erreur attendue : ' || SQLERRM);
END;
/

PROMPT [4.3-OK] Suppression d un vol sans affectations (AF406)...
BEGIN
    aeroport.supprimer_vol_securise('AF406');
    DBMS_OUTPUT.PUT_LINE('[4.3-OK] VOL AF406 supprimé avec succès.');
EXCEPTION
    WHEN OTHERS THEN
        DBMS_OUTPUT.PUT_LINE('[4.3-OK] ERREUR inattendue : ' || SQLERRM);
END;
/

PROMPT [4.3-ERR2] Tentative de suppression d un vol inexistant...
BEGIN
    aeroport.supprimer_vol_securise('AFZZZZ');
EXCEPTION
    WHEN OTHERS THEN
        DBMS_OUTPUT.PUT_LINE('[4.3-ERR2] OK — Erreur attendue : ' || SQLERRM);
END;
/


-- ─────────────────────────────────────────────────────────────────────────────
-- RÉCAPITULATIF FINAL
-- ─────────────────────────────────────────────────────────────────────────────
PROMPT
PROMPT ============================================================
PROMPT  RÉCAPITULATIF DES OBJETS CRÉÉS
PROMPT ============================================================

SELECT object_name,
       object_type,
       TO_CHAR(last_ddl_time,'DD/MM/YYYY HH24:MI') AS cree_modif,
       status
  FROM user_objects
 WHERE object_type IN ('TRIGGER','PROCEDURE','TABLE','SEQUENCE')
 ORDER BY object_type, object_name;

PROMPT
PROMPT ============================================================
PROMPT  VÉRIFICATION DE LA TABLE HIST_SALAIRES
PROMPT ============================================================
SELECT h.hist_id,
       p.nom || ' ' || p.prenom  AS pilote,
       h.ancien_sal,
       h.nouveau_sal,
       TO_CHAR(h.date_modif,'DD/MM/YYYY HH24:MI') AS modif_le,
       h.auteur
  FROM aeroport.hist_salaires h
  JOIN aeroport.pilote         p ON p.pilno = h.pilno
 ORDER BY h.hist_id;

PROMPT
PROMPT ============================================================
PROMPT  Mini-Projet AeroTunis — Script terminé avec succès
PROMPT ============================================================
