-- =====================================================================
-- Portail : les applications branchées en connexion unique apprennent
-- qu'un compte a été supprimé, pour effacer ou anonymiser leur copie locale.
--
-- Principe (détails dans suppression-sso/LISEZMOI.md) :
--   1. À chaque suppression d'un compte (par la personne elle-même avec
--      supprimer_mon_compte, ou par un administrateur dans Supabase), le portail
--      note l'EMPREINTE SHA-256 de l'adresse e-mail dans public.comptes_supprimes
--      (jamais l'adresse elle-même), conservée 180 jours.
--   2. Chaque application lit cette liste avec SA clé secrète
--      (fonction comptes_supprimes_pour_app), chaque nuit et juste après la
--      suppression, puis efface ou anonymise ses comptes ayant la même empreinte.
--
-- À exécuter UNE fois dans Supabase > SQL Editor, APRÈS
-- 20261213_coordonnees_suppression.sql. Le script peut être relancé sans risque.
-- =====================================================================

begin;

-- ---------------------------------------------------------------------
-- 1) Registre des comptes supprimés : empreinte de l'e-mail uniquement
-- ---------------------------------------------------------------------
create table if not exists public.comptes_supprimes (
  id            bigint generated always as identity primary key,
  user_id       uuid not null unique,
  email_sha256  text not null check (email_sha256 ~ '^[0-9a-f]{64}$'),
  supprime_le   timestamptz not null default now()
);
create index if not exists comptes_supprimes_date on public.comptes_supprimes (supprime_le);
comment on table public.comptes_supprimes is
  'Comptes supprimés (empreinte SHA-256 de l''e-mail en minuscules), lus par les applications pour effacer leur copie locale. Purgé après 180 jours.';

alter table public.comptes_supprimes enable row level security;  -- aucune politique : illisible par l'API
revoke all on table public.comptes_supprimes from anon, authenticated;

-- ---------------------------------------------------------------------
-- 2) Clé secrète de chaque application (seule l'empreinte est stockée)
-- ---------------------------------------------------------------------
create table if not exists public.apps_cles_suppression (
  app               text primary key check (app ~ '^[a-z0-9_-]{1,60}$'),
  cle_sha256        text not null check (cle_sha256 ~ '^[0-9a-f]{64}$'),
  cree_le           timestamptz not null default now(),
  derniere_lecture  timestamptz
);
comment on table public.apps_cles_suppression is
  'Une ligne par application autorisée à lire public.comptes_supprimes. derniere_lecture = dernière synchronisation réussie.';

alter table public.apps_cles_suppression enable row level security;
revoke all on table public.apps_cles_suppression from anon, authenticated;

-- ---------------------------------------------------------------------
-- 3) Enregistrement d'une suppression (une seule fois par compte)
-- ---------------------------------------------------------------------
create or replace function public._noter_compte_supprime(p_user uuid, p_email text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_user is null or coalesce(btrim(p_email), '') = '' then
    return;
  end if;
  insert into public.comptes_supprimes (user_id, email_sha256)
  values (p_user, encode(sha256(convert_to(lower(btrim(p_email)), 'UTF8')), 'hex'))
  on conflict (user_id) do nothing;
  -- Les empreintes ne sont gardées que le temps nécessaire à la propagation
  delete from public.comptes_supprimes where supprime_le < now() - interval '180 days';
end;
$$;

-- Toute suppression dans auth.users (portail, tableau de bord Supabase, API d'administration)
create or replace function public.trg_noter_compte_supprime()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform public._noter_compte_supprime(old.id, old.email);
  return old;
end;
$$;

do $$
begin
  drop trigger if exists trg_noter_compte_supprime on auth.users;
  create trigger trg_noter_compte_supprime
    after delete on auth.users
    for each row execute function public.trg_noter_compte_supprime();
exception when insufficient_privilege then
  -- Projet où le schéma auth est verrouillé : supprimer_mon_compte (ci-dessous) note quand même
  -- les suppressions faites depuis le portail ; celles faites dans le tableau de bord ne le seront pas.
  raise notice 'Déclencheur sur auth.users non créé (droits insuffisants) : seules les suppressions faites depuis le portail seront transmises aux applications.';
end $$;

-- ---------------------------------------------------------------------
-- 4) supprimer_mon_compte : identique à 20261213_coordonnees_suppression.sql,
--    plus l'enregistrement de la suppression (étape « Registre » ci-dessous).
--    Toute modification future de cette fonction doit garder cette étape.
-- ---------------------------------------------------------------------
create or replace function public.supprimer_mon_compte()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  fk record;
begin
  if v_uid is null then
    raise exception 'acces_refuse';
  end if;

  -- Le dernier super administrateur ne peut pas partir sans successeur
  if exists (select 1 from public.roles_apps where user_id = v_uid and app = '*' and role = 'super_admin')
     and not exists (select 1 from public.roles_apps where user_id <> v_uid and app = '*' and role = 'super_admin') then
    raise exception 'dernier_super_admin';
  end if;

  -- Les lignes d'AUTRES personnes qui pointent vers ce compte sans règle « on delete »
  -- (ex. filleuls → parrain) sont détachées (lien mis à vide), jamais supprimées.
  for fk in
    select c.conrelid::regclass as tbl, a.attname as col,
           c.confrelid::regclass as reftbl, ra.attname as refcol
      from pg_catalog.pg_constraint c
      join pg_catalog.pg_attribute a  on a.attrelid  = c.conrelid  and a.attnum  = c.conkey[1]
      join pg_catalog.pg_attribute ra on ra.attrelid = c.confrelid and ra.attnum = c.confkey[1]
     where c.contype = 'f'
       and cardinality(c.conkey) = 1
       and c.confrelid in ('public.profils'::regclass, 'auth.users'::regclass)
       and c.confdeltype in ('a', 'r')                 -- « no action » / « restrict »
       and c.connamespace = 'public'::regnamespace
       and c.conrelid <> 'public.roles_apps'::regclass
       and not a.attnotnull
  loop
    execute format('update %s set %I = null where %I = (select %I from %s where id = $1)',
                   fk.tbl, fk.col, fk.col, fk.refcol, fk.reftbl)
      using v_uid;
  end loop;

  -- Registre : les applications effaceront leur copie locale de ce compte
  perform public._noter_compte_supprime(v_uid, (select u.email from auth.users u where u.id = v_uid));

  delete from public.roles_apps where user_id = v_uid;
  delete from public.profils    where id      = v_uid;
  delete from auth.users        where id      = v_uid;  -- sessions et identités suivent
exception
  when foreign_key_violation then
    -- Une donnée obligatoire dépend encore du compte : rien n'est supprimé (registre compris)
    raise exception 'compte_lie' using detail = sqlerrm;
end;
$$;

-- ---------------------------------------------------------------------
-- 5) Lecture par une application, avec sa clé (appelée par le serveur de l'app,
--    clé publique du portail + clé secrète de l'app ; jamais depuis un navigateur)
-- ---------------------------------------------------------------------
create or replace function public.comptes_supprimes_pour_app(p_app text, p_cle text)
returns table (email_sha256 text, supprime_le timestamptz)
language plpgsql
security definer
set search_path = ''
as $$
begin
  if length(coalesce(p_cle, '')) < 32 then
    raise exception 'acces_refuse' using errcode = '42501';
  end if;
  update public.apps_cles_suppression a
     set derniere_lecture = now()
   where a.app = p_app
     and a.cle_sha256 = encode(sha256(convert_to(p_cle, 'UTF8')), 'hex');
  if not found then
    raise exception 'acces_refuse' using errcode = '42501';
  end if;
  return query
    select c.email_sha256, c.supprime_le
      from public.comptes_supprimes c
     where c.supprime_le > now() - interval '180 days'
     order by c.supprime_le;
end;
$$;

-- ---------------------------------------------------------------------
-- 6) Création (ou remplacement) de la clé d'une application.
--    Dans SQL Editor :  select public.creer_cle_suppression('communaute');
--    La clé affichée n'est montrée qu'une fois : copiez-la dans la variable
--    PORTAL_DELETION_KEY de l'application (Vercel), puis redéployez l'app.
-- ---------------------------------------------------------------------
create or replace function public.creer_cle_suppression(p_app text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_cle text := replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '');
begin
  insert into public.apps_cles_suppression (app, cle_sha256)
  values (p_app, encode(sha256(convert_to(v_cle, 'UTF8')), 'hex'))
  on conflict (app) do update
    set cle_sha256 = excluded.cle_sha256, cree_le = now(), derniere_lecture = null;
  return v_cle;
end;
$$;

-- ---------------------------------------------------------------------
-- 7) Droits
-- ---------------------------------------------------------------------
revoke all on function public._noter_compte_supprime(uuid, text) from public, anon, authenticated;
revoke all on function public.trg_noter_compte_supprime() from public, anon, authenticated;
revoke all on function public.creer_cle_suppression(text) from public, anon, authenticated;  -- SQL Editor uniquement
revoke all on function public.supprimer_mon_compte() from public, anon;
revoke all on function public.comptes_supprimes_pour_app(text, text) from public;

grant execute on function public.supprimer_mon_compte() to authenticated;
grant execute on function public.comptes_supprimes_pour_app(text, text) to anon, authenticated;

commit;

notify pgrst, 'reload schema';

-- ---------------------------------------------------------------------
-- Contrôle (à lancer quand vous voulez) : quelle app s'est synchronisée quand ?
--   select app, cree_le, derniere_lecture from public.apps_cles_suppression order by app;
-- ---------------------------------------------------------------------
